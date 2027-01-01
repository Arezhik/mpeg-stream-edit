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
    /// mpv `demuxer-start-time` when the property read succeeded and was finite.
    public var demuxerStartTime: TimeInterval?
    /// Nil until `track-list` has been read after this file loads.
    /// True when that list contains a `sub` track.
    public var closedCaptionsPresent: Bool?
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
    private var propertyShots: [(due: Date, label: String)] = []
    /// Latest paused forward seek. An older queued seek is a no-op once a newer one exists.
    private let exactLock = NSLock()
    private var exactGeneration: UInt64 = 0
    var onCommand: (@Sendable (String) -> Void)?
    private let wakeup: Wakeup
    /// mpv `sub-visibility`. Written from any thread; boot and property sets read it on `queue`.
    private let captionLock = NSLock()
    private var subtitleVisibility = "yes"
    /// Set when this load has seen FILE_LOADED. Cleared at the start of the next load.
    private var sawFileLoadedEvent = false
    /// Nil until track-list is read for the open file. Not carried across loads.
    private var knownCaptionsPresent: Bool?

    private static let watchedProperties = [
        "time-pos", "playback-time", "demuxer-start-time", "seeking", "pause",
        "video-sync", "hr-seek", "hr-seek-framedrop", "hwdec-current", "core-idle",
        "eof-reached", "estimated-vf-fps",
    ]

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
            NavDiagnostics.shared.log("mpv-cmd", "load request path=\(path)")
            switch self.loadQueue.requestLoad(path) {
            case .queued:
                NavDiagnostics.shared.log("mpv-cmd", "load queued path=\(path)")
                return
            case .loadNow(let path):
                self.performLoad(path)
            case .fail(let message):
                NavDiagnostics.shared.log("mpv-cmd", "load fail path=\(path) message=\(message)")
                self.emit(EngineSnapshot(failedMessage: message))
            }
        }
    }

    public func perform(_ command: TransportCommand) {
        queue.async {
            switch command {
            case .seek(let time):
                self.onCommand?("seek \(Self.timestamp(time))")
            case .reposition(let time):
                self.onCommand?("reposition \(Self.timestamp(time))")
            default:
                break
            }
            guard let ctx = self.ctx else {
                NavDiagnostics.shared.log("mpv-cmd", "perform \(Self.describe(command)) ctx=nil")
                return
            }
            switch command {
            case .pause:
                self.logProperties(ctx, "pause before")
                let rc = mpv_shim_set_flag(ctx, "pause", 1)
                NavDiagnostics.shared.log("mpv-set", "pause set_flag pause=1 rc=\(rc)")
                self.logProperties(ctx, "pause after-call")
                self.schedulePropertyShots("pause")
            case .play(let rate):
                self.logProperties(ctx, "play(\(rate)) before")
                let backward = rate < 0
                let dir = backward ? "backward" : "forward"
                let dirRC = mpv_shim_set_string(ctx, "play-dir", dir)
                NavDiagnostics.shared.log("mpv-set", "play set_string play-dir=\(dir) rc=\(dirRC)")
                let speed = abs(rate) == 0 ? 1 : abs(rate)
                let speedRC = mpv_shim_set_double(ctx, "speed", speed)
                NavDiagnostics.shared.log("mpv-set", "play set_double speed=\(speed) rc=\(speedRC)")
                let pauseRC = mpv_shim_set_flag(ctx, "pause", 0)
                NavDiagnostics.shared.log("mpv-set", "play set_flag pause=0 rc=\(pauseRC)")
                self.logProperties(ctx, "play(\(rate)) after-call")
                self.schedulePropertyShots("play(\(rate))")
            case .seek(let time):
                NavDiagnostics.shared.markNavigation()
                let stamp = Self.timestamp(time)
                self.logProperties(ctx, "seek \(stamp) absolute+exact before")
                let pauseRC = mpv_shim_set_flag(ctx, "pause", 1)
                NavDiagnostics.shared.log("mpv-set", "seek set_flag pause=1 rc=\(pauseRC)")
                let syncRC = mpv_shim_set_string(ctx, "video-sync", "audio")
                NavDiagnostics.shared.log("mpv-set", "seek set_string video-sync=audio rc=\(syncRC)")
                let rc = mpv_shim_command(ctx, "seek", stamp, "absolute+exact", nil)
                NavDiagnostics.shared.log("mpv-cmd", "seek \(stamp) absolute+exact rc=\(rc)")
                self.logProperties(ctx, "seek \(stamp) absolute+exact after-call")
                self.schedulePropertyShots("seek \(stamp)")
            case .reposition(let time):
                NavDiagnostics.shared.markNavigation()
                let stamp = Self.timestamp(time)
                self.logProperties(ctx, "reposition \(stamp) absolute+exact before")
                let rc = mpv_shim_command(ctx, "seek", stamp, "absolute+exact", nil)
                NavDiagnostics.shared.log("mpv-cmd", "reposition seek \(stamp) absolute+exact rc=\(rc)")
                self.logProperties(ctx, "reposition \(stamp) absolute+exact after-call")
                self.schedulePropertyShots("reposition \(stamp)")
            case .frameStep(let frames):
                NavDiagnostics.shared.markNavigation()
                self.logProperties(ctx, "frameStep(\(frames)) before")
                let pauseRC = mpv_shim_set_flag(ctx, "pause", 1)
                NavDiagnostics.shared.log("mpv-set", "frameStep set_flag pause=1 rc=\(pauseRC)")
                let syncRC = mpv_shim_set_string(ctx, "video-sync", "audio")
                NavDiagnostics.shared.log("mpv-set", "frameStep set_string video-sync=audio rc=\(syncRC)")
                let name = frames >= 0 ? "frame-step" : "frame-back-step"
                let count = max(1, abs(frames))
                for index in 0..<count {
                    let rc = mpv_shim_command(ctx, name, nil, nil, nil)
                    NavDiagnostics.shared.log("mpv-cmd", "frameStep command \(name) index=\(index) rc=\(rc)")
                }
                self.logProperties(ctx, "frameStep(\(frames)) after-call")
                self.schedulePropertyShots("frameStep(\(frames))")
            case .loop(let range):
                let start = Self.timestamp(range.start)
                let end = Self.timestamp(range.end)
                let startRC = mpv_shim_set_string(ctx, "ab-loop-a", start)
                let endRC = mpv_shim_set_string(ctx, "ab-loop-b", end)
                let dirRC = mpv_shim_set_string(ctx, "play-dir", "forward")
                let speedRC = mpv_shim_set_double(ctx, "speed", 1)
                NavDiagnostics.shared.log("mpv-set", "loop ab-loop-a=\(start) rc=\(startRC)")
                NavDiagnostics.shared.log("mpv-set", "loop ab-loop-b=\(end) rc=\(endRC)")
                NavDiagnostics.shared.log("mpv-set", "loop play-dir=forward rc=\(dirRC)")
                NavDiagnostics.shared.log("mpv-set", "loop speed=1 rc=\(speedRC)")
                let seekRC = mpv_shim_command(ctx, "seek", start, "absolute+exact", nil)
                let playRC = mpv_shim_set_flag(ctx, "pause", 0)
                NavDiagnostics.shared.log("mpv-cmd", "loop seek \(start) absolute+exact rc=\(seekRC)")
                NavDiagnostics.shared.log("mpv-set", "loop pause=0 rc=\(playRC)")
            case .clearLoop:
                let startRC = mpv_shim_set_string(ctx, "ab-loop-a", "no")
                let endRC = mpv_shim_set_string(ctx, "ab-loop-b", "no")
                NavDiagnostics.shared.log("mpv-set", "clearLoop ab-loop-a=no rc=\(startRC)")
                NavDiagnostics.shared.log("mpv-set", "clearLoop ab-loop-b=no rc=\(endRC)")
            }
        }
    }

    /// Absolute exact seek used by paused forward steps.
    ///
    /// Not `frame-step`. A held key must not walk forward from mpv's previous picture.
    /// Repeats keep the latest target. The seek stays in this call's queue slot, so a later
    /// transport command cannot run and then be overwritten by a deferred seek.
    public func stepExact(to sourceTime: TimeInterval) {
        exactLock.lock()
        exactGeneration &+= 1
        let generation = exactGeneration
        exactLock.unlock()
        queue.async {
            self.exactLock.lock()
            let latest = generation == self.exactGeneration
            self.exactLock.unlock()
            guard latest else { return }
            self.seekExactLocked(sourceTime)
        }
    }

    /// Runs `body` before any command it enqueues on the engine queue.
    /// A test uses this so coalesced `stepExact` calls are queued before the first one runs.
    func enqueueTogether(_ body: () -> Void) {
        queue.sync(execute: body)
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
            let stamp = Self.timestamp(sourceTime)
            self.onCommand?("stepBack \(stamp)")
            guard let ctx = self.ctx else {
                NavDiagnostics.shared.log("mpv-cmd", "stepBack \(stamp) absolute+exact ctx=nil")
                return
            }
            NavDiagnostics.shared.markNavigation()
            self.logProperties(ctx, "stepBack \(stamp) before")
            let pauseRC = mpv_shim_set_flag(ctx, "pause", 1)
            NavDiagnostics.shared.log("mpv-set", "stepBack set_flag pause=1 rc=\(pauseRC)")
            let syncRC = mpv_shim_set_string(ctx, "video-sync", "desync")
            NavDiagnostics.shared.log("mpv-set", "stepBack set_string video-sync=desync rc=\(syncRC)")
            let dropRC = mpv_shim_set_string(ctx, "hr-seek-framedrop", "no")
            NavDiagnostics.shared.log("mpv-set", "stepBack set_string hr-seek-framedrop=no rc=\(dropRC)")
            let rc = mpv_shim_command(ctx, "seek", stamp, "absolute+exact", nil)
            NavDiagnostics.shared.log("mpv-cmd", "stepBack seek \(stamp) absolute+exact rc=\(rc)")
            self.logProperties(ctx, "stepBack \(stamp) after-call")
            self.schedulePropertyShots("stepBack \(stamp)")
        }
    }

    /// Play from a source time. Used after `stepBack`, which leaves `video-sync=desync`.
    /// The seek runs before audio sync is restored so play does not jump to the old clock.
    public func play(rate: Double, anchoredAt sourceTime: TimeInterval) {
        queue.async {
            let stamp = Self.timestamp(sourceTime)
            self.onCommand?("play \(stamp)")
            guard let ctx = self.ctx else {
                NavDiagnostics.shared.log("mpv-cmd", "play anchored rate=\(rate) seek \(stamp) ctx=nil")
                return
            }
            NavDiagnostics.shared.markNavigation()
            self.logProperties(ctx, "play anchored rate=\(rate) \(stamp) before")
            let backward = rate < 0
            let pauseRC = mpv_shim_set_flag(ctx, "pause", 1)
            NavDiagnostics.shared.log("mpv-set", "play-anchored set_flag pause=1 rc=\(pauseRC)")
            let seekRC = mpv_shim_command(ctx, "seek", stamp, "absolute+exact", nil)
            NavDiagnostics.shared.log("mpv-cmd", "play-anchored seek \(stamp) absolute+exact rc=\(seekRC)")
            let syncRC = mpv_shim_set_string(ctx, "video-sync", "audio")
            NavDiagnostics.shared.log("mpv-set", "play-anchored set_string video-sync=audio rc=\(syncRC)")
            let dir = backward ? "backward" : "forward"
            let dirRC = mpv_shim_set_string(ctx, "play-dir", dir)
            NavDiagnostics.shared.log("mpv-set", "play-anchored set_string play-dir=\(dir) rc=\(dirRC)")
            let speed = abs(rate) == 0 ? 1 : abs(rate)
            let speedRC = mpv_shim_set_double(ctx, "speed", speed)
            NavDiagnostics.shared.log("mpv-set", "play-anchored set_double speed=\(speed) rc=\(speedRC)")
            let resumeRC = mpv_shim_set_flag(ctx, "pause", 0)
            NavDiagnostics.shared.log("mpv-set", "play-anchored set_flag pause=0 rc=\(resumeRC)")
            self.logProperties(ctx, "play anchored rate=\(rate) \(stamp) after-call")
            self.schedulePropertyShots("play-anchored \(stamp)")
        }
    }

    /// Diagnostic-only. Not used by playback. Runs on the mpv queue and returns the command code.
    public func diagnosticCommand(_ args: [String]) -> Int32 {
        queue.sync {
            let joined = args.joined(separator: " ")
            guard let ctx = self.ctx else {
                NavDiagnostics.shared.log("diag", "command ctx=nil \(joined)")
                return Int32(-1)
            }
            NavDiagnostics.shared.markNavigation()
            self.logProperties(ctx, "diag before \(joined)")
            let rc: Int32
            switch args.count {
            case 1:
                rc = mpv_shim_command(ctx, args[0], nil, nil, nil)
            case 2:
                rc = mpv_shim_command(ctx, args[0], args[1], nil, nil)
            case 3:
                rc = mpv_shim_command(ctx, args[0], args[1], args[2], nil)
            case 4...:
                rc = mpv_shim_command(ctx, args[0], args[1], args[2], args[3])
            default:
                rc = -1
            }
            NavDiagnostics.shared.log("mpv-cmd", "diag command \(joined) rc=\(rc)")
            self.logProperties(ctx, "diag after-call \(joined)")
            self.schedulePropertyShots("diag \(joined)")
            return rc
        }
    }

    /// Diagnostic-only property write. Not used by playback.
    public func diagnosticSet(_ name: String, _ value: String) -> Int32 {
        queue.sync {
            guard let ctx = self.ctx else {
                NavDiagnostics.shared.log("diag", "set ctx=nil \(name)=\(value)")
                return Int32(-1)
            }
            let rc = mpv_shim_set_string(ctx, name, value)
            NavDiagnostics.shared.log("mpv-set", "diag set_string \(name)=\(value) rc=\(rc)")
            return rc
        }
    }

    /// Diagnostic-only property read. Empty when mpv has no value or no core.
    public func diagnosticProperty(_ name: String) -> String {
        queue.sync {
            guard let ctx = self.ctx else { return "" }
            let (text, rc) = self.readProperty(ctx, name)
            NavDiagnostics.shared.log("mpv-get", "\(name)=\(text) rc=\(rc)")
            return text
        }
    }

    public func setVolume(_ unit: Double) {
        let value = min(100, max(0, unit * 100))
        queue.async {
            guard let ctx = self.ctx else { return }
            _ = mpv_shim_set_double(ctx, "volume", value)
        }
    }

    /// Show or hide closed captions. `sid` stays on auto. Safe before the core exists;
    /// boot applies the same value, and a later change updates the live property.
    public func setClosedCaptionsVisible(_ visible: Bool) {
        let value = CaptionControl.subVisibility(showCaptions: visible)
        captionLock.lock()
        subtitleVisibility = value
        captionLock.unlock()
        queue.async {
            guard let ctx = self.ctx else { return }
            let rc = mpv_shim_set_string(ctx, "sub-visibility", value)
            NavDiagnostics.shared.log("mpv-set", "sub-visibility=\(value) rc=\(rc)")
        }
    }

    private func currentSubtitleVisibility() -> String {
        captionLock.lock()
        defer { captionLock.unlock() }
        return subtitleVisibility
    }

    fileprivate func requestFrame() {
        queue.async { self.drawIfNeeded() }
    }

    private func seekExactLocked(_ sourceTime: TimeInterval) {
        let stamp = Self.timestamp(sourceTime)
        onCommand?("stepExact \(stamp)")
        guard let ctx = self.ctx else {
            NavDiagnostics.shared.log("mpv-cmd", "stepExact \(stamp) absolute+exact ctx=nil")
            return
        }
        NavDiagnostics.shared.markNavigation()
        logProperties(ctx, "stepExact \(stamp) before")
        let pauseRC = mpv_shim_set_flag(ctx, "pause", 1)
        NavDiagnostics.shared.log("mpv-set", "stepExact set_flag pause=1 rc=\(pauseRC)")
        let syncRC = mpv_shim_set_string(ctx, "video-sync", "audio")
        NavDiagnostics.shared.log("mpv-set", "stepExact set_string video-sync=audio rc=\(syncRC)")
        let rc = mpv_shim_command(ctx, "seek", stamp, "absolute+exact", nil)
        NavDiagnostics.shared.log("mpv-cmd", "stepExact seek \(stamp) absolute+exact rc=\(rc)")
        logProperties(ctx, "stepExact \(stamp) after-call")
        schedulePropertyShots("stepExact \(stamp)")
    }

    private func stillRunning() -> Bool {
        flag.lock()
        defer { flag.unlock() }
        return running
    }

    private func boot() {
        guard stillRunning() else { return }
        let library = MPVLibrary.path()
        NavDiagnostics.shared.noteLibraryPath(library)
        let openRC = mpv_shim_open(library)
        NavDiagnostics.shared.log("mpv", "open path=\(library) rc=\(openRC)")
        if openRC != 0 {
            failBoot(String(cString: mpv_shim_open_error()), destroy: false)
            return
        }
        guard let ctx = mpv_shim_create() else {
            failBoot("mpv_create failed", destroy: false)
            return
        }
        self.ctx = ctx
        let visibility = currentSubtitleVisibility()
        let options = [
            "vo": "libmpv",
            "hwdec": "no",
            "hr-seek-demuxer-offset": "1.5",
            "idle": "yes",
            "keep-open": "yes",
            "pause": "yes",
            "osc": "no",
            "osd-level": "0",
            "input-default-bindings": "no",
            "input-vo-keyboard": "no",
            "terminal": "no",
            "deinterlace": "auto",
            // Saved closed-caption preference. sid stays on auto.
            "sub-visibility": visibility,
            // Precise seeks. framedrop=no is required so deinterlace does not
            // skip the target frame on a backward step (mpv manual).
            "hr-seek": "yes",
            "hr-seek-framedrop": "no",
        ]
        for (key, value) in options {
            _ = mpv_shim_set_option_string(ctx, key, value)
        }
        let initRC = mpv_shim_initialize(ctx)
        if initRC < 0 {
            NavDiagnostics.shared.log("mpv", "initialize rc=\(initRC)")
            failBoot("mpv_initialize failed", destroy: true)
            return
        }
        let logRC = mpv_shim_request_log_messages(ctx, "v")
        NavDiagnostics.shared.log("mpv", "request_log_messages level=v rc=\(logRC)")
        guard let render = mpv_shim_render_create(ctx) else {
            failBoot("Could not start the software renderer", destroy: true)
            return
        }
        self.render = render
        let user = Unmanaged.passUnretained(wakeup).toOpaque()
        mpv_shim_render_set_wakeup(render, wakeupThunk, user)
        _ = mpv_shim_set_double(ctx, "volume", 100)
        _ = mpv_shim_set_string(ctx, "deinterlace", "auto")
        _ = mpv_shim_set_string(ctx, "sub-visibility", visibility)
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
        sawFileLoadedEvent = false
        knownCaptionsPresent = nil
        guard let ctx else {
            NavDiagnostics.shared.log("mpv-cmd", "loadfile ctx=nil path=\(path)")
            return
        }
        NavDiagnostics.shared.markNavigation()
        logProperties(ctx, "load before path=\(path)")
        sawFrame = false
        fileOpen = true
        let syncRC = mpv_shim_set_string(ctx, "video-sync", "audio")
        NavDiagnostics.shared.log("mpv-set", "load set_string video-sync=audio rc=\(syncRC)")
        let visibility = currentSubtitleVisibility()
        let subRC = mpv_shim_set_string(ctx, "sub-visibility", visibility)
        NavDiagnostics.shared.log("mpv-set", "load set_string sub-visibility=\(visibility) rc=\(subRC)")
        let rc = mpv_shim_command(ctx, "loadfile", path, "replace", nil)
        NavDiagnostics.shared.log("mpv-cmd", "loadfile path=\(path) replace rc=\(rc)")
        logProperties(ctx, "load after-call path=\(path)")
        schedulePropertyShots("load")
    }

    private func pump() {
        guard stillRunning(), let ctx else { return }
        let eventPtr = UnsafeMutablePointer<mpv_shim_event>.allocate(capacity: 1)
        defer { eventPtr.deallocate() }
        var sawFileLoaded = false
        var sawEndError = false
        var timeout = 0.02
        for _ in 0..<200 {
            eventPtr.pointee = mpv_shim_event()
            let rc = mpv_shim_poll(ctx, timeout, eventPtr)
            timeout = 0
            if rc < 0 { break }
            let event = eventPtr.pointee
            if event.event_id == 0 { break }
            if event.event_id == 2 {
                let prefix = String(cString: mpv_shim_last_log_prefix())
                let level = String(cString: mpv_shim_last_log_level())
                let text = String(cString: mpv_shim_last_log_text())
                NavDiagnostics.shared.recordMPV(level: level, prefix: prefix, text: text)
            }
            if event.event_id == 8 || event.event_id == 20 || event.event_id == 21 {
                let name: String
                switch event.event_id {
                case 8: name = "FILE_LOADED"
                case 20: name = "SEEK"
                case 21: name = "PLAYBACK_RESTART"
                default: name = "event"
                }
                NavDiagnostics.shared.log("mpv-event", "\(name) id=\(event.event_id) \(propertiesLine(ctx))")
            }
            if event.event_id == 8 {
                sawFileLoaded = true
                sawFileLoadedEvent = true
            }
            if event.event_id == 7 && event.end_reason == 4 { sawEndError = true }
        }
        flushPropertyShots(ctx)
        noteCaptionTracks(ctx)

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
            if sawFileLoaded { published.fileLoaded = true }
            if sawEndError { published.endError = true }
            if snap.has_audio != 0 { published.audioPlayable = true }
            if snap.has_demuxer_start != 0 {
                published.demuxerStartTime = snap.demuxer_start_time
            }
            if let knownCaptionsPresent {
                published.closedCaptionsPresent = knownCaptionsPresent
            }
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

    /// Keeps reading `track-list` until a `sub` track appears. An early list with
    /// no subtitle is not a final absent answer. Presence stays true for this load.
    private func noteCaptionTracks(_ ctx: UnsafeMutableRawPointer) {
        if knownCaptionsPresent == true { return }
        guard sawFileLoadedEvent else { return }
        let (countText, rc) = readProperty(ctx, "track-list/count")
        let trimmed = countText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard rc == 0, let count = Int(trimmed), count >= 0 else { return }
        var types: [String] = []
        let limit = min(count, 64)
        types.reserveCapacity(limit)
        for index in 0..<limit {
            let (type, typeRC) = readProperty(ctx, "track-list/\(index)/type")
            guard typeRC == 0 else { return }
            types.append(type.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        knownCaptionsPresent = CaptionControl.presenceAfterTrackRead(
            previous: knownCaptionsPresent,
            types: types
        )
    }

    private func readProperty(_ ctx: UnsafeMutableRawPointer, _ name: String) -> (String, Int32) {
        var buffer = [CChar](repeating: 0, count: 512)
        let rc = buffer.withUnsafeMutableBufferPointer { raw -> Int32 in
            guard let base = raw.baseAddress else { return -1 }
            return mpv_shim_get_property_string(ctx, name, base, Int32(raw.count))
        }
        let text: String
        if rc == 0 {
            text = buffer.withUnsafeBufferPointer { raw in
                guard let base = raw.baseAddress else { return "" }
                return String(cString: base)
            }
        } else {
            text = ""
        }
        return (text, rc)
    }

    private func propertiesLine(_ ctx: UnsafeMutableRawPointer) -> String {
        Self.watchedProperties.map { name in
            let (text, rc) = readProperty(ctx, name)
            return "\(name)=\(text) rc=\(rc)"
        }.joined(separator: " ")
    }

    private func logProperties(_ ctx: UnsafeMutableRawPointer, _ label: String) {
        NavDiagnostics.shared.log("mpv-prop", "\(label) \(propertiesLine(ctx))")
    }

    private func schedulePropertyShots(_ label: String) {
        let now = Date()
        propertyShots.append((due: now.addingTimeInterval(0.10), label: "\(label) +100ms"))
        propertyShots.append((due: now.addingTimeInterval(0.50), label: "\(label) +500ms"))
        if propertyShots.count > 24 {
            propertyShots.removeFirst(propertyShots.count - 24)
        }
    }

    private func flushPropertyShots(_ ctx: UnsafeMutableRawPointer) {
        if propertyShots.isEmpty { return }
        let now = Date()
        var keep: [(due: Date, label: String)] = []
        for shot in propertyShots {
            if shot.due <= now {
                logProperties(ctx, shot.label)
            } else {
                keep.append(shot)
            }
        }
        propertyShots = keep
    }

    private static func describe(_ command: TransportCommand) -> String {
        switch command {
        case .pause:
            return "pause"
        case .play(let rate):
            return "play(\(rate))"
        case .seek(let time):
            return "seek(\(timestamp(time)))"
        case .reposition(let time):
            return "reposition(\(timestamp(time)))"
        case .frameStep(let frames):
            return "frameStep(\(frames))"
        case .loop(let range):
            return "loop(\(timestamp(range.start)),\(timestamp(range.end)))"
        case .clearLoop:
            return "clearLoop"
        }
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
