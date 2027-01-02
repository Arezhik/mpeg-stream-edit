#if os(macOS)
import AppKit
import MediaCore
import Observation
import ProcessRunner
import UniformTypeIdentifiers

struct EditSnapshot: Equatable {
    var timeline: ProjectTimeline
    var streams: [MediaStream]
    var preserveGOPs: Bool = false
    var trimAsset: MediaAsset?
    var fps: Double = 29.97
}

@MainActor
@Observable
public final class PlayerModel {
    public private(set) var phase: PlayerPhase = .empty
    /// Timeline time. Kept spans are concatenated, so this is not the mpv clock.
    public private(set) var time: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var fps: Double = 29.97
    public private(set) var displayAspect: Double = 0
    public private(set) var shuttleRate: Double = 0
    public private(set) var showDamageBanner = false
    public private(set) var statusDetail: String?
    public private(set) var inMark: TimeInterval?
    public private(set) var outMark: TimeInterval?
    public private(set) var markNote: String?
    public var showGoToTimeSheet = false
    public var showTimecodeSheet = false
    public private(set) var scannedBreaks: [TimecodeBreak] = []
    public private(set) var timecodeRepairNote: String?
    public private(set) var timecodeRepairBusy = false
    /// Incremented by Export…. The screen presents the sheet. This does not start ffmpeg.
    public private(set) var exportRequest = 0
    public var volume: Double = 1 {
        didSet { engine.setVolume(volume) }
    }
    /// Saved in UserDefaults across launches. Default on. The strip, View menu, and Settings share this value.
    public var showClosedCaptions = true {
        didSet {
            guard showClosedCaptions != oldValue else { return }
            CaptionControl.saveShowCaptions(showClosedCaptions, to: .standard)
            engine.setClosedCaptionsVisible(showClosedCaptions)
        }
    }
    /// Saved in UserDefaults across launches. Default off.
    public var preserveGOPs = PreserveGOPsControl.defaultPreserveGOPs {
        didSet {
            guard preserveGOPs != oldValue else { return }
            PreserveGOPsControl.savePreserveGOPs(preserveGOPs, to: .standard)
        }
    }
    /// True only when this file is known to have captions. Unknown and absent stay false.
    public private(set) var captionsPresent = false

    /// How long `.loading` may last before it becomes `.error`.
    public var loadTimeout: TimeInterval = LoadSignals.defaultTimeout
    public var frameHandler: (@MainActor (FrameBuffer) -> Void)? {
        didSet { replayRetainedFrame() }
    }

    public var keyframeTimes: [TimeInterval] {
        keyframeCache.times(sourceURL: openedURL, keyframes: asset?.keyframes ?? [], timeline: timeline)
    }

    public var timecodeBreaks: [TimecodeBreak] {
        asset?.timecodeBreaks ?? []
    }

    public var editSegmentRows: [TimelineSegmentRow] {
        timeline.segmentRows
    }

    private var clock = PlaybackClock()
    /// Cache hits still call a mutating method. Ignoring this property stops a read from invalidating SwiftUI.
    @ObservationIgnored private var keyframeCache = KeyframeTimelineCache()
    private var sawFrame = false
    /// Full edit, including footage hidden by the active trim.
    private var editTimeline = ProjectTimeline()
    /// Playback, marks, and the on-screen duration. Trims project this from `editTimeline`.
    private var timeline: ProjectTimeline { editTimeline.visibleTimeline }
    private var originalTimeline = ProjectTimeline()
    private var timelineEdited = false
    /// One slot: the edit before the last successful Mark In, Mark Out, or Cut.
    private var editHistory = EditHistory()
    private var asset: MediaAsset?
    private var openedURL: URL?
    private var openedPath: String?
    private var loadedPath: String?
    private var activeSegmentID: UUID?
    private var mpvFrameRate: Double = 0
    private var lockedProbeDuration = false
    private var awaitingFile = false
    private var pendingSourceTime: TimeInterval?
    private var pendingPause = false
    /// Last player window closed. An in-flight load must not start playback.
    /// The next play clears it so a reopened window can play.
    private var windowCloseHold = false
    private var windowLifecycle = PlayerWindowLifecycle()
    /// Last picture drawn. A new player window replays it after a close.
    private var lastPresentedFrame: FrameBuffer?
    private var jumpTarget: TimelinePoint?
    private var jumpMisses = 0
    private var playheadHold: StepHold?
    private var probeTrace: ProbeDiagnostics?
    /// First finite mpv `demuxer-start-time` for the open file. Nil until a snapshot reports one.
    private var observedDemuxerStart: TimeInterval?
    /// True after raw keyframes and `observedDemuxerStart` have been compared once.
    private var keyframesReconciled = false
    private var lastPollSource: TimeInterval?
    private var lastPollDecision = ""
    /// Timeline time of a backward frame step. Polls inside that frame must not
    /// walk the clock off the frame grid (the seek lands inside the frame).
    private var pinnedFrameTimeline: TimeInterval?
    /// `stepBack` leaves mpv on `video-sync=desync`. Play must seek here first.
    private var resumeAnchored = false
    /// Paused Left/Right frames. Playback and scrubbing stay on mpv.
    private var gopCache = GOPFrameCache()
    /// Source time of the cached frame on screen. Polls stay put until play or scrub.
    private var cachedDisplaySource: TimeInterval?
    /// Held Left/Right steps. The displayed frame, not mpv's clock, is the base.
    private var held = HeldStepState(displayedTimeline: 0, displayedSource: 0)
    private var heldSynced = false
    private var heldTimeout = 0
    private var armedHeldRequest: UInt64?
    private var heldDirection: PausedStepDirection = .forward
    private var fillGate = GOPFillGate()
    nonisolated private let gopSession = GOPFillSession()
    private var scrubbing = false
    private var repeatedSelectionActive = false
    private var navigationOnce = NavigationKeyOnce()
    private var scrubTarget: TimeInterval?
    private var scrubArmed = false
    private var scrubGeneration = 0
    private var scrubGesture = ScrubGesture()
    private var loadGeneration = 0
    private var lastScrubSent = Date.distantPast
    /// Probe hint for the open file. Nil until ffprobe returns, and cleared on the next open.
    private var captionProbeHint: Bool?
    /// True after this load has seen a subtitle track. An earlier list with no sub track stays unknown.
    private var captionTracksKnown = false
    private var captionTrackHasSubtitle = false
    /// Ignores track-list results from the previous file until this open reports FILE_LOADED.
    private var acceptCaptionTracks = false
    nonisolated private let engine: MPVEngine
    nonisolated private let probeGate = ProbeGate()
    private let box = MainBox()

    public init() {
        engine = MPVEngine()
        let showCaptions = CaptionControl.loadShowCaptions(from: .standard)
        showClosedCaptions = showCaptions
        preserveGOPs = PreserveGOPsControl.loadPreserveGOPs(from: .standard)
        box.bind(self)
        let box = self.box
        engine.onSnapshot = { box.apply($0) }
        engine.onFrame = { box.present($0) }
        engine.setClosedCaptionsVisible(showCaptions)
        engine.start()
    }

