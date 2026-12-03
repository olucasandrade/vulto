import Foundation

public enum ExecutableSource: String, Codable, Sendable {
    case path
    case userInstall
    case applicationSupport
}

public struct LocatedExecutable: Equatable, Sendable {
    public var path: String
    public var source: ExecutableSource

    public init(path: String, source: ExecutableSource) {
        self.path = path
        self.source = source
    }
}

public enum PinnedBinary {
    /// GitHub release asset verified 2026-11-26 via the releases API.
    /// Re-check `opencode --version` before M1; the tag and the CLI's printed
    /// version have diverged in the past.
    public static let openCodeVersion = "v1.19.6"
    public static let openCodeDarwinArm64Name = "opencode-darwin-arm64.zip"
    public static let openCodeDarwinArm64SHA256 =
        "c0be3f34dde2fdcb31b25120f303c6ed5b69b828f16e5e0fbecff21a882adda1"
    public static let openCodeDarwinIntelSHA256 =
        "5f08d3f7d7555fdef8025f57aef89c5bc2448460827d4e225f815a308ce6976b"
    public static let openCodeDarwinIntelURL = StaticURL.make(
        "https://github.com/anomalyco/opencode/releases/download/v1.19.6/opencode-darwin-x64-baseline.zip"
    )
    public static let openCodeDarwinArm64URL = StaticURL.make(
        "https://github.com/anomalyco/opencode/releases/download/v1.19.6/opencode-darwin-arm64.zip"
    )
}

public enum StaticURL {
    public static func make(_ string: String) -> URL {
        guard let url = URL(string: string) else {
            preconditionFailure("programmer error: invalid static URL \(string)")
        }
        return url
    }
}

public enum OpenCodeLocator {
    /// Search order:
    /// 1. The absolute path from `which opencode` / a PATH lookup, if it exists.
    /// 2. `~/.opencode/bin/opencode` (the official installer location).
    /// 3. `~/Library/Application Support/Vulto/agents/opencode-<version>/opencode`
    ///    (the checksummed fallback unpacked by M1).
    public static func locate(
        pathHit: String?,
        home: URL,
        fileExists: (String) -> Bool
    ) -> LocatedExecutable? {
        if let pathHit, !pathHit.isEmpty, fileExists(pathHit) {
            return LocatedExecutable(path: pathHit, source: .path)
        }
        let userInstall = home
            .appendingPathComponent(".opencode/bin/opencode")
            .path
        if fileExists(userInstall) {
            return LocatedExecutable(path: userInstall, source: .userInstall)
        }
        let vendored = VultoPaths.agentsDirectory(home: home)
            .appendingPathComponent("opencode-\(PinnedBinary.openCodeVersion)")
            .appendingPathComponent("opencode")
            .path
        if fileExists(vendored) {
            return LocatedExecutable(path: vendored, source: .applicationSupport)
        }
        return nil
    }
}
