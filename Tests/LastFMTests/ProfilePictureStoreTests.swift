import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LastFM

/// Every test uses its own temporary directory; nothing here touches the real app data.
private struct PictureFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ProfilePictureTests-\(UUID().uuidString)", isDirectory: true)
    var pictures: URL { directory.appendingPathComponent("profile_pictures", isDirectory: true) }

    init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    @MainActor func store(maxInputBytes: Int = ProfilePictureStore.maxInputBytes) -> ProfilePictureStore {
        ProfilePictureStore(directory: pictures, maxInputBytes: maxInputBytes)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    /// Writes a solid-colour image. `orientation` is the EXIF value stored in the file.
    @discardableResult
    func makeImage(_ name: String, width: Int, height: Int, type: UTType = .jpeg, alpha: Bool = false, orientation: Int? = nil, personalMetadata: Bool = false) throws -> URL {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        context.setFillColor(red: 0.9, green: 0.2, blue: 0.2, alpha: alpha ? 0.5 : 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let url = directory.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        if personalMetadata {
            properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLatitudeRef: "N",
                                                          kCGImagePropertyGPSLongitude: 0.1, kCGImagePropertyGPSLongitudeRef: "W"]
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05",
                                                          kCGImagePropertyExifUserComment: "private note"]
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "SomeCamera", kCGImagePropertyTIFFModel: "X1"]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }
}

private func pixelSize(of url: URL) throws -> (width: Int, height: Int) {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
}

private func storedFiles(_ fixture: PictureFixture) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: fixture.pictures, includingPropertiesForKeys: nil)) ?? []
}

@Suite(.serialized)
@MainActor
struct ProfilePictureStoreTests {
    @Test func importedPictureIsShownAndReloadedByANewStore() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("Alice").value
        #expect(store.image == nil)
        #expect(await store.importImage(from: try fixture.makeImage("a.jpg", width: 300, height: 300)).value == .imported)
        #expect(store.image != nil)
        #expect(store.hasPicture)

