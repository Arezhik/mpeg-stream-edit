import Foundation
import CMPV

public struct FrameBuffer: Sendable {
    public var pixels: Data
    public var width: Int
    public var height: Int
    public var stride: Int
}

public struct EngineSnapshot: Sendable {
    public var time: Double = 0
    public var duration: Double = 0
    public var fps: Double = 0
    public var displayWidth: Int = 0
    public var displayHeight: Int = 0
    public var fileLoaded = false
    public var endError = false
    public var eof = false
    public var failedMessage: String?
}

/// One libmpv core. Client calls stay on `queue`. Frames are BGRA-sized `bgr0`.
public final class MPVEngine: @unchecked Sendable {
    public var onSnapshot: (@Sendable (EngineSnapshot) -> Void)?
    public var onFrame: (@Sendable (FrameBuffer) -> Void)?

    private let queue = DispatchQueue(label: "mpeg-stream-edit.mpv")
    private let flag = NSLock()
    private var running = false
    private var ctx: OpaquePointer?
    private var render: OpaquePointer?
    private var pixels: UnsafeMutableRawPointer?
    private var pixelBytes = 0
    private var renderWidth = 0
    private var renderHeight = 0
    private var sawFrame = false
    private var fileOpen = false
    private let wakeup: Wakeup

    public init() {
        wakeup = Wakeup()
        wakeup.engine = self
    }

    public func start() {
        flag.lock()
        running = true
        flag.unlock()
        queue.async { [weak self] in self?.boot() }
    }

    public func shutdown() {
        flag.lock()
        running = false
        flag.unlock()
        queue.sync { [self] in
            tearDownLocked()
        }
    }

    public func load(path: String) {
        queue.async { [self] in
            guard let ctx else { return }
            sawFrame = false
            fileOpen = true
            _ = mpv_shim_command(ctx, "loadfile", path, "replace", nil)
        }
    }

    public func perform(_ command: TransportCommand) {
        queue.async { [self] in
            guard let ctx else { return }
            switch command {
            case .pause:
                _ = mpv_shim_set_flag(ctx, "pause", 1)
            case .play(let rate):
                let backward = rate < 0
                _ = mpv_shim_set_string(ctx, "play-dir", backward ? "backward" : "forward")
                _ = mpv_shim_set_double(ctx, "speed", abs(rate) == 0 ? 1 : abs(rate))
                _ = mpv_shim_set_flag(ctx, "pause", 0)
            case .seek(let time):
                _ = mpv_shim_set_flag(ctx, "pause", 1)
                _ = mpv_shim_command(ctx, "seek", String(time), "absolute+exact", nil)
            case .frameStep(let frames):
                _ = mpv_shim_set_flag(ctx, "pause", 1)
                let name = frames >= 0 ? "frame-step" : "frame-back-step"
                let count = max(1, abs(frames))
                for _ in 0..<count {
                    _ = mpv_shim_command(ctx, name, nil, nil, nil)
                }
            }
        }
    }

    public func setVolume(_ unit: Double) {
        let value = min(100, max(0, unit * 100))
        queue.async { [self] in
            guard let ctx else { return }
            _ = mpv_shim_set_double(ctx, "volume", value)
        }
    }

    fileprivate func requestFrame() {
        queue.async { [self] in drawIfNeeded() }
    }

    private func stillRunning() -> Bool {
        flag.lock()
        defer { flag.unlock() }
        return running
    }

    private func boot() {
        guard stillRunning() else { return }
        let path = MPVLibrary.path()
        if mpv_shim_open(path) != 0 {
            emit(EngineSnapshot(failedMessage: String(cString: mpv_shim_open_error())))
            return
        }
        guard let ctx = mpv_shim_create() else {
            emit(EngineSnapshot(failedMessage: "mpv_create failed"))
            return
        }
        self.ctx = OpaquePointer(ctx)
        let options = [
            "vo": "libmpv",
            "hwdec": "auto-copy",
            "idle": "yes",
            "keep-open": "yes",
            "pause": "yes",
            "osc": "no",
            "osd-level": "0",
            "input-default-bindings": "no",
            "input-vo-keyboard": "no",
            "terminal": "no",
        ]
        for (key, value) in options {
            _ = mpv_shim_set_option_string(ctx, key, value)
        }
        if mpv_shim_initialize(ctx) < 0 {
            emit(EngineSnapshot(failedMessage: "mpv_initialize failed"))
            tearDownLocked()
            return
        }
        guard let render = mpv_shim_render_create(ctx) else {
            emit(EngineSnapshot(failedMessage: "Could not start the software renderer"))
            tearDownLocked()
            return
        }
        self.render = OpaquePointer(render)
        let user = Unmanaged.passUnretained(wakeup).toOpaque()
        mpv_shim_render_set_wakeup(render, wakeupThunk, user)
        _ = mpv_shim_set_double(ctx, "volume", 100)
        pump()
    }

