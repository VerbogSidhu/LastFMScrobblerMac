import Foundation

/// Where presence updates go. Tests use a recording fake; the app uses the Discord Social SDK.
@MainActor
protocol DiscordPresenceTransport: AnyObject {
    /// `completion` receives nil on success or a message to show.
    func update(_ presence: DiscordPresence, applicationID: UInt64, completion: @escaping @MainActor (String?) -> Void)
    func clear()
    /// Delivers pending SDK callbacks on the main thread.
    func runCallbacks()
}

enum DiscordSDK {
    /// nil when this build was made without the SDK (it is not part of the repository).
    @MainActor static func makeTransport() -> DiscordPresenceTransport? {
        #if DISCORD_SOCIAL_SDK
        return DiscordSocialClient()
        #else
        return nil
        #endif
    }

    static var isIncluded: Bool {
        #if DISCORD_SOCIAL_SDK
        return true
        #else
        return false
        #endif
    }
}

#if DISCORD_SOCIAL_SDK
import CDiscordSDK

/// Rich Presence through the Discord app running on this Mac. It never calls `Client::Connect`, so
/// there is no Discord sign-in and no token to store.
@MainActor
final class DiscordSocialClient: DiscordPresenceTransport {
    private final class Completion {
        let call: @MainActor (String?) -> Void
        init(_ call: @escaping @MainActor (String?) -> Void) { self.call = call }
    }

    // Heap allocated because the SDK keeps using the same address between calls.
    private let client = UnsafeMutablePointer<Discord_Client>.allocate(capacity: 1)
    private var applicationID: UInt64?

    init() {
        client.initialize(to: Discord_Client())
        Discord_Client_Init(client)
    }

    deinit {
        Discord_Client_Drop(client)
        client.deallocate()
    }

    func update(_ presence: DiscordPresence, applicationID: UInt64, completion: @escaping @MainActor (String?) -> Void) {
        if self.applicationID != applicationID {
            Discord_Client_SetApplicationId(client, applicationID)
            self.applicationID = applicationID
        }

        var activity = Discord_Activity()
        Discord_Activity_Init(&activity)
        defer { Discord_Activity_Drop(&activity) }
        // Replaces the Discord application's own name in "Listening to …".
        Self.withString(DiscordPresence.activityName) { if let name = $0 { Discord_Activity_SetName(&activity, name.pointee) } }
        Discord_Activity_SetType(&activity, Discord_ActivityTypes_Listening)
        // The line under the user's name in member lists: the artist (state), or the title without one.
        var display = presence.artist == nil ? Discord_StatusDisplayTypes_Details : Discord_StatusDisplayTypes_State
        Discord_Activity_SetStatusDisplayType(&activity, &display)
        Self.withString(presence.title) { Discord_Activity_SetDetails(&activity, $0) }
        Self.withString(presence.titleURL) { Discord_Activity_SetDetailsUrl(&activity, $0) }
        Self.withString(presence.artist) { Discord_Activity_SetState(&activity, $0) }
        Self.withString(presence.artistURL) { Discord_Activity_SetStateUrl(&activity, $0) }

        var timestamps = Discord_ActivityTimestamps()
        Discord_ActivityTimestamps_Init(&timestamps)
        defer { Discord_ActivityTimestamps_Drop(&timestamps) }
        Discord_ActivityTimestamps_SetStart(&timestamps, Self.milliseconds(presence.start))
        if let end = presence.end { Discord_ActivityTimestamps_SetEnd(&timestamps, Self.milliseconds(end)) }
        Discord_Activity_SetTimestamps(&activity, &timestamps)

        if presence.artworkURL != nil {
            var assets = Discord_ActivityAssets()
            Discord_ActivityAssets_Init(&assets)
            defer { Discord_ActivityAssets_Drop(&assets) }
            Self.withString(presence.artworkURL) { Discord_ActivityAssets_SetLargeImage(&assets, $0) }
            // No large text: on a Listening card Discord prints it as a third line as well as on hover.
            Discord_Activity_SetAssets(&activity, &assets)
        }

        Discord_Client_UpdateRichPresence(client, &activity, { result, context in
            // The callback owns the result, and runs inside Discord_RunCallbacks on the main thread.
            var message: String?
            if let result {
                if !Discord_ClientResult_Successful(result) {
                    var text = Discord_String()
                    Discord_ClientResult_Error(result, &text)
                    message = DiscordSocialClient.takeString(text)
                    if message?.isEmpty != false { message = "No answer from Discord. Check that it is open on this Mac." }
                }
                Discord_ClientResult_Drop(result)
            }
            guard let context else { return }
            let completion = Unmanaged<Completion>.fromOpaque(context).takeUnretainedValue()
            let outcome = message
            MainActor.assumeIsolated { completion.call(outcome) }
        }, { context in
            if let context { Unmanaged<Completion>.fromOpaque(context).release() }
        }, Unmanaged.passRetained(Completion(completion)).toOpaque())
    }

    func clear() { Discord_Client_ClearRichPresence(client) }

    func runCallbacks() { Discord_RunCallbacks() }

    private static func milliseconds(_ date: Date) -> UInt64 { UInt64(max(0, date.timeIntervalSince1970 * 1000)) }

    /// The SDK copies the bytes during the call; nil means "not set".
    private static func withString(_ value: String?, _ body: (UnsafeMutablePointer<Discord_String>?) -> Void) {
        guard let value else { return body(nil) }
        var bytes = Array(value.utf8)
        bytes.withUnsafeMutableBufferPointer { buffer in
            var string = Discord_String(ptr: buffer.baseAddress, size: buffer.count)
            body(&string)
        }
    }

    /// Strings the SDK returns belong to the caller.
    nonisolated private static func takeString(_ value: Discord_String) -> String {
        guard let pointer = value.ptr else { return "" }
        defer { Discord_Free(pointer) }
        return String(decoding: UnsafeBufferPointer(start: pointer, count: value.size), as: UTF8.self)
    }
}
#endif
