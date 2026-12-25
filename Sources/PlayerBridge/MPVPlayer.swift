import Foundation

/// Stub for libmpv integration.
/// Full implementation will embed MPV via C bridge into CAMetalLayer / NSViewRepresentable.
public final class MPVPlayer: @unchecked Sendable {
    public var currentTime: TimeInterval = 0
    public var duration: TimeInterval = 0
    public var isPlaying = false
    
    public init() {}
    
    public func load(url: URL) {
        // TODO: mpv_command loadfile
    }
    
    public func seek(to time: TimeInterval) {
        currentTime = time
        // TODO: mpv_command seek
    }
    
    public func setRate(_ rate: Double) {
        // TODO: playback speed for JKL
    }
    
    public func pause() { isPlaying = false }
    public func play() { isPlaying = true }
}
