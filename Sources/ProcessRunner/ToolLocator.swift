import Foundation

public struct MediaExecutable: Equatable, Sendable {
    public var ffmpeg: URL
    public var ffprobe: URL
}

public enum ToolLocator {
    /// Bundle `Resources/bin` first, then Homebrew. `/usr/bin` is only a last resort.
    public static func locate(bundle: Bundle = .main) -> MediaExecutable? {
        locate(resourceDirectory: bundle.resourceURL) { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func locate(
        resourceDirectory: URL?,
        searchPaths: [String] = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"],
        exists: (String) -> Bool
    ) -> MediaExecutable? {
        guard let ffmpeg = first("ffmpeg", resourceDirectory: resourceDirectory, searchPaths: searchPaths, exists: exists),
              let ffprobe = first("ffprobe", resourceDirectory: resourceDirectory, searchPaths: searchPaths, exists: exists) else {
            return nil
        }
        return MediaExecutable(ffmpeg: ffmpeg, ffprobe: ffprobe)
    }

    private static func first(
        _ name: String,
        resourceDirectory: URL?,
        searchPaths: [String],
        exists: (String) -> Bool
    ) -> URL? {
        var candidates: [String] = []
        if let resourceDirectory {
            candidates.append(resourceDirectory.appendingPathComponent("bin").appendingPathComponent(name).path)
            candidates.append(resourceDirectory.appendingPathComponent(name).path)
        }
        candidates += searchPaths.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name).path }
        guard let path = candidates.first(where: exists) else { return nil }
        return URL(fileURLWithPath: path)
    }
}
