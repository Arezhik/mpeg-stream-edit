import Foundation

public enum PlayerPhase: Equatable, Sendable {
    case empty
    case loading
    case ready
    case missing
    case unsupported
    case missingLibrary
    /// Neither a frame nor playback arrived before the load timeout.
    case error
}