    deinit {
        gopSession.cancel()
        probeGate.cancel()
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

    public var openedFileName: String? {
        openedURL?.lastPathComponent
    }

    public var canMark: Bool {
        EditControlsState.canMark(isReady: phase == .ready, duration: duration)
    }

    public var canCut: Bool {
        let marksAllow = EditControlsState.canCut(
            isReady: phase == .ready,
            duration: duration,
            inMark: inMark,
            outMark: outMark
        )
        guard marksAllow else { return false }
        return resolvedCutRange() != nil
    }

    public var cutHelp: String {
        EditControlsState.cutHelp(
            canMark: canMark,
            canCut: canCut,
            preserveGOPsBlocksCut: preserveGOPsBlocksCut
        )
    }

    /// Preserve GOPs is on, at least one mark is set, and the inward range is empty.
    private var preserveGOPsBlocksCut: Bool {
        guard preserveGOPs, canMark else { return false }
        guard EditControlsState.canCut(
            isReady: true,
            duration: duration,
            inMark: inMark,
            outMark: outMark
        ) else { return false }
        return resolvedCutRange() == nil
    }

    private func resolvedCutRange() -> CutRange? {
        guard let asset else {
            guard let span = TimelineSelection.range(inMark: inMark, outMark: outMark, duration: duration) else {
                return nil
            }
            return CutRange(start: span.start, end: span.end)
        }
        return timeline.resolvedCutBounds(
            inMark: inMark,
            outMark: outMark,
            asset: asset,
            fps: fps,
            preserveGOPs: preserveGOPs
        )
    }

    /// False when the undo stack is empty. The Edit menu reads `undoMenuTitle`.
    public var canUndo: Bool {
        editHistory.canUndo
    }

    public var canRedo: Bool {
        editHistory.canRedo
    }

    /// Both marks on one opened file, and a snapped window that changes the visible timeline.
    public var canTrim: Bool {
        EditControlsState.canTrim(
            isReady: phase == .ready,
            singleSource: singleOpenedSource,
            inMark: inMark,
            outMark: outMark,
            hasSnappedChange: snappedTrimWindow() != nil
        )
    }

    public var canRevertTrimming: Bool {
        EditControlsState.canRevertTrimming(
            isReady: phase == .ready,
            trimActive: !editTimeline.trimStack.isEmpty
        )
    }

    public var canRevertAll: Bool {
        EditControlsState.canRevertAll(
            timelineEdited: timelineEdited,
            trimActive: !editTimeline.trimStack.isEmpty
        )
    }

    public var undoMenuTitle: String {
        editHistory.undoMenuTitle
    }

    public var redoMenuTitle: String {
        editHistory.redoMenuTitle
    }

    public var captionsToggleEnabled: Bool {
        CaptionControl.toggleEnabled(fileOpen: captionFileIsOpen, captionsPresent: captionsPresent)
    }

    public var captionsHelp: String {
        CaptionControl.help(enabled: captionsToggleEnabled)
    }

    /// Loading and ready count as open. A missing or failed file leaves the toggle off.
    private var captionFileIsOpen: Bool {
        openedURL != nil && (phase == .loading || phase == .ready)
    }

    public func open(url: URL) {
        loadGeneration += 1
        cancelGOPFill(purge: true, reason: "open")
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            phase = .missing
            statusDetail = "File not found"
            return
        }
        editHistory.clear()
        sawFrame = false
        if !PlayerFrameRestore(hasFrame: lastPresentedFrame != nil).afterOpeningFile().hasFrame {
            lastPresentedFrame = nil
        }
        showDamageBanner = false
        statusDetail = nil
        phase = .loading
        clock = PlaybackClock()
        time = 0
        duration = 0
        fps = 29.97
        shuttleRate = 0
        mpvFrameRate = 0
        lockedProbeDuration = false
        timelineEdited = false
        originalTimeline = ProjectTimeline()
        asset = nil
        resetCaptionPresence()
        inMark = nil
        outMark = nil
        markNote = nil
        scannedBreaks = []
        timecodeRepairNote = nil
        showTimecodeSheet = false
        jumpTarget = nil
        jumpMisses = 0
        playheadHold = nil
        probeTrace = nil
        observedDemuxerStart = nil
        keyframesReconciled = false
        lastPollSource = nil
        lastPollDecision = ""
        pinnedFrameTimeline = nil
        resumeAnchored = false
        scrubbing = false
        scrubGesture.end()
        scrubTarget = nil
        scrubArmed = false
        scrubGeneration += 1
        pendingSourceTime = nil
        pendingPause = false
        openedURL = url
        openedPath = url.path
        loadedPath = url.path
        editTimeline = ProjectTimeline.whole(url: url, duration: 0)
        activeSegmentID = timeline.segments.first?.id
        awaitingFile = true
        engine.load(path: url.path)
        startProbe(path: url.path)
        armLoadTimeout()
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
        if repeatedSelectionActive {
            repeatedSelectionActive = false
            engine.perform(.clearLoop)
        }
        if let name = Self.navigationKeyName(key) {
            NavDiagnostics.shared.markNavigation()
            NavDiagnostics.shared.log(
                "nav",
                "key=\(name) phase=\(phaseLabel) clock=\(fmt(clock.time)) time=\(fmt(time)) fps=\(fmt(fps)) \(holdText())"
            )
        }
        switch key {
        case .gopForward:
            stepGOP(forward: true)
            return
        case .gopBack:
            stepGOP(forward: false)
            return
        case .jumpBackMinute:
            jumpTimeline(offset: -60)
            return
        case .jumpForwardMinute:
            jumpTimeline(offset: 60)
            return
        case .pageBack:
            jumpTimeline(offset: -10)
            return
        case .pageForward:
            jumpTimeline(offset: 10)
            return
        default:
            break
        }
        scrubbing = false
        let before = clock.time
        let command = clock.handle(key)
        shuttleRate = clock.rate
        switch command {
        case .seek(let timelineTime):
            cachedDisplaySource = nil
            seek(timeline: timelineTime, pausing: true)
            if shuttleRate == 0 {
                scheduleGOPFill(reason: "seek", debounce: true)
            }
        case .play:
            scrubbing = false
            playheadHold = nil
            pinnedFrameTimeline = nil
            if windowCloseHold {
                windowCloseHold = false
                pendingPause = false
            }
            let displayed = cachedDisplaySource
            cancelGOPFill(purge: false, reason: "play")
            if resumeAnchored {
                resumeAnchored = false
                let source = displayed ?? timeline.point(at: clock.time)?.sourceTime ?? clock.time
                cachedDisplaySource = nil
                engine.play(rate: clock.rate, anchoredAt: source)
            } else {
                cachedDisplaySource = nil
                engine.perform(command)
            }
        case .pause, .reposition:
            engine.perform(command)
            if clock.rate == 0 {
                scheduleGOPFill(reason: "pause", debounce: true)
            }
        case .frameStep(let frames):
            clock.time = before
            time = before
            guard shuttleRate == 0 else { return }
            performHeldStep(frames: frames)
        case .loop, .clearLoop:
            break
        }
    }

    public func stepGOP(forward: Bool) {
        cachedDisplaySource = nil
        guard phase == .ready || phase == .loading, duration > 0 else { return }
        NavDiagnostics.shared.markNavigation()
        let name = forward ? "Down" : "Up"
        let before = clock.time
        let sourceNow = timeline.point(at: time)?.sourceTime ?? time
        let target = forward
            ? GOPStep.next(after: time, keyframes: keyframeTimes)
            : GOPStep.previous(before: time, keyframes: keyframeTimes)
        guard let target else {
            NavDiagnostics.shared.log(
                "nav",
                "key=\(name) before=\(fmt(before)) targetTimeline=nil targetSource=nil fps=\(fmt(fps)) nearby=\(nearbyText(timeline: time, source: sourceNow)) \(holdText()) engine=none"
            )
            return
        }
        let targetSource = timeline.point(at: target)?.sourceTime ?? target
        NavDiagnostics.shared.log(
            "nav",
            "key=\(name) before=\(fmt(before)) targetTimeline=\(fmt(target)) targetSource=\(fmt(targetSource)) fps=\(fmt(fps)) nearby=\(nearbyText(timeline: time, source: sourceNow)) \(holdText()) engine=seek(timeline:)"
        )
        scrubbing = false
        seek(timeline: target, pausing: true)
        NavDiagnostics.shared.log("nav", "key=\(name) after-seek \(holdText())")
    }

    public func seek(fraction: Double) {
        guard duration > 0 else { return }
        seek(to: min(max(0, fraction), 1) * duration)
        finishScrub()
    }