        let reopened = fixture.store()
        await reopened.setAccount("Alice").value
        #expect(reopened.image != nil)
        // The account name is matched case-insensitively and never appears in the file name.
        let other = fixture.store()
        await other.setAccount("ALICE").value
        #expect(other.image != nil)
        #expect(storedFiles(fixture).count == 1)
        #expect(!storedFiles(fixture)[0].lastPathComponent.lowercased().contains("alice"))
    }

    @Test func largeImagesAreScaledDownAndSmallOnesAreNotEnlarged() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        #expect(await store.importImage(from: try fixture.makeImage("big.jpg", width: 2000, height: 1000)).value == .imported)
        var size = try pixelSize(of: try #require(storedFiles(fixture).first))
        #expect(size.width == 512 && size.height == 256)
        #expect(store.image?.size == NSSize(width: 512, height: 256))

        #expect(await store.importImage(from: try fixture.makeImage("small.jpg", width: 100, height: 60)).value == .imported)
        size = try pixelSize(of: try #require(storedFiles(fixture).first))
        #expect(size.width == 100 && size.height == 60)
        #expect(storedFiles(fixture).count == 1, "A new picture replaces the old file")
    }

    @Test func exifOrientationIsAppliedAndMetadataIsStripped() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        // Orientation 6: stored 80x40, displayed rotated as 40x80.
        #expect(await store.importImage(from: try fixture.makeImage("rot.jpg", width: 80, height: 40, orientation: 6, personalMetadata: true)).value == .imported)
        let file = try #require(storedFiles(fixture).first)
        let size = try pixelSize(of: file)
        #expect(size.width == 40 && size.height == 80)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let orientation = properties[kCGImagePropertyOrientation] as? Int
        #expect(orientation == nil || orientation == 1)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(properties[kCGImagePropertyTIFFDictionary] == nil)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        // The source really did carry the metadata the output must not have.
        let originalSource = try #require(CGImageSourceCreateWithURL(fixture.directory.appendingPathComponent("rot.jpg") as CFURL, nil))
        let original = try #require(CGImageSourceCopyPropertiesAtIndex(originalSource, 0, nil) as? [CFString: Any])
        #expect(original[kCGImagePropertyGPSDictionary] != nil)
    }

    @Test func transparentImagesKeepTheirAlphaAsPNG() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        #expect(await store.importImage(from: try fixture.makeImage("alpha.png", width: 64, height: 64, type: .png, alpha: true)).value == .imported)
        let file = try #require(storedFiles(fixture).first)
        #expect(file.pathExtension == "png")
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyHasAlpha] as? Bool == true)

        // An opaque replacement switches to JPEG and leaves no second file behind.
        #expect(await store.importImage(from: try fixture.makeImage("flat.jpg", width: 64, height: 64)).value == .imported)
        #expect(storedFiles(fixture).map(\.pathExtension) == ["jpg"])
    }

    @Test func accountsNeverSeeEachOthersPicture() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        #expect(await store.importImage(from: try fixture.makeImage("a.jpg", width: 50, height: 50)).value == .imported)

        await store.setAccount("bob").value
        #expect(store.image == nil)
        #expect(await store.importImage(from: try fixture.makeImage("b.jpg", width: 70, height: 70)).value == .imported)
        #expect(store.image?.size == NSSize(width: 70, height: 70))
        #expect(storedFiles(fixture).count == 2)

        await store.setAccount("alice").value
        #expect(store.image?.size == NSSize(width: 50, height: 50))
        // Disconnecting leaves the files; reconnecting restores the picture.
        await store.setAccount("").value
        #expect(store.image == nil)
        #expect(storedFiles(fixture).count == 2)
        await store.setAccount("alice").value
        #expect(store.image != nil)
    }

    @Test func removeDeletesOnlyTheCurrentAccountsPicture() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        _ = await store.importImage(from: try fixture.makeImage("a.jpg", width: 50, height: 50)).value
        await store.setAccount("bob").value
        _ = await store.importImage(from: try fixture.makeImage("b.jpg", width: 50, height: 50)).value
        store.remove()
        #expect(store.image == nil)
        #expect(storedFiles(fixture).count == 1)
        let reopened = fixture.store()
        await reopened.setAccount("bob").value
        #expect(reopened.image == nil)
        await reopened.setAccount("alice").value
        #expect(reopened.image != nil)
    }

    @Test func invalidFilesAreRejectedAndTheExistingPictureIsKept() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store(maxInputBytes: 20_000)
        await store.setAccount("alice").value
        #expect(await store.importImage(from: try fixture.makeImage("good.jpg", width: 40, height: 40)).value == .imported)
        let before = store.image

        let text = fixture.directory.appendingPathComponent("notes.txt")
        try "not an image".write(to: text, atomically: true, encoding: .utf8)
        let fake = fixture.directory.appendingPathComponent("fake.png")
        try Data(repeating: 0x41, count: 500).write(to: fake)
        let missing = fixture.directory.appendingPathComponent("missing.png")
        let big = fixture.directory.appendingPathComponent("big.bin")
        try Data(repeating: 0, count: 30_000).write(to: big)

        #expect(await store.importImage(from: text).value == .failed(.notAnImage))
        #expect(await store.importImage(from: fake).value == .failed(.notAnImage))
        #expect(await store.importImage(from: missing).value == .failed(.unreadable))
        #expect(await store.importImage(from: fixture.directory).value == .failed(.unreadable))
        #expect(await store.importImage(from: big).value == .failed(.tooLarge))
        #expect(store.image === before)
        let reopened = fixture.store()
        await reopened.setAccount("alice").value
        #expect(reopened.image != nil)
        #expect(storedFiles(fixture).count == 1)
    }

    @Test func importWithoutAnAccountFails() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        #expect(await store.importImage(from: try fixture.makeImage("a.jpg", width: 10, height: 10)).value == .failed(.noAccount))
        #expect(!FileManager.default.fileExists(atPath: fixture.pictures.path))
    }

    @Test func importFinishingAfterAnAccountSwitchIsDropped() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        let pending = store.importImage(from: try fixture.makeImage("a.jpg", width: 50, height: 50))
        store.setAccount("bob")   // before the import can finish
        #expect(await pending.value == .discarded)
        #expect(store.image == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.pictures.path) || storedFiles(fixture).isEmpty)
        await store.setAccount("alice").value
        #expect(store.image == nil, "The dropped import must not have been saved for Alice either")
    }

    @Test func importFinishingAfterRemoveIsDropped() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        _ = await store.importImage(from: try fixture.makeImage("old.jpg", width: 30, height: 30)).value
        let pending = store.importImage(from: try fixture.makeImage("new.jpg", width: 60, height: 60))
        store.remove()
        #expect(await pending.value == .discarded)
        #expect(store.image == nil)
        #expect(storedFiles(fixture).isEmpty)
    }

    @Test func lateLoadForThePreviousAccountIsDropped() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let seed = fixture.store()
        await seed.setAccount("alice").value
        _ = await seed.importImage(from: try fixture.makeImage("a.jpg", width: 50, height: 50)).value

        let store = fixture.store()
        let load = store.setAccount("alice")
        store.setAccount("bob")   // switches before Alice's load lands
        await load.value
        #expect(store.account == "bob")
        #expect(store.image == nil)
    }

    @Test func aNewerImportSupersedesAnEarlierOne() async throws {
        let fixture = try PictureFixture(); defer { fixture.cleanUp() }
        let store = fixture.store()
        await store.setAccount("alice").value
        let first = store.importImage(from: try fixture.makeImage("1.jpg", width: 30, height: 30))
        let second = store.importImage(from: try fixture.makeImage("2.jpg", width: 90, height: 90))
        #expect(await first.value == .discarded)
        #expect(await second.value == .imported)
        #expect(store.image?.size == NSSize(width: 90, height: 90))
    }
}
