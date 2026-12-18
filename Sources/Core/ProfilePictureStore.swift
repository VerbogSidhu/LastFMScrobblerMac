import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The profile picture the user chose for the connected account. Last.fm no longer provides one, so
/// the picture is a downscaled copy kept on this Mac (one file per account) and never uploaded.
///
/// Decoding, downscaling and encoding run off the main thread. A load or import that finishes after the
/// account changed, or after the picture was removed, is dropped before it can touch the screen or the disk.
@MainActor
final class ProfilePictureStore: ObservableObject {
    nonisolated static let maxInputBytes = 50 * 1024 * 1024
    nonisolated static let maxPixelSize = 512

    enum ImportError: Error, Equatable, LocalizedError {
        case noAccount, unreadable, notAnImage, tooLarge, couldNotSave

        var errorDescription: String? {
            switch self {
            case .noAccount: return "There is no connected account to save a profile picture for."
            case .unreadable: return "The file couldn't be read."
            case .notAnImage: return "The file isn't an image that can be opened."
            case .tooLarge: return "The image is larger than 50 MB."
            case .couldNotSave: return "The picture couldn't be saved."
            }
        }
    }

    enum ImportResult: Equatable {
        case imported
        /// The account changed or the picture was removed while the import ran; nothing was saved.
        case discarded
        case failed(ImportError)
    }

    /// The decoded picture for the current account, kept so views never decode it themselves.
    @Published private(set) var image: NSImage?
    private(set) var account = ""

    private let directory: URL
    private let maxInputBytes: Int
    private let gate = Gate()