    private func pump() {
        guard stillRunning(), let ctx else { return }
        var event = mpv_shim_event()
        _ = mpv_shim_poll(ctx, 0.02, &event)
        var snap = mpv_shim_snapshot()
        _ = mpv_shim_snapshot_get(ctx, &snap)
        var published = EngineSnapshot(
            time: snap.has_time != 0 ? snap.time_pos : 0,
            duration: snap.has_duration != 0 ? snap.duration : 0,
            fps: snap.has_fps != 0 ? snap.fps : 0,
            displayWidth: snap.has_size != 0 ? Int(snap.dwidth) : 0,
            displayHeight: snap.has_size != 0 ? Int(snap.dheight) : 0,
            eof: snap.has_eof != 0 && snap.eof != 0
        )
        if event.event_id == 8 { published.fileLoaded = true }
        if event.event_id == 7 && event.end_reason == 4 {
            published.endError = true
        }
        if fileOpen { emit(published) }
        if snap.has_size != 0 && snap.dwidth > 0 && snap.dheight > 0 {
            renderWidth = Int(snap.dwidth)
            renderHeight = Int(snap.dheight)
        }
        drawIfNeeded()
        queue.async { [weak self] in self?.pump() }
    }

    private func drawIfNeeded() {
        guard let render, renderWidth > 1, renderHeight > 1 else { return }
        let flags = mpv_shim_render_update(render)
        if flags & 1 == 0 && sawFrame { return }
        let stride = renderWidth * 4
        let bytes = stride * renderHeight
        if bytes != pixelBytes {
            pixels.map { free($0) }
            pixels = malloc(bytes)
            pixelBytes = bytes
        }
        guard let pixels else { return }
        if mpv_shim_render_sw(render, Int32(renderWidth), Int32(renderHeight), Int32(stride), pixels) < 0 {
            return
        }
        mpv_shim_render_report_swap(render)
        sawFrame = true
        let data = Data(bytes: pixels, count: bytes)
        let frame = FrameBuffer(pixels: data, width: renderWidth, height: renderHeight, stride: stride)
        onFrame?(frame)
    }

    private func emit(_ snapshot: EngineSnapshot) {
        onSnapshot?(snapshot)
    }

    private func tearDownLocked() {
        if let render {
            mpv_shim_render_free(render)
            self.render = nil
        }
        if let ctx {
            mpv_shim_destroy(ctx)
            self.ctx = nil
        }
        if let pixels {
            free(pixels)
            self.pixels = nil
            pixelBytes = 0
        }
    }
}

private final class Wakeup {
    weak var engine: MPVEngine?
    func fire() { engine?.requestFrame() }
}

private func wakeupThunk(_ user: UnsafeMutableRawPointer?) {
    guard let user else { return }
    Unmanaged<Wakeup>.fromOpaque(user).takeUnretainedValue().fire()
}

enum MPVLibrary {
    static func path() -> String {
        let candidates = bundleCandidates() + [
            "/opt/homebrew/lib/libmpv.2.dylib",
            "/usr/local/lib/libmpv.2.dylib",
            "libmpv.2.dylib",
        ]
        return candidates.first { $0 == "libmpv.2.dylib" || FileManager.default.fileExists(atPath: $0) } ?? "libmpv.2.dylib"
    }

    private static func bundleCandidates() -> [String] {
        guard let resource = Bundle.main.resourceURL else { return [] }
        return [
            resource.appendingPathComponent("libmpv.2.dylib").path,
            resource.appendingPathComponent("bin/libmpv.2.dylib").path,
        ]
    }
}
