import AppKit
import CoreServices
import ScriptingBridge

enum PlaybackState: Equatable, Sendable {
    case playing, paused, stopped, notRunning
}

struct PlayerSnapshot: Sendable {
    var state: PlaybackState
    var track: TrackInfo?
    var position: TimeInterval
    /// AppleScript error number, if the call failed. -1743 means Automation access was denied.
    var errorCode: Int?
    var errorMessage: String?
    /// Which reader produced this: "ScriptingBridge", "AppleScript" or "AppleScript (position only)".
    var method: String = ""
}

/// Reads Apple Music's state, trying three ways in order until one answers:
/// 1. ScriptingBridge (plain Apple events, no script to compile),
/// 2. a full AppleScript,
/// 3. a one-line AppleScript that only asks for state and position.
/// Everything here runs on one background queue owned by LyricsController, never the
/// main thread. Errors are kept so the log shows exactly what failed.
final class MusicBridge: NSObject, SBApplicationDelegate, NowPlayingSource, @unchecked Sendable {
    static let bundleID = "com.apple.Music"
    let id = "music"
    let displayName = "Apple Music"
    static let notAuthorized = -1743

    private var script: NSAppleScript?
    private var positionScript: NSAppleScript?
    private var sbApp: SBApplication?
    private var sbError: NSError?
    /// Error from each method on the last poll, for the log.
    private(set) var lastFailures: [String] = []

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
    }

    var isMusicRunning: Bool { isRunning }

    /// Asks macOS whether we may send Apple events to Music. With `ask` true and no
    /// answer on record, this shows the "Last.fm wants access to control Music"
    /// prompt and adds the app to System Settings > Privacy & Security > Automation.
    /// 0 = allowed, -1743 = denied, -1744 = would need to ask, -600 = Music not running.
    static func checkPermission(ask: Bool) async -> OSStatus {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Music")
                var status: OSStatus = -1
                if let desc = target.aeDesc {
                    status = AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
                }
                continuation.resume(returning: status)
            }
        }
    }

    // Numbers come back as real AppleScript numbers, so the decimal separator of
    // the Mac's region never matters.
    // Variable names avoid AppleScript reserved words ("st", "rd", "th" and "nd" are
    // ordinal suffixes, which is why a variable called st failed to compile).
    private static let source = """
    if application "Music" is running then
        with timeout of 2 seconds
            tell application "Music"
                set playerStateValue to player state
                if playerStateValue is stopped then return {"stopped"}
                set stateLabel to "paused"
                if playerStateValue is playing or playerStateValue is fast forwarding or playerStateValue is rewinding then set stateLabel to "playing"
                set positionValue to 0
                try
                    set positionValue to player position
                end try
                try
                    set currentSong to current track
                    set songName to name of currentSong
                    set songArtist to artist of currentSong
                    set songAlbum to album of currentSong
                    set songID to persistent ID of currentSong
                on error
                    return {stateLabel, "", "", "", 0, positionValue, ""}
                end try
                set songDuration to 0
                try
                    set songDuration to duration of currentSong
                end try
                return {stateLabel, songName, songArtist, songAlbum, songDuration, positionValue, songID}
            end tell
        end timeout
    else
        return {"notRunning"}
    end if
    """

    /// Call on the controller's Music queue only.
    func snapshot() -> PlayerSnapshot {
        lastFailures = []
        // Every reader below would launch Music if it weren't open, so check first.
        guard isMusicRunning else {
            return PlayerSnapshot(state: .notRunning, track: nil, position: 0, method: "running check")
        }
        let sb = scriptingBridgeSnapshot()
        if sb.errorCode == nil { return sb }
        lastFailures.append("ScriptingBridge \(sb.errorCode ?? 0): \(sb.errorMessage ?? "")")

        let full = appleScriptSnapshot()
        if full.errorCode == nil { return full }
        lastFailures.append("AppleScript \(full.errorCode ?? 0): \(full.errorMessage ?? "")")

        let small = positionOnlySnapshot()
        if small.errorCode == nil { return small }
        lastFailures.append("AppleScript (position only) \(small.errorCode ?? 0): \(small.errorMessage ?? "")")

        // A denial anywhere wins, so the app can ask for access.
        for attempt in [sb, full, small] where attempt.errorCode == Self.notAuthorized {
            return attempt
        }
        return small
    }

    // MARK: 1. ScriptingBridge

    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: Error) -> Any? {
        sbError = error as NSError
        return nil
    }

    private func scriptingBridgeSnapshot() -> PlayerSnapshot {
        if sbApp == nil {
            sbApp = SBApplication(bundleIdentifier: Self.bundleID)
            sbApp?.delegate = self
            sbApp?.timeout = 90 // ticks (1/60 s), so 1.5 seconds
        }
        guard let app = sbApp else {
            return failure(-1, "Couldn't create a ScriptingBridge link to Music", method: "ScriptingBridge")
        }
        guard app.isRunning else {
            return PlayerSnapshot(state: .notRunning, track: nil, position: 0, method: "ScriptingBridge")
        }
        sbError = nil

        let rawState = (sbValue(app, "playerState") as? NSNumber)?.uint32Value
        if let error = sbError { return failure(error, method: "ScriptingBridge") }
        guard let rawState else {
            return failure(-2, "Music returned no player state", method: "ScriptingBridge")
        }

        let state: PlaybackState
        switch Self.fourCC(rawState) {
        case "kPSS": return PlayerSnapshot(state: .stopped, track: nil, position: 0, method: "ScriptingBridge")
        case "kPSp": state = .paused
        default: state = .playing // kPSP playing, kPSF fast forwarding, kPSR rewinding
        }

        let position = (sbValue(app, "playerPosition") as? NSNumber)?.doubleValue
        if let error = sbError { return failure(error, method: "ScriptingBridge") }
        guard let position else {
            return failure(-2, "Music returned no player position", method: "ScriptingBridge")
        }

        var track: TrackInfo?
        if let current = sbValue(app, "currentTrack") as? NSObject, sbError == nil {
            let title = sbValue(current, "name") as? String ?? ""
            if !title.isEmpty, sbError == nil {
                track = TrackInfo(
                    persistentID: sbValue(current, "persistentID") as? String ?? "",
                    title: title,
                    artist: sbValue(current, "artist") as? String ?? "",
                    album: sbValue(current, "album") as? String ?? "",
                    duration: (sbValue(current, "duration") as? NSNumber)?.doubleValue ?? 0
                )
            }
        }
        // A missing track (radio, some streams) isn't fatal; the controller keeps
        // the track it learned from Music's notification and uses this position.
        sbError = nil
        return PlayerSnapshot(state: state, track: track, position: position, method: "ScriptingBridge")
    }

    /// KVC on a ScriptingBridge object, without crashing if Music doesn't have that property.
    private func sbValue(_ object: NSObject, _ key: String) -> Any? {
        guard object.responds(to: NSSelectorFromString(key)) else {
            sbError = NSError(domain: "LyricsOverlay", code: -4,
                              userInfo: [NSLocalizedDescriptionKey: "Music's scripting has no '\(key)' (\(type(of: object)))"])
            return nil
        }
        return object.value(forKey: key)
    }

    private static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> UInt32($0)) & 0xff) }
        return String(bytes: bytes, encoding: .macOSRoman) ?? ""
    }

    private func failure(_ error: NSError, method: String) -> PlayerSnapshot {
        failure(error.code, error.localizedDescription, method: method)
    }

    private func failure(_ code: Int, _ message: String, method: String) -> PlayerSnapshot {
        PlayerSnapshot(state: .stopped, track: nil, position: 0, errorCode: code, errorMessage: message, method: method)
    }

    // MARK: 3. One-line AppleScript

    private func positionOnlySnapshot() -> PlayerSnapshot {
        if positionScript == nil {
            positionScript = NSAppleScript(source: Self.positionSource)
        }
        guard let positionScript else {
            return failure(-1, "Couldn't create the position script", method: "AppleScript (position only)")
        }
        var error: NSDictionary?
        let result = positionScript.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -1
            return failure(code, error[NSAppleScript.errorMessage] as? String ?? "", method: "AppleScript (position only)")
        }
        let stateName = (result.atIndex(1)?.stringValue ?? "").lowercased()
        let position = result.atIndex(2)?.doubleValue ?? 0
        let state: PlaybackState = stateName == "stopped" ? .stopped : (stateName == "paused" ? .paused : .playing)
        return PlayerSnapshot(state: state, track: nil, position: position, method: "AppleScript (position only)")
    }

    private static let positionSource = """
    with timeout of 2 seconds
        tell application id "com.apple.Music" to return {player state as string, player position}
    end timeout
    """

    // MARK: 2. Full AppleScript

    private func appleScriptSnapshot() -> PlayerSnapshot {
        if script == nil {
            let compiled = NSAppleScript(source: Self.source)
            var compileError: NSDictionary?
            if compiled?.compileAndReturnError(&compileError) != true {
                LyricsLog.write("AppleScript failed to compile: \(compileError ?? [:])")
            }
            script = compiled
        }
        guard let script else {
            return failure(-1, "Couldn't create the AppleScript", method: "AppleScript")
        }

        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue ?? -1
            let message = error[NSAppleScript.errorMessage] as? String ?? ""
            return failure(code, message, method: "AppleScript")
        }

        guard result.numberOfItems >= 1, let stateName = result.atIndex(1)?.stringValue else {
            return failure(-3, "Unexpected reply from Music: \(result)", method: "AppleScript")
        }
        switch stateName {
        case "notRunning":
            return PlayerSnapshot(state: .notRunning, track: nil, position: 0, method: "AppleScript")
        case "stopped":
            return PlayerSnapshot(state: .stopped, track: nil, position: 0, method: "AppleScript")
        default:
            break
        }
        guard result.numberOfItems >= 7 else {
            return failure(-3, "Unexpected reply from Music: \(result)", method: "AppleScript")
        }

        let state: PlaybackState = stateName == "playing" ? .playing : .paused
        let title = result.atIndex(2)?.stringValue ?? ""
        let track = TrackInfo(
            persistentID: result.atIndex(7)?.stringValue ?? "",
            title: title,
            artist: result.atIndex(3)?.stringValue ?? "",
            album: result.atIndex(4)?.stringValue ?? "",
            duration: result.atIndex(5)?.doubleValue ?? 0
        )
        return PlayerSnapshot(
            state: state,
            track: title.isEmpty ? nil : track,
            position: result.atIndex(6)?.doubleValue ?? 0,
            method: "AppleScript"
        )
    }
}
