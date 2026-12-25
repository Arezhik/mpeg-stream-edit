#if os(macOS)
import AppKit
import Observation
import UniformTypeIdentifiers
#endif
import Foundation

public enum PlayerPhase: Equatable, Sendable {
    case empty
    case loading
    case ready
    case missing
    case unsupported
    case missingLibrary
}

#if os(macOS)
@MainActor
@Observable
public final class PlayerModel {
    public private(set) var phase: PlayerPhase = .empty
    public private(set) var time: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var fps: Double = 29.97
    public private(set) var displayAspect: Double = 0
    public private(set) var shuttleRate: Double = 0
    public private(set) var showDamageBanner = false
    public private(set) var statusDetail: String?
    public var volume: Double = 1 {
        didSet { engine.setVolume(volume) }
    }

    public var frameHandler: ((FrameBuffer) -> Void)?

    private var clock = PlaybackClock()
    private var sawFrame = false
    private let engine: MPVEngine
    private let box = MainBox()

    public init() {
        engine = MPVEngine()
        box.model = self
        let box = self.box
        engine.onSnapshot = { box.apply($0) }
        engine.onFrame = { box.present($0) }
        engine.start()
    }

    deinit {
        engine.shutdown()
    }

    public var currentTimecode: String {
        TimecodeFormat.string(seconds: time, fps: fps)
    }

    public var durationTimecode: String {
        TimecodeFormat.string(seconds: duration, fps: fps)
    }

    public var rateBadge: String {
        ShuttleBadge.string(rate: shuttleRate)
    }

    public func open(url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            phase = .missing
            statusDetail = "File not found"
            return
        }
        sawFrame = false
        showDamageBanner = false
        statusDetail = nil
        phase = .loading
        clock = PlaybackClock()
        time = 0
        duration = 0
        shuttleRate = 0
        engine.load(path: url.path)
    }

    public func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.openTypes
        panel.message = "Choose an MPEG-2, VOB, or transport stream."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    public func handle(_ key: TransportKey) {
        guard phase == .ready || phase == .loading else { return }
        let command = clock.handle(key)
        time = clock.time
        shuttleRate = clock.rate
        engine.perform(command)
    }

    public func seek(fraction: Double) {
        guard duration > 0 else { return }
        let command = clock.seek(to: fraction * duration)
        time = clock.time
        shuttleRate = clock.rate
        engine.perform(command)
    }

    public func toggleFullscreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    fileprivate func apply(_ snapshot: EngineSnapshot) {
        if let message = snapshot.failedMessage {
            phase = .missingLibrary
            statusDetail = message
            return
        }
        if snapshot.duration > 0 {
            duration = snapshot.duration
            clock.duration = snapshot.duration
        }
        if snapshot.fps > 1 {
            fps = snapshot.fps
            clock.fps = snapshot.fps
        }
        if snapshot.displayWidth > 0 && snapshot.displayHeight > 0 {
            displayAspect = Double(snapshot.displayWidth) / Double(snapshot.displayHeight)
        }
        if snapshot.time >= 0 && snapshot.duration > 0 {
            time = snapshot.time
            clock.time = snapshot.time
        }
        if snapshot.fileLoaded && phase == .loading && sawFrame {
            phase = .ready
        }
        if snapshot.endError {
            if sawFrame {
                showDamageBanner = true
            } else {
                phase = .unsupported
                statusDetail = "This file can’t be played"
            }
        }
    }

    fileprivate func present(_ frame: FrameBuffer) {
        sawFrame = true
        if phase == .loading { phase = .ready }
        frameHandler?(frame)
    }

    private static let openTypes: [UTType] = [
        "mpg", "mpeg", "vob", "ts", "m2ts", "m2t", "m2p", "dat", "mp4", "mkv", "mov",
    ].compactMap { UTType(filenameExtension: $0) }
}

private final class MainBox: @unchecked Sendable {
    private let lock = NSLock()
    private weak var model: PlayerModel?

    func setModel(_ model: PlayerModel) {
        lock.lock()
        self.model = model
        lock.unlock()
    }

    func apply(_ snapshot: EngineSnapshot) {
        lock.lock()
        let model = self.model
        lock.unlock()
        Task { @MainActor in model?.apply(snapshot) }
    }

    func present(_ frame: FrameBuffer) {
        lock.lock()
        let model = self.model
        lock.unlock()
        Task { @MainActor in model?.present(frame) }
    }
}

private extension MainBox {
    var modelSetter: PlayerModel? {
        get { nil }
        set { if let newValue { setModel(newValue) } }
    }
}

extension MainBox {
    var model: PlayerModel? {
        get { nil }
        set { if let newValue { setModel(newValue) } }
    }
}
#endif