    /// `directory` defaults to `Application Support/LastFM/profile_pictures`. It is created on first save.
    init(directory: URL? = nil, maxInputBytes: Int = ProfilePictureStore.maxInputBytes) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LastFM/profile_pictures", isDirectory: true)
        self.maxInputBytes = maxInputBytes
    }

    var hasPicture: Bool { image != nil }

    /// Switches to another account's picture. The previous account's picture is cleared immediately.
    /// The returned task finishes when the picture for `name` has been loaded (or dropped as stale).
    @discardableResult
    func setAccount(_ name: String) -> Task<Void, Never> {
        guard name != account else { return Task {} }
        account = name
        image = nil
        let generation = gate.advance()
        guard !name.isEmpty else { return Task {} }
        let files = Self.files(for: name, in: directory)
        return Task { [weak self, gate] in
            let loaded = await Task.detached(priority: .userInitiated) { Self.loadImage(from: files) }.value
            guard let self, gate.isCurrent(generation) else { return }
            self.image = loaded?.image
        }
    }

    /// Removes the current account's picture. An import still running for it is discarded.
    func remove() {
        let files = Self.files(for: account, in: directory)
        gate.advance { if !account.isEmpty { for file in [files.png, files.jpeg] { try? FileManager.default.removeItem(at: file) } } }
        image = nil
    }

    /// Starts importing `url` for the current account. The account and picture state are captured now,
    /// so anything that changes before the work finishes makes the result `.discarded`. A failed import
    /// keeps the existing picture.
    @discardableResult
    func importImage(from url: URL) -> Task<ImportResult, Never> {
        let name = account
        guard !name.isEmpty else { return Task { .failed(.noAccount) } }
        let token = gate.beginImport()
        let directory = directory
        let limit = maxInputBytes
        let files = Self.files(for: name, in: directory)
        let gate = gate
        return Task { [weak self] in
            let outcome: Outcome = await Task.detached(priority: .userInitiated) {
                do {
                    let encoded = try Self.prepare(url, maxInputBytes: limit)
                    // The staleness check and the write happen together, so a stale import never reaches the disk.
                    let committed = try gate.commit(token) {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try encoded.data.write(to: encoded.hasAlpha ? files.png : files.jpeg, options: .atomic)
                        try? FileManager.default.removeItem(at: encoded.hasAlpha ? files.jpeg : files.png)
                    }
                    guard let committed else { return .stale }
                    return .saved(LoadedImage(image: encoded.image, generation: committed))
                } catch let error as ImportError {
                    return .failed(error)
                } catch {
                    return .failed(.couldNotSave)
                }
            }.value
            switch outcome {
            case .stale:
                return .discarded
            case .failed(let error):
                return gate.isCurrentImport(token) ? .failed(error) : .discarded
            case .saved(let loaded):
                guard let self, gate.isCurrent(loaded.generation) else { return .discarded }
                self.image = loaded.image
                return .imported
            }
        }
    }

    private enum Outcome: Sendable {
        case stale
        case failed(ImportError)
        case saved(LoadedImage)
    }

    // MARK: - Files

    private struct Files: Sendable { let png: URL; let jpeg: URL }

    /// The file name is derived from the lowercased account name, so no account text appears on disk.
    nonisolated private static func files(for account: String, in directory: URL) -> Files {
        let key = SHA256.hash(data: Data(account.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return Files(png: directory.appendingPathComponent("\(key).png"), jpeg: directory.appendingPathComponent("\(key).jpg"))
    }

    // MARK: - Decoding (never on the main thread)

    private struct LoadedImage: @unchecked Sendable { let image: NSImage; var generation = 0 }
    private struct Encoded { let data: Data; let hasAlpha: Bool; let image: NSImage }

    nonisolated private static func loadImage(from files: Files) -> LoadedImage? {
        for file in [files.png, files.jpeg] {
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0,
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { continue }
            return LoadedImage(image: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
        }
        return nil
    }

    /// Validates the file, applies its orientation, shrinks it to at most 512 px, and encodes it without metadata.
    nonisolated private static func prepare(_ url: URL, maxInputBytes: Int) throws -> (data: Data, hasAlpha: Bool, image: NSImage) {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else {
            throw ImportError.unreadable
        }
        guard (values.fileSize ?? 0) <= maxInputBytes else { throw ImportError.tooLarge }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw (try? url.checkResourceIsReachable()) == true ? ImportError.notAnImage : ImportError.unreadable
        }
        guard let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .image),
              CGImageSourceGetCount(source) > 0 else { throw ImportError.notAnImage }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let height = (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        guard width > 0, height > 0 else { throw ImportError.notAnImage }
        let hasAlpha = (properties?[kCGImagePropertyHasAlpha] as? Bool) ?? false
        // Never enlarge a small picture.
        let longest = min(maxPixelSize, max(width, height))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ImportError.notAnImage }

        let output = NSMutableData()
        let destinationType = hasAlpha ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithData(output, destinationType.identifier as CFString, 1, nil) else {
            throw ImportError.couldNotSave
        }
        // Only the pixels are written: no EXIF, GPS, or other source metadata is passed on.
        let encodeOptions: [CFString: Any] = hasAlpha ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.88]
        let flattened = hasAlpha ? thumbnail : (opaqueCopy(of: thumbnail) ?? thumbnail)
        CGImageDestinationAddImage(destination, flattened, encodeOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImportError.couldNotSave }
        let image = NSImage(cgImage: flattened, size: NSSize(width: flattened.width, height: flattened.height))
        return (output as Data, hasAlpha, image)
    }

    /// JPEG has no alpha channel; draw the opaque picture into an RGB context without one.
    nonisolated private static func opaqueCopy(of image: CGImage) -> CGImage? {
        let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard space.model == .rgb,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    // MARK: - Staleness

    /// Counts account changes, removals and saved pictures, so late work can tell it is out of date.
    /// Checks and disk changes run under one lock.
    private final class Gate: @unchecked Sendable {
        struct ImportToken: Sendable { let generation: Int; let serial: Int }
        private let lock = NSLock()
        private var generation = 0
        private var importSerial = 0

        @discardableResult
        func advance() -> Int { lock.lock(); defer { lock.unlock() }; generation += 1; return generation }

        func advance(then body: () -> Void) { lock.lock(); defer { lock.unlock() }; generation += 1; body() }

        func isCurrent(_ value: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return generation == value }

        func beginImport() -> ImportToken {
            lock.lock(); defer { lock.unlock() }
            importSerial += 1
            return ImportToken(generation: generation, serial: importSerial)
        }

        func isCurrentImport(_ token: ImportToken) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return generation == token.generation && importSerial == token.serial
        }

        /// Runs `write` only if nothing changed since `token` was issued; returns the new generation, or nil if stale.
        func commit(_ token: ImportToken, _ write: () throws -> Void) throws -> Int? {
            lock.lock(); defer { lock.unlock() }
            guard generation == token.generation, importSerial == token.serial else { return nil }
            try write()
            generation += 1
            return generation
        }
    }
}