    /// Scrub to a timeline time. mpv seeks are coalesced so a drag cannot queue hundreds of exact seeks.
    public func seek(to timelineTime: TimeInterval) {
        guard duration > 0 else { return }
        cancelGOPFill(purge: false, reason: "scrub")
        cachedDisplaySource = nil
        scrubGesture.begin(rate: shuttleRate)
        let clamped = min(max(timelineTime, 0), duration)
        clock.duration = duration
        if scrubGesture.pauses {
            _ = clock.seek(to: clamped)
            shuttleRate = 0
        } else {
            clock.time = clamped
        }
        scrubbing = true
        holdPlayhead(source: timeline.point(at: clamped)?.sourceTime ?? clamped, behind: nil)
        jumpTarget = nil
        time = clock.time
        scrubTarget = clamped
        let generation = scrubGeneration
        let now = Date()
        if now.timeIntervalSince(lastScrubSent) >= 0.05 {
            flushScrub()
            return
        }
        guard !scrubArmed else { return }
        scrubArmed = true
        let delay = 0.05 - now.timeIntervalSince(lastScrubSent)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            guard generation == self.scrubGeneration else { return }
            self.scrubArmed = false
            self.flushScrub()
        }
    }

    public func finishScrub() {
        scrubbing = false
        scrubArmed = false
        flushScrub()
        scrubGesture.end()
        if shuttleRate == 0 {
            scheduleGOPFill(reason: "scrub-end", debounce: true)
        }
    }

    public func setInAtPlayhead() {
        place(.markIn, at: time)
    }

    public func setOutAtPlayhead() {
        place(.markOut, at: time)
    }

    public func goToMark(_ edge: MarkJumpEdge) {
        guard let target = MarkJumpTarget.time(edge: edge, inMark: inMark, outMark: outMark) else { return }
        let name = edge == .markIn ? "goToIn" : "goToOut"
        guard navigationOnce.shouldRun(name, now: ProcessInfo.processInfo.systemUptime) else { return }
        seek(timeline: target, pausing: true)
    }

    public func jumpTimeline(offset: TimeInterval) {
        guard phase == .ready || phase == .loading, duration > 0 else { return }
        guard navigationOnce.shouldRun(Self.navigationJumpName(offset), now: ProcessInfo.processInfo.systemUptime) else { return }
        let wasPlaying = shuttleRate != 0
        let raw = TimelineJump.target(current: time, offset: offset, duration: duration)
        let target = TimelineJump.landing(target: raw, keyframes: keyframeTimes, playing: wasPlaying)
        seek(timeline: target, pausing: !wasPlaying)
    }

    public func jumpToTime(_ timelineTime: TimeInterval) {
        guard phase == .ready || phase == .loading else { return }
        let target = TimelineJump.target(current: 0, offset: timelineTime, duration: duration)
        seek(timeline: target, pausing: shuttleRate == 0)
    }

    public func goToPreviousKeyframe() {
        guard phase == .ready || phase == .loading else { return }
        guard let target = GOPStep.atOrBefore(time: time, keyframes: keyframeTimes) else { return }
        if abs(target - time) <= 0.000_5 { return }
        seek(timeline: target, pausing: true)
    }

    public func selectSegment(_ row: TimelineSegmentRow) {
        let marks = SegmentSelection.marks(row: row)
        inMark = marks.inMark
        outMark = marks.outMark
        markNote = nil
    }

    public func cancelSelection() {
        let cleared = SelectionControl.cancel(inMark: inMark, outMark: outMark)
        inMark = cleared.inMark
        outMark = cleared.outMark
        markNote = nil
    }

    public func extendSelection(direction: SelectionDirection, amount: TimeInterval = 1) {
        let marks = SelectionControl.extend(
            direction: direction,
            at: time,
            inMark: inMark,
            outMark: outMark,
            amount: amount,
            duration: duration
        )
        inMark = marks.inMark
        outMark = marks.outMark
        markNote = nil
    }

    public func toggleRepeatedSelection() {
        guard phase == .ready || phase == .loading else { return }
        if repeatedSelectionActive {
            repeatedSelectionActive = false
            engine.perform(.clearLoop)
            return
        }
        guard let range = SelectionLoopRange.make(inMark: inMark, outMark: outMark),
              let start = timeline.point(at: range.start),
              let end = timeline.point(at: range.end) else { return }
        let sourceRange = SelectionLoopRange(
            start: start.sourceTime,
            end: end.sourceTime
        )
        repeatedSelectionActive = true
        clock.resume(rate: 1)
        shuttleRate = 1
        engine.perform(.loop(sourceRange))
    }

    public func previewIn(at timelineTime: TimeInterval) {
        guard duration > 0 else { return }
        dragMarks {
            store(timeline.placing(.markIn, at: timelineTime, inMark: inMark, outMark: outMark))
        }
    }

    public func previewOut(at timelineTime: TimeInterval) {
        guard duration > 0 else { return }
        dragMarks {
            store(timeline.placing(.markOut, at: timelineTime, inMark: inMark, outMark: outMark))
        }
    }

    public func commitIn() {
        dragMarks { commit(.markIn) }
    }

    public func commitOut() {
        dragMarks { commit(.markOut) }
    }

    public func deleteSelection() {
        guard let bounds = resolvedCutRange() else { return }
        let next = timeline.playhead(afterRemovingFrom: bounds.start, to: bounds.end, was: time)
        let beforeEdit = currentEditState()
        if editTimeline.trimStack.isEmpty {
            let before = editTimeline
            editTimeline.remove(from: bounds.start, to: bounds.end)
            guard editTimeline != before else { return }
        } else {
            let total = timeline.duration
            let lower = min(max(bounds.start, 0), total)
            let upper = min(max(bounds.end, 0), total)
            guard editTimeline.cutVisible(from: lower, to: upper) else { return }
        }
        timelineEdited = true
        cancelGOPFill(purge: true, reason: "cut")
        inMark = nil
        outMark = nil
        markNote = nil
        duration = timeline.duration
        clock.duration = duration
        editHistory.record(action: .cut, before: beforeEdit, after: currentEditState())
        if duration > 0 {
            seek(timeline: next, pausing: true)
        } else {
            time = 0
            clock.time = 0
            shuttleRate = 0
            _ = clock.handle(.k)
            engine.perform(.pause)
        }
    }

    /// Focuses playback and export on the snapped selection. Hidden footage stays in the edit.
    public func trimSelection() {
        guard canTrim, let range = snappedTrimWindow() else { return }
        let source = sourceTimeForPlayhead()
        let before = currentEditState()
        guard editTimeline.trim(to: range) else { return }
        timelineEdited = true
        inMark = nil
        outMark = nil
        markNote = nil
        movePlayhead(toVisibleSource: source)
        editHistory.record(action: .trim, before: before, after: currentEditState())
    }

    /// Drops every trim level. Cuts made inside or outside a trim stay.
    public func revertTrimming() {
        guard canRevertTrimming else { return }
        let source = sourceTimeForPlayhead()
        let before = currentEditState()
        guard editTimeline.revertTrimming() else { return }
        inMark = nil
        outMark = nil
        markNote = nil
        timelineEdited = editTimeline.segments != originalTimeline.segments
        movePlayhead(toVisibleSource: source)
        editHistory.record(action: .revertTrimming, before: before, after: currentEditState())
    }

    /// Restores the one saved edit. A second call does nothing. There is no redo.
    public func undo() {
        guard let restored = editHistory.undo() else { return }
        if restored.seeksPlayhead {
            restoreTimelineEdit(restored.state)
        } else {
            inMark = restored.state.marks.inMark
            outMark = restored.state.marks.outMark
            markNote = restored.state.markNote
        }
    }

    public func redo() {
        guard let restored = editHistory.redo() else { return }
        if restored.seeksPlayhead {
            editTimeline = restored.state.timeline
            timelineEdited = restored.state.timelineEdited
            inMark = restored.state.marks.inMark
            outMark = restored.state.marks.outMark
            markNote = restored.state.markNote
            duration = timeline.duration
            clock.duration = duration
            cancelGOPFill(purge: true, reason: "redo")
            if duration > 0 {
                seek(timeline: restored.state.playhead, pausing: true)
            } else {
                time = 0
                clock.time = 0
                engine.perform(.pause)
            }
        } else {
            inMark = restored.state.marks.inMark
            outMark = restored.state.marks.outMark
            markNote = restored.state.markNote
        }
    }

    public func revertAllChanges() {
        guard !originalTimeline.segments.isEmpty else { return }
        let before = currentEditState()
        let after = EditState(
            marks: MarkPair(inMark: nil, outMark: nil),
            markNote: nil,
            timeline: originalTimeline,
            timelineEdited: false,
            playhead: 0
        )
        guard editHistory.record(action: .revertAll, before: before, after: after) else { return }
        restoreTimelineEdit(after)
    }

    public func toggleFullscreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    public func requestExport() {
        guard phase == .ready, timeline.duration > 0 else { return }
        exportRequest += 1
    }

    /// A player or batch window appeared. Batch does not count as a player surface.
    func noteWindowOpened(_ kind: PlayerWindowKind) {
        windowLifecycle.opened(kind)
    }

    /// `NSWindow.willCloseNotification`. Pauses only when the last player window closes.
    func noteWindowClosed(_ kind: PlayerWindowKind) {
        guard windowLifecycle.shouldPausePlayback(afterClosing: kind, reason: .windowClosed) else { return }
        pauseForWindowClose()
    }

    /// The player view left its window without a close. Does not pause.
    func noteWindowDetached() {
        _ = windowLifecycle.shouldPausePlayback(afterClosing: .player, reason: .viewDetached)
    }

    /// Idempotent. Zeroes the shuttle, cancels a pending scrub or decode, and pauses mpv.
    /// Keeps the file, marks, cuts, engine, and timeline position. `deinit` still shuts mpv down.
    func pauseForWindowClose() {
        let incoming = PlayerWindowCloseEffect(
            rate: shuttleRate,
            time: time,
            scrubbing: scrubbing || scrubArmed || scrubTarget != nil,
            resumesLoad: pendingSourceTime != nil && !pendingPause
        )
        let effect = incoming.paused()
        scrubGeneration += 1
        scrubbing = effect.scrubbing
        scrubArmed = false
        scrubTarget = nil
        scrubGesture.end()
        jumpTarget = nil
        jumpMisses = 0
        if effect.cancelsHeldWork {
            cancelGOPFill(purge: false, reason: "window-close")
        }
        windowCloseHold = true
        pendingPause = incoming.pausesPendingLoad
        _ = clock.handle(.k)
        shuttleRate = effect.rate
        if time != effect.time {
            time = effect.time
        }
        engine.perform(.pause)
    }

    /// Test seam. Opens no file and does not touch mpv. Window-close tests need a known position.
    func testingSetPlayback(time: TimeInterval, rate: Double) {
        self.time = time
        clock.time = time
        clock.resume(rate: rate)
        shuttleRate = rate
    }

    /// Test seam. Arms a load that would reposition into playback.
    func testingArmResumingLoad(at sourceTime: TimeInterval) {
        pendingSourceTime = sourceTime
        pendingPause = false
    }

    /// Test seam. True when the next file-loaded snapshot seeks paused.
    var testingPendingLoadPauses: Bool {
        pendingPause
    }

    /// Test seam. Remembers a picture so a later player view can replay it. Does not call mpv.
    func testingRetainDisplayedFrame() {
        lastPresentedFrame = FrameBuffer(pixels: Data([1, 2, 3, 4]), width: 1, height: 1, stride: 4)
    }

    /// Test seam. Installs keyframes and a timeline. Does not open a file or touch mpv.
    func testingInstallKeyframeSource(url: URL, keyframes: [TimeInterval], duration: TimeInterval) {
        openedURL = url
        editTimeline = ProjectTimeline.whole(url: url, duration: duration)
        asset = MediaAsset(
            url: url,
            formatName: nil,
            duration: duration,
            bitrate: nil,
            streams: [],
            keyframes: keyframes
        )
    }

    /// Test seam. Replaces the installed keyframe index.
    func testingReplaceKeyframes(_ keyframes: [TimeInterval]) {
        guard let current = asset else { return }
        asset = current.replacingKeyframes(keyframes)
    }

    /// Test seam. Removes a timeline span so mapped keyframe ticks change.
    func testingRemoveTimeline(from start: TimeInterval, to end: TimeInterval) {
        editTimeline.remove(from: start, to: end)
    }

    /// Test seam. Ready file, whole timeline, keyframes, marks, and playhead. Does not touch mpv.
    func testingInstallReadyEdit(
        url: URL,
        duration: TimeInterval,
        keyframes: [TimeInterval],
        inMark: TimeInterval?,
        outMark: TimeInterval?,
        playhead: TimeInterval = 0
    ) {
        phase = .ready
        openedURL = url
        openedPath = url.path
        loadedPath = url.path
        asset = MediaAsset(
            url: url,
            formatName: nil,
            duration: duration,
            bitrate: nil,
            streams: [],
            keyframes: keyframes
        )
        editTimeline = ProjectTimeline.whole(url: url, duration: duration)
        originalTimeline = editTimeline
        timelineEdited = false
        editHistory.clear()
        self.inMark = inMark
        self.outMark = outMark
        markNote = nil
        self.duration = timeline.duration
        clock.duration = self.duration
        time = playhead
        clock.time = playhead
        shuttleRate = 0
        activeSegmentID = timeline.segments.first?.id
    }

    var testingEditTimeline: ProjectTimeline {
        editTimeline
    }

    /// Test seam. Replaces the stored edit, including any trim stack.
    func testingReplaceEditTimeline(_ replacement: ProjectTimeline) {
        editTimeline = replacement
        duration = timeline.duration
        clock.duration = duration
    }

    func replayRetainedFrame() {
        let restore = PlayerFrameRestore(hasFrame: lastPresentedFrame != nil && frameHandler != nil)
        guard restore.shouldReplay(onAttach: .player), let frame = lastPresentedFrame else { return }
        frameHandler?(frame)
    }

    func editSnapshot() -> EditSnapshot? {
        guard phase == .ready, timeline.duration > 0 else { return nil }
        return EditSnapshot(
            timeline: editTimeline,
            streams: asset?.streams ?? [],
            preserveGOPs: preserveGOPs,
            trimAsset: asset,
            fps: fps
        )
    }

    /// Timeline time for a break. `previousPTS` is an absolute source PTS.
    public func timelineTime(for breakItem: TimecodeBreak) -> TimeInterval {
        let offset = probeTrace?.rebaseOffset ?? 0
        let source = TimecodeBreakClock.rebasedSourceTime(
            absolutePTS: breakItem.previousPTS,
            rebaseOffset: offset
        )
        let url = openedURL ?? asset?.url ?? URL(fileURLWithPath: "/")
        return timeline.timelineTimeForBreak(sourceURL: url, rebasedSourceTime: source)
    }

    public func seekToBreak(_ breakItem: TimecodeBreak) {
        seek(to: timelineTime(for: breakItem))
    }

    public var canFixTimecodeBreaks: Bool {
        (phase == .ready || phase == .loading) && openedURL != nil
    }

    public func beginTimecodeRepair() {
        guard openedURL != nil else { return }
        timecodeRepairNote = timelineEdited
            ? "Cuts are not copied. Fix writes a new file and opens that copy. The original file stays as it is."
            : nil
        showTimecodeSheet = true
        Task { await refreshTimecodeScan() }
    }

    public func refreshTimecodeScan() async {
        guard let path = openedPath else {
            scannedBreaks = []
            return
        }
        guard let tools = ToolLocator.locate() else {
            scannedBreaks = asset?.timecodeBreaks ?? []
            return
        }
        do {
            scannedBreaks = try await FFprobeService(executable: tools.ffprobe).scanTimecodeBreaks(path: path)
        } catch {
            scannedBreaks = asset?.timecodeBreaks ?? []
        }
    }

    /// Lossless remux into a new file under Caches, then open that copy.
    public func repairTimecode(preserveFrames: Bool) async {
        guard let source = openedURL, !timecodeRepairBusy else { return }
        timecodeRepairBusy = true
        defer { timecodeRepairBusy = false }
        guard let tools = ToolLocator.locate() else {
            timecodeRepairNote = "ffmpeg was not found."
            return
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let hasAudio = asset?.streams.contains { $0.codecType == "audio" } ?? false
        let codec = asset?.streams.first { $0.codecType == "audio" }?.codecName
        let repairer = TimecodeRepairer(ffmpeg: tools.ffmpeg, ffprobe: tools.ffprobe)
        do {
            let output = try await repairer.repair(
                source: source,
                mode: preserveFrames ? .preserveFrames : .drop,
                frameRate: TimecodeRepair.frameRateArgument(fps: fps),
                hasAudio: hasAudio,
                audioCodec: codec,
                cachesDirectory: caches
            )
            showTimecodeSheet = false
            open(url: output)
        } catch {
            timecodeRepairNote = "Repair failed."
        }
    }

    /// Drops the previous file's caption answer so its toggle cannot stay enabled.
    private func resetCaptionPresence() {
        captionProbeHint = nil
        captionTracksKnown = false
        captionTrackHasSubtitle = false
        acceptCaptionTracks = false
        if captionsPresent {
            captionsPresent = false
        }
    }

    private func refreshCaptionPresence() {
        let present = CaptionControl.captionsArePresent(
            fileOpen: captionFileIsOpen,
            probeHint: captionProbeHint,
            trackListKnown: captionTracksKnown,
            trackHasSubtitle: captionTrackHasSubtitle
        )
        if present != captionsPresent {
            captionsPresent = present
        }
    }

    private func noteCaptionTracks(_ present: Bool?) {
        // Only a seen subtitle settles presence. Nil or false stays unknown so an
        // early track-list cannot lock the toggle off for this load.
        guard acceptCaptionTracks, present == true else { return }
        if captionTracksKnown && captionTrackHasSubtitle { return }
        captionTracksKnown = true
        captionTrackHasSubtitle = true
        refreshCaptionPresence()
    }

    fileprivate func apply(_ snapshot: EngineSnapshot) {
        if let start = snapshot.demuxerStartTime {
            noteDemuxerClock(start)
        }
        if let message = snapshot.failedMessage {
            awaitingFile = false
            applyLoad(.libraryFailure(message))
            return
        }
        if snapshot.fileLoaded && awaitingFile {
            acceptCaptionTracks = true
        }
        noteCaptionTracks(snapshot.closedCaptionsPresent)
        if snapshot.fps > 0, snapshot.fps != mpvFrameRate {
            mpvFrameRate = snapshot.fps
        }
        noteFrameRate()
        if snapshot.displayWidth > 0 && snapshot.displayHeight > 0 {
            let aspect = Double(snapshot.displayWidth) / Double(snapshot.displayHeight)
            if aspect != displayAspect {
                displayAspect = aspect
            }
        }
        if snapshot.endError {
            if sawFrame {
                showDamageBanner = true
            } else if phase == .loading || phase == .ready {
                phase = .unsupported
                statusDetail = "This file can't be played"
            }
        }
        if phase == .missingLibrary || phase == .unsupported || phase == .error { return }

        if snapshot.fileLoaded {
            awaitingFile = false
            applyLoad(.fileLoaded)
            if let pending = pendingSourceTime {
                pendingSourceTime = nil
                noteDuration(snapshot.duration)
                if pendingPause {
                    if resumeAnchored {
                        engine.stepBack(to: pending)
                    } else {
                        engine.perform(.seek(pending))
                    }
                } else {
                    engine.perform(.reposition(pending))
                }
                return
            }
        } else if snapshot.audioPlayable {
            applyLoad(.audioPlayable)
        }
        let stillWaiting = awaitingFile && !snapshot.fileLoaded
        if stillWaiting && pendingSourceTime != nil { return }
        if stillWaiting && !snapshot.audioPlayable { return }
        noteDuration(snapshot.duration)
        if snapshot.duration > 0 && snapshot.time >= 0 {
            ingest(sourceTime: snapshot.time)
        }
    }

    fileprivate func present(_ frame: FrameBuffer) {
        sawFrame = true
        applyLoad(.framePresented)
        if shuttleRate == 0, cachedDisplaySource != nil { return }
        publishFrame(frame)
    }

    private func publishFrame(_ frame: FrameBuffer) {
        lastPresentedFrame = frame
        frameHandler?(frame)
    }

    private func applyLoad(_ signal: LoadSignal) {
        let beforePhase = phase
        switch LoadSignals.effect(phase: phase, signal: signal, timeout: loadTimeout) {
        case .none:
            break
        case .ready:
            phase = .ready
        case .libraryFailure(let message):
            phase = .missingLibrary
            statusDetail = message
        case .timedOut(let message):
            phase = .error
            statusDetail = message
        }
        if phase != beforePhase {
            refreshCaptionPresence()
        }
    }

    private func armLoadTimeout() {
        let generation = loadGeneration
        let timeout = loadTimeout
        Task { @MainActor in
            let nanos = UInt64((max(0.0, timeout) * 1_000_000_000).rounded())
            try? await Task.sleep(nanoseconds: nanos)
            guard generation == self.loadGeneration else { return }
            self.applyLoad(.timedOut)
        }
    }

    fileprivate func adoptProbe(_ asset: MediaAsset, trace: ProbeDiagnostics?) {
        guard asset.url.path == openedPath else { return }
        self.asset = asset
        captionProbeHint = CaptionControl.probeHintsCaptions(asset.streams.map {
            (codecType: $0.codecType, codecName: $0.codecName)
        })
        refreshCaptionPresence()
        if let trace {
            probeTrace = trace
            NavDiagnostics.shared.log("probe", trace.summary)
        }
        if let seconds = asset.duration, seconds > 0 {
            lockedProbeDuration = true
            installUnedited(seconds)
        }
        noteFrameRate()
        keyframesReconciled = false
        reconcileKeyframesIfNeeded()
        if shuttleRate == 0, !scrubbing {
            scheduleGOPFill(reason: "probe", debounce: true)
        }
    }

    private func startProbe(path: String) {
        let resources = Bundle.main.resourceURL
        let box = box
        probeGate.replace(Task.detached {
            guard let found = await FileProbe.asset(path: path, resources: resources) else { return }
            box.deliverProbe(found.asset, trace: found.diagnostics)
        })
    }

    /// Stores the first finite demuxer start and aligns keyframes when the probe is already in.
    private func noteDemuxerClock(_ start: TimeInterval) {
        guard start.isFinite else { return }
        guard observedDemuxerStart == nil else { return }
        observedDemuxerStart = start
        reconcileKeyframesIfNeeded()
    }

    /// Rebases absolute probe keyframes onto mpv's clock when the two start times disagree.
    /// `pinnedFrameTimeline` is unchanged: `show` still keeps the clock on that frame grid.
    private func reconcileKeyframesIfNeeded() {
        guard !keyframesReconciled else { return }
        guard let demuxer = observedDemuxerStart, demuxer.isFinite else { return }
        guard let trace = probeTrace, let current = asset else { return }
        keyframesReconciled = true
        let before = current.keyframes
        let aligned = KeyframeClock.reconcile(
            raw: trace.rawKeyframes,
            probeOffset: trace.rebaseOffset,
            probeStart: trace.formatStartTime,
            demuxerStart: demuxer
        )
        let after = aligned.applied ? aligned.times : before
        NavDiagnostics.shared.log(
            "probe",
            "reconcile probeStart=\(fmt(trace.formatStartTime)) rebaseOffset=\(fmt(trace.rebaseOffset)) demuxer-start-time=\(fmt(demuxer)) applied=\(aligned.applied) before=[\(Self.head(before))] after=[\(Self.head(after))]"
        )
        guard aligned.applied else { return }
        asset = current.replacingKeyframes(aligned.times)
        probeTrace?.rebasedKeyframes = aligned.times
        keyframeCache = KeyframeTimelineCache()
    }

    private func noteFrameRate() {
        let next: Double
        if mpvFrameRate >= 1 && mpvFrameRate <= 120 {
            next = mpvFrameRate
        } else if let probed = probedFrameRate {
            next = probed
        } else {
            return
        }
        guard next != fps else { return }
        fps = next
        clock.fps = fps
    }

    private var probedFrameRate: Double? {
        guard let streams = asset?.streams else { return nil }
        for stream in streams where stream.codecType == "video" {
            if let rate = stream.frameRate, rate >= 1, rate <= 120 {
                return rate
            }
        }
        return nil
    }

    private func noteDuration(_ reported: TimeInterval) {
        guard reported > 0 else { return }
        if lockedProbeDuration {
            let span = timeline.duration
            clock.duration = span
            if duration != span {
                duration = span
            }
            return
        }
        installUnedited(reported)
    }

    private func installUnedited(_ seconds: TimeInterval) {
        guard !timelineEdited, seconds > 0, let openedURL else { return }
        if timeline.duration > 0, abs(timeline.duration - seconds) < 0.05 {
            clock.duration = timeline.duration
            if duration != timeline.duration {
                duration = timeline.duration
            }
            return
        }
        editTimeline = ProjectTimeline.whole(url: openedURL, duration: seconds)
        originalTimeline = editTimeline
        activeSegmentID = timeline.segments.first?.id
        duration = timeline.duration
        clock.duration = duration
        if let inMark, inMark > duration { self.inMark = duration }
        if let outMark, outMark > duration { self.outMark = duration }
    }

    private func ingest(sourceTime: TimeInterval) {
        let clockBefore = clock.time
        let timeBefore = time
        var decision = "none"
        var branch = "enter"
        defer {
            logPoll(
                sourceTime: sourceTime,
                decision: decision,
                branch: branch,
                clockBefore: clockBefore,
                timeBefore: timeBefore
            )
        }
        guard timeline.duration > 0, let loadedPath, !scrubbing else {
            branch = scrubbing ? "scrubbing" : "not-ready"
            return
        }
        if shuttleRate == 0, cachedDisplaySource != nil {
            branch = "gop-cache"
            return
        }
        if shuttleRate == 0, held.inFlightRequest != nil {
            branch = "held-step"
            return
        }
        let sourceURL = URL(fileURLWithPath: loadedPath)
        guard let result = timeline.follow(
            sourceURL: sourceURL,
            sourceTime: sourceTime,
            segmentID: activeSegmentID,
            forward: shuttleRate >= 0
        ) else {
            branch = "no-follow"
            return
        }

        if let target = jumpTarget {
            branch = "jump-target"
            if case .inside(let point) = result, point.segmentID == target.segmentID {
                jumpTarget = nil
                jumpMisses = 0
                show(point)
            } else {
                jumpMisses += 1
                if jumpMisses > 40 {
                    jumpTarget = nil
                    jumpMisses = 0
                }
            }
            return
        }

        if shuttleRate == 0, let hold = playheadHold {
            switch hold.decision(sourceTime: sourceTime, now: Date()) {
            case .ignore:
                decision = "ignored"
                branch = "hold-ignore"
                return
            case .landed:
                decision = "landed"
                branch = pinnedFrameTimeline != nil ? "hold-landed-pinned" : "hold-landed"
                playheadHold = nil
                if case .inside(let point) = result {
                    show(point)
                }
                return
            case .giveUp:
                decision = "gave-up"
                branch = "hold-give-up"
                playheadHold = nil
            }
        }

        switch result {
        case .inside(let point):
            branch = decision == "none" ? "inside" : branch
            show(point, paced: true)
        case .jump(let point):
            branch = "jump"
            beginJump(point, pausing: false)
        case .ended(let point):
            branch = "ended"
            _ = clock.handle(.k)
            shuttleRate = clock.rate
            beginJump(point, pausing: true)
        }
    }

    private func beginJump(_ point: TimelinePoint, pausing: Bool) {
        jumpTarget = point
        jumpMisses = 0
        activeSegmentID = point.segmentID
        show(point)
        performSourceSeek(point, pausing: pausing)
    }

    private func show(_ point: TimelinePoint, paced: Bool = false) {
        activeSegmentID = point.segmentID
        let span = timeline.duration
        clock.duration = span
        if duration != span {
            duration = span
        }
        clock.time = point.timelineTime
        if shuttleRate == 0, let pinned = pinnedFrameTimeline {
            let frame = 1.0 / max(fps, 1)
            if abs(point.timelineTime - pinned) < frame * 0.85 {
                clock.time = pinned
                activeSegmentID = point.segmentID
                if time != pinned { time = pinned }
                return
            }
            pinnedFrameTimeline = nil
            clock.time = point.timelineTime
        }
        if !paced || PlayheadCadence.shouldPublish(from: time, to: point.timelineTime, fps: fps) {
            if time != point.timelineTime {
                time = point.timelineTime
            }
        }
    }

    private func seek(timeline timelineTime: TimeInterval, pausing: Bool) {
        heldTimeout &+= 1
        _ = held.clear(.seek)
        heldSynced = false
        armedHeldRequest = nil
        _ = fillGate.cancelActive()
        gopSession.cancel()
        let total = timeline.duration
        guard total > 0 else { return }
        var target = timelineTime
        if target < 0 { target = 0 }
        if target > total { target = total }
        guard let point = timeline.point(at: target) else { return }
        duration = total
        clock.duration = total
        pinnedFrameTimeline = nil
        if pausing {
            shuttleRate = 0
            let leftSource = timeline.point(at: time)?.sourceTime
            _ = clock.seek(to: point.timelineTime)
            let ceiling = leftSource.flatMap { old in
                point.sourceTime + 0.05 < old ? old - 0.04 : nil
            }
            holdPlayhead(source: point.sourceTime, behind: ceiling)
            resumeAnchored = ceiling != nil
        } else {
            clock.time = point.timelineTime
        }
        time = point.timelineTime
        jumpTarget = nil
        jumpMisses = 0
        activeSegmentID = point.segmentID
        performSourceSeek(point, pausing: pausing)
    }

    private func performSourceSeek(_ point: TimelinePoint, pausing: Bool) {
        let path = point.sourceURL.path
        if loadedPath != path {
            loadedPath = path
            awaitingFile = true
            pendingSourceTime = point.sourceTime
            pendingPause = pausing
            NavDiagnostics.shared.log(
                "nav-engine",
                "call=load(\(path)) pendingSource=\(fmt(point.sourceTime)) pausing=\(pausing)"
            )
            engine.load(path: path)
            return
        }
        if pausing {
            if resumeAnchored {
                NavDiagnostics.shared.log("nav-engine", "call=stepBack(\(fmt(point.sourceTime))) path=\(path)")
                engine.stepBack(to: point.sourceTime)
            } else {
                NavDiagnostics.shared.log("nav-engine", "call=perform(seek \(fmt(point.sourceTime))) path=\(path)")
                engine.perform(.seek(point.sourceTime))
            }
        } else {
            NavDiagnostics.shared.log("nav-engine", "call=perform(reposition \(fmt(point.sourceTime))) path=\(path)")
            engine.perform(.reposition(point.sourceTime))
        }
    }

    private var phaseLabel: String {
        switch phase {
        case .empty: return "empty"
        case .loading: return "loading"
        case .ready: return "ready"
        case .missing: return "missing"
        case .missingLibrary: return "missingLibrary"
        case .unsupported: return "unsupported"
        case .error: return "error"
        }
    }

    private func fmt(_ value: TimeInterval?) -> String {
        guard let value else { return "nil" }
        return String(format: "%.6f", value)
    }

    private func holdText() -> String {
        let pin = fmt(pinnedFrameTimeline)
        guard let hold = playheadHold else {
            return "hold=nil pin=\(pin) resumeAnchored=\(resumeAnchored)"
        }
        let until = String(format: "%.3f", hold.until.timeIntervalSince1970)
        return "hold expected=\(fmt(hold.expected)) tol=\(fmt(hold.tolerance)) reject=\(fmt(hold.rejectAtOrAfter)) until=\(until) pin=\(pin) resumeAnchored=\(resumeAnchored)"
    }

    private func nearbyText(timeline timelineTime: TimeInterval, source: TimeInterval) -> String {
        let timelineKeys = keyframeTimes
        let rebased = probeTrace?.rebasedKeyframes ?? asset?.keyframes ?? []
        let raw = probeTrace?.rawKeyframes ?? []
        return "timeline=\(Self.keyWindow(timelineKeys, around: timelineTime)) rebased=\(Self.keyWindow(rebased, around: source)) raw=\(Self.keyWindow(raw, around: source))"
    }

    private static func head(_ times: [TimeInterval]) -> String {
        times.prefix(8).map { String(format: "%.6f", $0) }.joined(separator: ",")
    }

    private static func keyWindow(_ times: [TimeInterval], around: TimeInterval) -> String {
        let before = times.filter { $0 < around - 0.000_5 }.suffix(3)
        let on = times.filter { abs($0 - around) <= 0.000_5 }
        let after = times.filter { $0 > around + 0.000_5 }.prefix(3)
        let slice = (Array(before) + on + Array(after)).map { String(format: "%.6f", $0) }
        return "[\(slice.joined(separator: ","))]"
    }

    private static func navigationJumpName(_ offset: TimeInterval) -> String {
        if offset <= -60 { return "home" }
        if offset >= 60 { return "end" }
        if offset < 0 { return "pageUp" }
        return "pageDown"
    }

    private static func navigationKeyName(_ key: TransportKey) -> String? {
        switch key {
        case .stepBack: return "Left"
        case .stepForward: return "Right"
        case .gopBack: return "Up"
        case .gopForward: return "Down"
        default: return nil
        }
    }

    private func logPoll(
        sourceTime: TimeInterval,
        decision: String,
        branch: String,
        clockBefore: TimeInterval,
        timeBefore: TimeInterval
    ) {
        let sourceChanged = lastPollSource != sourceTime
        let decisionChanged = lastPollDecision != decision
        let clockChanged = clock.time != clockBefore || time != timeBefore
        let holdHit = decision != "none"
        if shuttleRate == 0 && !sourceChanged && !decisionChanged && !clockChanged && !holdHit {
            return
        }
        if shuttleRate != 0 && !sourceChanged && !decisionChanged && !clockChanged {
            return
        }
        lastPollSource = sourceTime
        lastPollDecision = decision
        NavDiagnostics.shared.log(
            "poll",
            "sourceTime=\(fmt(sourceTime)) decision=\(decision) branch=\(branch) clock \(fmt(clockBefore))->\(fmt(clock.time)) time \(fmt(timeBefore))->\(fmt(time)) \(holdText())"
        )
    }

    private func holdPlayhead(source: TimeInterval, behind: TimeInterval?) {
        let tolerance = behind.map { max(0.2, $0 - source) } ?? 0.2
        playheadHold = StepHold(
            expected: source,
            tolerance: tolerance,
            rejectAtOrAfter: behind,
            until: Date().addingTimeInterval(2)
        )
    }

    private func flushScrub() {
        guard let target = scrubTarget else { return }
        scrubTarget = nil
        lastScrubSent = Date()
        let pauses = scrubGesture.pauses
        let rate = scrubGesture.resumeRate
        seek(timeline: target, pausing: pauses)
        if !pauses {
            cancelGOPFill(purge: false, reason: "scrub-play")
            shuttleRate = rate
            clock.resume(rate: rate)
            engine.perform(.play(rate: rate))
        }
    }

    private func place(_ edge: MarkEdge, at timelineTime: TimeInterval) {
        guard duration > 0 else { return }
        let before = currentEditState()
        store(timeline.placing(edge, at: timelineTime, inMark: inMark, outMark: outMark))
        let action: EditAction = edge == .markIn ? .markIn : .markOut
        editHistory.record(action: action, before: before, after: currentEditState())
    }

    private func commit(_ edge: MarkEdge) {
        let current: TimeInterval?
        switch edge {
        case .markIn:
            current = inMark
        case .markOut:
            current = outMark
        }
        guard let current else { return }
        store(timeline.placing(edge, at: current, inMark: inMark, outMark: outMark))
    }

    /// Writes the chosen frames. Does not move the playhead and does not snap.
    private func store(_ placed: MarkPair) {
        inMark = placed.inMark
        outMark = placed.outMark
        markNote = nil
    }

    /// Marker drags are not undo steps. A drag that moves a mark drops the slot.
    private func dragMarks(_ update: () -> Void) {
        let before = MarkPair(inMark: inMark, outMark: outMark)
        update()
        editHistory.invalidateMarksIfChanged(from: before, to: MarkPair(inMark: inMark, outMark: outMark))
    }

    /// One opened file. A second source, or no segments, cannot be trimmed.
    private var singleOpenedSource: Bool {
        guard let opened = openedURL else { return false }
        var matched = false
        for segment in editTimeline.segments {
            if segment.sourceURL.path != opened.path { return false }
            matched = true
        }
        return matched
    }

    /// Source keyframes. `snappedTrimRange` maps the ones that still lie on the visible timeline.
    private func snappedTrimWindow() -> TimeRange? {
        guard let inMark, let outMark else { return nil }
        return editTimeline.snappedTrimRange(
            inMark: inMark,
            outMark: outMark,
            keyframes: asset?.keyframes ?? [],
            preserveGOPs: preserveGOPs
        )
    }

    private func sourceTimeForPlayhead() -> TimeInterval {
        editTimeline.visibleTimeToSourceTime(time) ?? time
    }

    /// Pauses on the source frame when it remains visible, otherwise the nearer boundary.
    private func movePlayhead(toVisibleSource source: TimeInterval) {
        let next = EditControlsState.visiblePlayhead(sourceTime: source, timeline: editTimeline)
        duration = timeline.duration
        clock.duration = duration
        if duration > 0 {
            seek(timeline: next, pausing: true)
        } else {
            time = 0
            clock.time = 0
            shuttleRate = 0
            _ = clock.handle(.k)
            engine.perform(.pause)
        }
    }

    private func currentEditState() -> EditState {
        EditState(
            marks: MarkPair(inMark: inMark, outMark: outMark),
            markNote: markNote,
            timeline: editTimeline,
            timelineEdited: timelineEdited,
            playhead: time
        )
    }

    /// Assigns the saved timeline before the pausing seek so the playhead maps through the restored spans.
    private func restoreTimelineEdit(_ saved: EditState) {
        editTimeline = saved.timeline
        timelineEdited = saved.timelineEdited
        inMark = saved.marks.inMark
        outMark = saved.marks.outMark
        markNote = saved.markNote
        duration = timeline.duration
        clock.duration = duration
        cancelGOPFill(purge: true, reason: "undo")
        if duration > 0 {
            seek(timeline: saved.playhead, pausing: true)
        } else {
            time = 0
            clock.time = 0
            shuttleRate = 0
            _ = clock.handle(.k)
            engine.perform(.pause)
        }
    }

    func releaseHeldKey() {
        held.releaseKey()
    }

    /// Drops a held step when the video view goes away. Does not pause playback.
    func endHeldStepping() {
        heldTimeout &+= 1
        _ = held.clear(.windowClosed)
        heldSynced = false
        armedHeldRequest = nil
        if let requestID = fillGate.requestID {
            fillGate.finish(requestID)
        }
        gopSession.cancel()
    }

    /// Cached hits draw immediately. Misses share one decode and coalesce repeats.
    private func performHeldStep(frames: Int) {
        let direction: PausedStepDirection = frames < 0 ? .backward : .forward
        heldDirection = direction
        if !heldSynced || (held.inFlightRequest == nil && held.pendingSource == nil && cachedDisplaySource == nil && abs(held.displayedTimeline - time) > 0.000_5) {
            let source = cachedDisplaySource ?? timeline.point(at: time)?.sourceTime ?? time
            let issued = max(held.issuedThrough, fillGate.issuedThrough)
            held = HeldStepState(displayedTimeline: time, displayedSource: source, issuedThrough: issued)
            heldSynced = true
        }
        var cache = gopCache
        let prefetchInFlight: (requestID: UInt64, window: ClosedRange<TimeInterval>)?
        if let requestID = fillGate.requestID, let window = fillGate.window {
            prefetchInFlight = (requestID: requestID, window: window)
        } else {
            prefetchInFlight = nil
        }
        let effect = held.press(
            direction: direction,
            timeline: timeline,
            fps: fps,
            cache: &cache,
            keyframes: asset?.keyframes ?? [],
            sourceDuration: asset?.duration ?? duration,
            knownFrames: cache.sourceTimes(),
            decoderFailed: false,
            prefetchInFlight: prefetchInFlight
        )
        gopCache = cache
        guard let effect else { return }
        if let cancel = held.cancelledFill {
            fillGate.finish(cancel)
            armedHeldRequest = nil
            gopSession.cancel()
        }
        switch effect {
        case .show(let frame, let timelineTime, let prefetch):
            presentHeld(frame, timelineTime: timelineTime, prefetch: prefetch, direction: direction)
        case .startDecode(let requestID, let window, let target, let timelineTime):
            NavDiagnostics.shared.log(
                "gop-cache",
                "miss source=\(fmt(target)) timeline=\(fmt(timelineTime)) request=\(requestID) fallback=pending"
            )
            scheduleGOPFill(around: target, reason: "miss", debounce: false, requestID: requestID, fixedWindow: window)
            armHeldTimeout(requestID)
        case .reuseDecode(let requestID, let target, let timelineTime):
            NavDiagnostics.shared.log(
                "gop-cache",
                "coalesce source=\(fmt(target)) timeline=\(fmt(timelineTime)) request=\(requestID)"
            )
            armHeldTimeout(requestID)
        case .fallback(let target, let seek, let timelineTime):
            NavDiagnostics.shared.log(
                "gop-cache",
                "fallback source=\(fmt(target)) seek=\(fmt(seek)) timeline=\(fmt(timelineTime)) engine=absolute"
            )
            commitAbsoluteSeek(targetSource: target, seek: seek, timelineTime: timelineTime)
        }
    }

    private func presentHeld(
        _ frame: CachedVideoFrame,
        timelineTime: TimeInterval,
        prefetch: Bool,
        direction: PausedStepDirection
    ) {
        clock.time = timelineTime
        time = timelineTime
        clock.duration = timeline.duration
        if let point = timeline.point(at: timelineTime) {
            activeSegmentID = point.segmentID
        }
        shuttleRate = 0
        resumeAnchored = true
        cachedDisplaySource = frame.sourceTime
        pinnedFrameTimeline = timelineTime
        playheadHold = nil
        jumpTarget = nil
        publishFrame(frame.buffer)
        NavDiagnostics.shared.log(
            "gop-cache",
            "hit source=\(fmt(frame.sourceTime)) timeline=\(fmt(timelineTime)) prefetch=\(prefetch)"
        )
        guard prefetch else { return }
        let span = GOPFrameCache.windowBounds(
            around: frame.sourceTime,
            keyframes: asset?.keyframes ?? [],
            fps: fps,
            duration: asset?.duration ?? duration
        )
        let frameSpan = 1 / (fps > 1 ? fps : 30)
        let neighbor = direction == .forward ? span.upperBound + frameSpan : max(0, span.lowerBound - frameSpan)
        scheduleGOPFill(around: neighbor, reason: "prefetch", debounce: false)
    }

    private func commitAbsoluteSeek(targetSource: TimeInterval, seek: TimeInterval, timelineTime: TimeInterval) {
        let issued = max(held.issuedThrough, fillGate.issuedThrough)
        armedHeldRequest = nil
        if fillGate.cancelActive() != nil {
            gopSession.cancel()
        }
        held = HeldStepState(displayedTimeline: timelineTime, displayedSource: targetSource, issuedThrough: issued)
        heldSynced = true
        cachedDisplaySource = nil
        clock.time = timelineTime
        time = timelineTime
        clock.duration = timeline.duration
        if let point = timeline.point(at: timelineTime) {
            activeSegmentID = point.segmentID
        }
        shuttleRate = 0
        jumpTarget = nil
        jumpMisses = 0
        let frame = 1 / max(fps, 1)
        let intoPrevious = seek > targetSource + 0.000_001
        pinnedFrameTimeline = timelineTime
        if intoPrevious {
            resumeAnchored = true
            let ceiling = max(seek + frame * 0.05, targetSource + frame * 0.85)
            playheadHold = StepHold(
                expected: seek,
                tolerance: frame * 0.5,
                rejectAtOrAfter: ceiling,
                until: Date().addingTimeInterval(1.5)
            )
            NavDiagnostics.shared.log("nav-engine", "call=stepBack(\(fmt(seek))) held-fallback")
            engine.stepBack(to: seek)
        } else {
            resumeAnchored = false
            playheadHold = StepHold(
                expected: targetSource,
                tolerance: frame * 0.5,
                rejectAtOrAfter: nil,
                until: Date().addingTimeInterval(1.5)
            )
            NavDiagnostics.shared.log("nav-engine", "call=stepExact(\(fmt(seek))) held-fallback")
            engine.stepExact(to: seek)
        }
    }

    private func finishHeld(_ result: HeldFillResult) {
        if result.discarded { return }
        if let source = result.shownSource {
            var cache = gopCache
            if let frame = cache.frame(at: source, fps: fps) {
                gopCache = cache
                let timelineTime = result.shownTimeline ?? result.timeline ?? time
                let prefetch = cache.needsPrefetch(at: frame.sourceTime, direction: heldDirection, fps: fps)
                presentHeld(frame, timelineTime: timelineTime, prefetch: prefetch, direction: heldDirection)
            } else {
                gopCache = cache
            }
            return
        }
        guard let seek = result.seekSource else { return }
        let target = result.targetSource ?? seek
        commitAbsoluteSeek(targetSource: target, seek: seek, timelineTime: result.timeline ?? time)
    }

    private func armHeldTimeout(_ requestID: UInt64) {
        guard armedHeldRequest != requestID else { return }
        armedHeldRequest = requestID
        heldTimeout &+= 1
        let token = heldTimeout
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard token == self.heldTimeout else { return }
            guard self.held.inFlightRequest == requestID else { return }
            self.armedHeldRequest = nil
            _ = self.fillGate.cancelActive()
            self.gopSession.cancel()
            let result = self.held.clear(.timedOut)
            self.heldSynced = false
            NavDiagnostics.shared.log("gop-cache", "timeout request=\(requestID)")
            self.finishHeld(result)
        }
    }

    /// Drops `request` only when it is still the open fill. A newer id is left alone.
    private func forgetCancelledFill(_ request: UInt64?) {
        guard let request, fillGate.requestID == request else { return }
        if armedHeldRequest == request {
            armedHeldRequest = nil
        }
        fillGate.finish(request)
    }

    private func cancelGOPFill(purge: Bool, reason: String) {
        heldTimeout &+= 1
        _ = held.clear(
            reason == "play" ? .play
                : reason == "open" ? .load
                : reason == "window-close" ? .windowClosed
                : .seek
        )
        heldSynced = false
        armedHeldRequest = nil
        let token = gopCache.bumpGeneration()
        if let requestID = fillGate.requestID {
            fillGate.finish(requestID)
        }
        gopSession.cancel()
        if purge {
            gopCache.purge()
            cachedDisplaySource = nil
        }
        NavDiagnostics.shared.log("gop-cache", "cancel \(reason) gen=\(token)")
    }

    private func scheduleGOPFill(
        around sourceTime: TimeInterval? = nil,
        reason: String,
        debounce: Bool,
        requestID: UInt64? = nil,
        fixedWindow: ClosedRange<TimeInterval>? = nil
    ) {
        if requestID == nil, held.inFlightRequest != nil { return }
        guard let path = openedPath else { return }
        let video = asset?.streams.first { $0.codecType == "video" }
        guard let width = video?.width, let height = video?.height, width > 1, height > 1 else { return }
        guard let tools = ToolLocator.locate() else { return }
        let token = gopCache.generation
        let rate = fps
        let keyframes = asset?.keyframes ?? []
        let interlaced = asset?.isInterlaced ?? false
        let origin = observedDemuxerStart ?? 0
        let sourceDuration = asset?.duration ?? duration
        let aroundTime = sourceTime ?? timeline.point(at: time)?.sourceTime ?? time
        var window = fixedWindow ?? GOPFrameCache.windowBounds(
            around: aroundTime,
            keyframes: keyframes,
            fps: rate,
            duration: max(sourceDuration, aroundTime)
        )
        var fillRequest = requestID
        if fillRequest == nil {
            let neighborCached = gopCache.containsWindow(window, fps: rate)
            switch fillGate.decide(window: window, kind: .prefetch, neighborCached: neighborCached) {
            case .skip, .reuse, .attach:
                return
            case .start(let id, let started, _):
                fillRequest = id
                window = started
            }
        } else if let stepID = fillRequest {
            fillGate.note(requestID: stepID, window: window)
        }
        let request = fillRequest
        let decodedWindow = window
        let executable = tools.ffmpeg
        NavDiagnostics.shared.log(
            "gop-cache",
            "schedule \(reason) \(fmt(decodedWindow.lowerBound))...\(fmt(decodedWindow.upperBound)) gen=\(token)"
        )
        let task = Task { @MainActor in
            if debounce {
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard !Task.isCancelled, token == self.gopCache.generation else {
                self.forgetCancelledFill(request)
                return
            }
            let decoder = GOPFrameDecoder(executable: executable)
            let decoded: [RawVideoFrame]
            do {
                decoded = try await decoder.decode(
                    filePath: path,
                    windowStart: decodedWindow.lowerBound,
                    windowEnd: decodedWindow.upperBound,
                    fps: rate,
                    width: width,
                    height: height,
                    isInterlaced: interlaced,
                    demuxerStartTime: origin > 0.001 ? origin : 0
                )
            } catch is CancellationError {
                self.forgetCancelledFill(request)
                return
            } catch {
                guard !Task.isCancelled, token == self.gopCache.generation else {
                    self.forgetCancelledFill(request)
                    return
                }
                NavDiagnostics.shared.log("gop-cache", "decode-failed \(reason)")
                if let request, self.held.inFlightRequest == request {
                    var cache = self.gopCache
                    let result = self.held.receive(
                        requestID: request,
                        frames: [],
                        cache: &cache,
                        generation: token,
                        failed: true
                    )
                    self.gopCache = cache
                    self.fillGate.finish(request)
                    self.finishHeld(result)
                } else if let request {
                    self.fillGate.finish(request)
                }
                return
            }
            guard !Task.isCancelled, token == self.gopCache.generation else {
                self.forgetCancelledFill(request)
                return
            }
            let frames = decoded.map { raw in
                CachedVideoFrame(
                    sourceTime: raw.sourceTime,
                    buffer: FrameBuffer(pixels: raw.pixels, width: raw.width, height: raw.height, stride: raw.stride)
                )
            }
            guard let request else { return }
            let current = self.fillGate.requestID == request || self.held.inFlightRequest == request
            guard current else { return }
            if self.held.inFlightRequest == request {
                var cache = self.gopCache
                let result = self.held.receive(
                    requestID: request,
                    frames: frames,
                    cache: &cache,
                    generation: token,
                    failed: false
                )
                self.gopCache = cache
                self.fillGate.finish(request)
                NavDiagnostics.shared.log("gop-cache", "filled \(decoded.count) \(reason) shown=\(self.fmt(result.shownSource))")
                self.finishHeld(result)
            } else {
                for frame in frames {
                    _ = self.gopCache.insert(frame, generation: token)
                }
                self.fillGate.finish(request)
                NavDiagnostics.shared.log("gop-cache", "filled \(decoded.count) \(reason)")
            }
        }
        gopSession.replace(task)
    }

    private static let openTypes: [UTType] = [
        "mpg", "mpeg", "vob", "ts", "m2ts", "m2t", "m2p", "dat", "mp4", "mkv", "mov",
    ].compactMap { UTType(filenameExtension: $0) }
}

