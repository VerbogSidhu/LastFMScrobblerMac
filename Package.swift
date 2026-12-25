// swift-tools-version: 5.9
import Foundation
import PackageDescription

// The Discord Social SDK cannot be redistributed, so it is not in the repository. The app builds
// without it; scripts/setup-discord-sdk.sh installs a local copy. LASTFM_DISCORD_SDK=0 leaves it out.
let discordLibraries = Context.packageDirectory + "/Vendor/discord_social_sdk/lib/release"
let hasDiscordSDK = Context.environment["LASTFM_DISCORD_SDK"] != "0"
    && FileManager.default.fileExists(atPath: discordLibraries + "/libdiscord_partner_sdk.dylib")

let discordTargets: [Target] = hasDiscordSDK ? [.systemLibrary(name: "CDiscordSDK", path: "Support/CDiscordSDK")] : []

let package = Package(
    name: "LastFM",
    platforms: [.macOS(.v13)],
    targets: discordTargets + [
        .executableTarget(
            name: "LastFM",
            dependencies: hasDiscordSDK ? ["CDiscordSDK"] : [],
            path: "Sources",
            swiftSettings: hasDiscordSDK ? [.define("DISCORD_SOCIAL_SDK")] : [],
            linkerSettings: hasDiscordSDK ? [.unsafeFlags([
                "-L", discordLibraries, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"
            ])] : []
        ),
        .testTarget(name: "LastFMTests", dependencies: ["LastFM"], path: "Tests/LastFMTests")
    ]
)
