import Foundation
import CMPV
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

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
    public var audioPlayable = false
    public var failedMessage: String?
}

/// One libmpv core. Client calls stay on `queue`. Frames are `bgr0` (BGRA layout, alpha ignored).
public final class MPVEngine: @unchecked Sendable {
    public var onSnapshot: (@Sendable (EngineSnapshot) -> Void)?
    public var onFrame: (@Sendable (FrameBuffer) -> Void)?

    private let queue = DispatchQueue(label: "mpeg-stream-edit.mpv")
    private let flag = NSLock()
    private var running = false
    private var ctx: UnsafeMutableRawPointer?
    private var render: UnsafeMutableRawPointer?
    private var pixels: UnsafeMutableRawPointer?
    private var pixelBytes = 0
    private var renderWidth = 0
    private var renderHeight = 0
    private var sawFrame = false
    private var fileOpen = false
    private var loadQueue = EngineLoadQueue()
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
        queue.sync {
            self.tearDownLocked()
        }
    }

    public func load(path: String) {
        queue.async {
            switch self.loadQueue.requestLoad(path) {
            case .queued:
                return
            case .loadNow(let path):
                self.performLoad(path)
            case .fail(let message):
                self.emit(EngineSnapshot(failedMessage: message))
            }
        }
    }

    public func perform(_ command: TransportCommand) {
        queue.async {
            guard let ctx = self.ctx else { return }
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
                _ = mpv_shim_set_string(ctx, "video-sync", "audio")
                _ = mpv_shim_command(ctx, "seek", Self.timestamp(time), "absolute+exact", nil)
            case .reposition(let time):
                _ = mpv_shim_command(ctx, "seek", Self.timestamp(time), "absolute+exact", nil)
            case .frameStep(let frames):
                _ = mpv_shim_set_flag(ctx, "pause", 1)
                _ = mpv_shim_set_string(ctx, "video-sync", "audio")
                let name = frames >= 0 ? "frame-step" : "frame-back-step"
                for _ in 0..<max(1, abs(frames)) {
                    _ = mpv_shim_command(ctx, name, nil, nil, nil)
                }
            }
        }
    }

    /// Show the previous frame.
    ///
    /// Not `frame-back-step`. That command seeks (mpv manual: `frame-step -1 seek`)
    /// and, with `hwdec=auto-copy`, did not present a new picture on MPEG-2
    /// (issue #12, attempt 2). `deinterlace=auto` plus the default
    /// `hr-seek-framedrop=yes` also skips the target frame (mpv manual,
    /// `--hr-seek-framedrop`). Seek inside the previous frame instead, and
    /// detach `video-sync` so the audio clock cannot pull the picture back.
    public func stepBack(to sourceTime: TimeInterval) {
        queue.async {
            guard let ctx = self.ctx else { return }
            _ = mpv_shim_set_flag(ctx, "pause", 1)
            _ = mpv_shim_set_string(ctx, "video-sync", "desync")
            _ = mpv_shim_set_string(ctx, "hr-seek-framedrop", "no")
            _ = mpv_shim_command(ctx, "seek", Self.timestamp(sourceTime), "absolute+exact", nil)
        }
    }

    /// Play from a source time. Used after `stepBack`, which leaves `video-sync=desync`.
    /// The seek runs before audio sync is restored so play does not jump to the old clock.
    public func play(rate: Double, anchoredAt sourceTime: TimeInterval) {
        queue.async {
            guard let ctx = self.ctx else { return }
            let backward = rate < 0
            _ = mpv_shim_set_flag(ctx, "pause", 1)
            _ = mpv_shim_command(ctx, "seek", Self.timestamp(sourceTime), "absolute+exact", nil)
            _ = mpv_shim_set_string(ctx, "video-sync", "audio")
            _ = mpv_shim_set_string(ctx, "play-dir", backward ? "backward" : "forward")
            let speed = abs(rate) == 0 ? 1 : abs(rate)
            _ = mpv_shim_set_double(ctx, "speed", speed)
            _ = mpv_shim_set_flag(ctx, "pause", 0)
        }
    }

    public func setVolume(_ unit: Double) {
        let value = min(100, max(0, unit * 100))
        queue.async {
            guard let ctx = self.ctx else { return }
            _ = mpv_shim_set_double(ctx, "volume", value)
        }
    }

    fileprivate func requestFrame() {
        queue.async { self.drawIfNeeded() }
    }

    private func stillRunning() -> Bool {
        flag.lock()
        defer { flag.unlock() }
        return running
    }

    private func boot() {
        guard stillRunning() else { return }
        if mpv_shim_open(MPVLibrary.path()) != 0 {
            failBoot(String(cString: mpv_shim_open_error()), destroy: false)
            return
        }
        guard let ctx = mpv_shim_create() else {
            failBoot("mpv_create failed", destroy: false)
            return
        }
        self.ctx = ctx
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
            "deinterlace": "auto",
            // Precise seeks. framedrop=no is required so deinterlace does not
            // skip the target frame on a backward step (mpv manual).
            "hr-seek": "yes",
            "hr-seek-framedrop": "no",
        ]
        for (key, value) in options {
            _ = mpv_shim_set_option_string(ctx, key, value)
        }
        if mpv_shim_initialize(ctx) < 0 {
            failBoot("mpv_initialize failed", destroy: true)
            return
        }
        guard let render = mpv_shim_render_create(ctx) else {
            failBoot("Could not start the software renderer", destroy: true)
            return
        }
        self.render = render
        let user = Unmanaged.passUnretained(wakeup).toOpaque()
        mpv_shim_render_set_wakeup(render, wakeupThunk, user)
        _ = mpv_shim_set_double(ctx, "volume", 100)
        _ = mpv_shim_set_string(ctx, "deinterlace", "auto")
        if let pending = loadQueue.bootSucceeded() {
            performLoad(pending)
        }
        pump()
    }

    private func failBoot(_ message: String, destroy: Bool) {
        loadQueue.bootFailed(message)
        emit(EngineSnapshot(failedMessage: message))
        if destroy { tearDownLocked() }
    }

    private func performLoad(_ path: String) {
        guard let ctx else { return }
        sawFrame = false
        fileOpen = true
        _ = mpv_shim_set_string(ctx, "video-sync", "audio")
        _ = mpv_shim_command(ctx, "loadfile", path, "replace", nil)
    }

    private func pump() {
        guard stillRunning(), let ctx else { return }
        let eventPtr = UnsafeMutablePointer<mpv_shim_event>.allocate(capacity: 1)
        defer { eventPtr.deallocate() }
        _ = mpv_shim_poll(ctx, 0.02, eventPtr)
        let event = eventPtr.pointee

        let snapPtr = UnsafeMutablePointer<mpv_shim_snapshot>.allocate(capacity: 1)
        defer { snapPtr.deallocate() }
        _ = mpv_shim_snapshot_get(ctx, snapPtr)
        let snap = snapPtr.pointee

        if fileOpen {
            var published = EngineSnapshot(
                time: snap.has_time != 0 ? snap.time_pos : 0,
                duration: snap.has_duration != 0 ? snap.duration : 0,
                fps: snap.has_fps != 0 ? snap.fps : 0,
                displayWidth: snap.has_size != 0 ? Int(snap.dwidth) : 0,
                displayHeight: snap.has_size != 0 ? Int(snap.dheight) : 0,
                eof: snap.has_eof != 0 && snap.eof != 0
            )
            if event.event_id == 8 { published.fileLoaded = true }
            if event.event_id == 7 && event.end_reason == 4 { published.endError = true }
            if snap.has_audio != 0 { published.audioPlayable = true }
            emit(published)
        }
        if snap.has_size != 0 && snap.dwidth > 1 && snap.dheight > 1 {
            renderWidth = Int(snap.dwidth)
            renderHeight = Int(snap.dheight)
        }
        drawIfNeeded()
        guard stillRunning() else { return }
        queue.async { [weak self] in self?.pump() }
    }

    private func drawIfNeeded() {
        guard let render, renderWidth > 1, renderHeight > 1 else { return }
        let flags = mpv_shim_render_update(render)
        if (flags & 1) == 0 && sawFrame { return }
        let stride = renderWidth * 4
        let bytes = stride * renderHeight
        if bytes != pixelBytes {
            if let pixels { free(pixels) }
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
        onFrame?(FrameBuffer(pixels: data, width: renderWidth, height: renderHeight, stride: stride))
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

/// `Contents/Frameworks` first, then bundle Resources, then Homebrew.
internal enum MPVLibrary {
    static func path(
        frameworksDirectory: URL? = Bundle.main.privateFrameworksURL,
        resourceDirectory: URL? = Bundle.main.resourceURL,
        searchPaths: [String] = ["/opt/homebrew/lib", "/usr/local/lib"],
        exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> String {
        let name = "libmpv.2.dylib"
        var candidates: [String] = []
        if let frameworksDirectory {
            candidates.append(frameworksDirectory.appendingPathComponent(name).path)
        }
        if let resourceDirectory {
            candidates.append(resourceDirectory.appendingPathComponent(name).path)
            candidates.append(resourceDirectory.appendingPathComponent("bin").appendingPathComponent(name).path)
        }
        candidates += searchPaths.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name).path
        }
        candidates.append(name)
        return candidates.first { $0 == name || exists($0) } ?? name
    }
}

extension MPVEngine {
    fileprivate static func timestamp(_ time: TimeInterval) -> String {
        String(format: "%.6f", time)
    }
}