/// Cancels the in-flight paused GOP decode from `deinit` without touching main-actor state.
private final class GOPFillSession: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(_ task: Task<Void, Never>) {
        lock.lock()
        let previous = self.task
        self.task = task
        lock.unlock()
        previous?.cancel()
    }

    func cancel() {
        lock.lock()
        let previous = task
        task = nil
        lock.unlock()
        previous?.cancel()
    }
}

private final class MainBox: @unchecked Sendable {
    nonisolated(unsafe) private weak var model: PlayerModel?
    private let frames = LatestFrameSlot()
    private let snapshots = LatestSnapshotSlot()

    func bind(_ model: PlayerModel) {
        self.model = model
    }

    func apply(_ snapshot: EngineSnapshot) {
        guard snapshots.offer(snapshot) else { return }
        Task { @MainActor in
            guard let snapshot = self.snapshots.take() else { return }
            self.model?.apply(snapshot)
        }
    }

    func present(_ frame: FrameBuffer) {
        guard frames.offer(frame) else { return }
        Task { @MainActor in
            guard let frame = self.frames.take() else { return }
            self.model?.present(frame)
        }
    }

    func deliverProbe(_ asset: MediaAsset, trace: ProbeDiagnostics?) {
        Task { @MainActor in self.model?.adoptProbe(asset, trace: trace) }
    }
}

private final class ProbeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(_ task: Task<Void, Never>) {
        lock.lock()
        let previous = self.task
        self.task = task
        lock.unlock()
        previous?.cancel()
    }

    func cancel() {
        lock.lock()
        let previous = task
        task = nil
        lock.unlock()
        previous?.cancel()
    }
}

private enum FileProbe {
    static func asset(path: String, resources: URL?) async -> ProbeReport? {
        let tools = ToolLocator.locate(resourceDirectory: resources, exists: executable)
        guard let tools else { return nil }
        if Task.isCancelled { return nil }
        do {
            let probed = try await FFprobeService(executable: tools.ffprobe).probeReport(path: path)
            if Task.isCancelled { return nil }
            return probed
        } catch {
            NavDiagnostics.shared.log("probe", "failed path=\(path) error=\(String(describing: error))")
            return nil
        }
    }

    private static func executable(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }
}
#endif
