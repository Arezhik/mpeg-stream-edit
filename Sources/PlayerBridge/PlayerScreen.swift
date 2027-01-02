import Foundation

/// Editing-strip geometry. Mark In, Mark Out, and Cut stay in one cluster with no
/// expanding spacer, so a full-width frame centers them. Captions are a trailing
/// overlay and do not join that cluster. The inset matches the transport row.
public enum EditStripLayout: Sendable {
    /// Points of horizontal inset, same as the transport row.
    public static let horizontalPadding: Double = 12

    /// Captions sit on this edge, outside the centered mark cluster.
    public static let captionsEdge: CaptionsEdge = .trailingOverlay

    public enum CaptionsEdge: String, Equatable, Sendable {
        case trailingOverlay

        /// True only when captions are inside the mark cluster and would pull it off center.
        public var joinsMarkCluster: Bool {
            switch self {
            case .trailingOverlay:
                return false
            }
        }
    }
}

#if os(macOS)
import AppKit
import Metal
import MediaCore
import SwiftUI

public struct PlayerScreen: View {
    @Bindable var model: PlayerModel
    private let cutFocus: CutCommandFocus
    @State private var showingExport = false
    @State private var exportRun = ExportRun()

    public init(model: PlayerModel, cutFocus: CutCommandFocus? = nil) {
        self.model = model
        self.cutFocus = cutFocus ?? CutCommandFocus()
    }

    public var body: some View {
        VStack(spacing: 0) {
            fileNameBar
            video
            TimelineScrubber(model: model)
            editSegmentList
            timecodeBreakList
            editStrip
            transport
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: model.exportRequest) { _, _ in
            showExport()
        }
        .sheet(isPresented: $showingExport) {
            ExportSheet(model: model, run: exportRun)
        }
        .sheet(isPresented: $model.showGoToTimeSheet) {
            GoToTimeSheet(model: model)
        }
        .sheet(isPresented: $model.showTimecodeSheet) {
            FixTimecodeBreaksSheet(model: model)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Open…", action: model.openPanel)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Export…", action: showExport)
                    .disabled(model.phase != .ready || model.duration <= 0)
            }
            ToolbarItem(placement: .primaryAction) {
                Button(action: model.toggleFullscreen) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .help("Full Screen")
            }
        }
    }

    private var video: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                PlayerMetalRepresentable(model: model, cutFocus: cutFocus)
                if model.showDamageBanner {
                    VStack {
                        Text("Broken timestamps. Playback continues.")
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.72), in: Capsule())
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(12)
                }
                if let note = model.markNote {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(note)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.72), in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                }
                overlay
            }
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(coordinateSpace: .local).onEnded { value in
                    guard geo.size.width > 0 else { return }
                    model.seek(fraction: value.location.x / geo.size.width)
                }
            )
            .onDrop(of: [.fileURL], isTargeted: nil, perform: drop)
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.phase {
        case .ready:
            EmptyView()
        case .loading:
            ProgressView()
                .controlSize(.large)
                .colorScheme(.dark)
        case .empty:
            message("Drop an MPEG-2, VOB, or TS file", showOpen: true)
        case .missing:
            message(model.statusDetail ?? "File not found", showOpen: true)
        case .unsupported:
            message(model.statusDetail ?? "This file can't be played", showOpen: true)
        case .error:
            message(model.statusDetail ?? "This file didn't start playing", showOpen: true)
        case .missingLibrary:
            message(model.statusDetail ?? "libmpv was not found. Install it with Homebrew, or bundle libmpv.2.dylib.", showOpen: false)
        }
    }

    private func message(_ text: String, showOpen: Bool) -> some View {
        VStack(spacing: 12) {
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
            if showOpen {
                Button("Open…", action: model.openPanel)
            }
        }
        .padding(24)
    }

    private var timecodeBreakList: some View {
        Group {
            if !model.timecodeBreaks.isEmpty {
                VStack(spacing: 4) {
                    HStack {
                        Text("Timecode Breaks")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(model.timecodeBreaks.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.timecodeBreaks) { breakItem in
                                Button {
                                    model.seekToBreak(breakItem)
                                } label: {
                                    Text(TimecodeFormat.string(seconds: model.timelineTime(for: breakItem), fps: model.fps))
                                        .font(.system(.caption, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                }
                                .buttonStyle(.bordered)
                                .help("\(breakItem.stream.label) PTS \(breakItem.previousPTS) jumps to \(breakItem.nextPTS)")
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(alignment: .top) { Divider() }
            }
        }
    }

    private var editSegmentList: some View {
        Group {
            if model.editSegmentRows.count >= 1 {
                VStack(spacing: 0) {
                    HStack {
                        Text("Kept Segments")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(model.editSegmentRows.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.editSegmentRows.indices, id: \.self) { index in
                                let row = model.editSegmentRows[index]
                                let isCurrent = model.time >= row.timelineStart &&
                                    (model.time < row.timelineEnd || (index == model.editSegmentRows.count - 1 && model.time <= row.timelineEnd))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(index + 1). \(row.sourceName)")
                                        .font(.caption)
                                        .lineLimit(1)
                                    Text("\(TimecodeFormat.string(seconds: row.timelineStart, fps: model.fps))–\(TimecodeFormat.string(seconds: row.timelineEnd, fps: model.fps))")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text("Duration \(TimecodeFormat.string(seconds: row.duration, fps: model.fps))")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Text("Source \(TimecodeFormat.string(seconds: row.sourceIn, fps: model.fps))–\(TimecodeFormat.string(seconds: row.sourceOut, fps: model.fps))")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(isCurrent ? Color.accentColor.opacity(0.38) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(
                                            isCurrent ? Color.accentColor : Color.secondary.opacity(0.45),
                                            lineWidth: isCurrent ? 2 : 1
                                        )
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 6))
                                .onTapGesture(count: 2) {
                                    model.selectSegment(row)
                                }
                                .onTapGesture(count: 1) {
                                    model.seek(to: row.timelineStart)
                                }
                                .help("Single-click seeks; double-click selects this kept segment")
                                .accessibilityAddTraits(.isButton)
                                .accessibilityLabel(isCurrent ? "Playhead, segment \(index + 1)" : "Segment \(index + 1)")
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(alignment: .top) { Divider() }
            }
        }
    }

    private var fileNameBar: some View {
        Text(model.openedFileName ?? "")
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
            .help(model.openedFileName ?? "")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("File")
            .accessibilityValue(model.openedFileName ?? "")
            .accessibilityIdentifier("mpegStreamEdit.fileName")
    }

    private var editStrip: some View {
        // No Spacer in the cluster: the full-width frame centers Mark In / Mark Out / Cut.
        // Captions are a trailing overlay so they do not pull that cluster to the leading edge.
        markCluster
            .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
            .overlay(alignment: .trailing) {
                if EditStripLayout.captionsEdge == .trailingOverlay {
                    captionsToggle
                }
            }
            .padding(.horizontal, CGFloat(EditStripLayout.horizontalPadding))
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .top) { Divider() }
    }

    private var markCluster: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Button(action: { model.setInAtPlayhead() }) {
                    Label("Mark In", systemImage: "arrow.right.to.line")
                        .frame(height: 26)
                }
                .buttonStyle(.borderless)
                .disabled(!model.canMark)
                .help(EditControlsState.markInHelp(canMark: model.canMark))
                .accessibilityLabel("Mark In")
                .accessibilityIdentifier("mpegStreamEdit.editStrip.markIn")
                Button(action: { model.setOutAtPlayhead() }) {
                    Label("Mark Out", systemImage: "arrow.left.to.line")
                        .frame(height: 26)
                }
                .buttonStyle(.borderless)
                .disabled(!model.canMark)
                .help(EditControlsState.markOutHelp(canMark: model.canMark))
                .accessibilityLabel("Mark Out")
                .accessibilityIdentifier("mpegStreamEdit.editStrip.markOut")
            }
            Divider()
                .frame(height: 16)
            Button(action: { model.deleteSelection() }) {
                Label("Cut", systemImage: "scissors")
                    .frame(height: 26)
            }
            .buttonStyle(.borderless)
            .disabled(!model.canCut)
            .help(model.cutHelp)
            .accessibilityLabel("Cut")
            .accessibilityIdentifier("mpegStreamEdit.editStrip.cut")
        }
    }

    private var captionsToggle: some View {
        Toggle(isOn: $model.showClosedCaptions) {
            Image(systemName: CaptionControl.symbolName)
                .frame(width: 28, height: 26)
        }
        .toggleStyle(.button)
        .disabled(!model.captionsToggleEnabled)
        .help(model.captionsHelp)
        .accessibilityIdentifier(CaptionControl.editStripAccessibilityIdentifier)
        .accessibilityLabel(CaptionControl.accessibilityLabel)
        .accessibilityValue(CaptionControl.accessibilityValue(showCaptions: model.showClosedCaptions))
        .background {
            if CaptionControl.highlightsCaptionControl(
                showCaptions: model.showClosedCaptions,
                enabled: model.captionsToggleEnabled
            ) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.35))
            }
        }
    }

    private var transport: some View {
        HStack(spacing: 8) {
            keyButton("backward.end.fill", "Go to Start", .jumpStart)
            keyButton("backward.frame.fill", "Step Back", .stepBack)
            keyButton("backward.fill", "Play Reverse", .j)
            Button(action: { model.handle(.space) }) {
                Image(systemName: model.shuttleRate == 0 ? "play.fill" : "pause.fill")
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.borderless)
            .help("Play or Pause (Space)")
            .accessibilityLabel(model.shuttleRate == 0 ? "Play" : "Pause")
            keyButton("forward.fill", "Play Forward", .l)
            keyButton("forward.frame.fill", "Step Forward", .stepForward)
            keyButton("forward.end.fill", "Go to End", .jumpEnd)
            Text(model.rateBadge)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .frame(width: 64, alignment: .leading)
            Spacer(minLength: 8)
            Text("\(model.currentTimecode)  /  \(model.durationTimecode)")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .monospacedDigit()
            Image(systemName: model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(.secondary)
            Slider(value: $model.volume, in: 0...1)
                .controlSize(.small)
                .frame(width: 90)
                .accessibilityLabel("Volume")
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func showExport() {
        guard model.phase == .ready, model.duration > 0 else { return }
        showingExport = true
    }

    private func keyButton(_ symbol: String, _ help: String, _ key: TransportKey) -> some View {
        Button(action: { model.handle(key) }) {
            Image(systemName: symbol)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        let target = KeyTarget()
        target.bind(model: model, view: nil)
        provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            target.open(url)
        }
        return true
    }
}

private struct PlayerMetalRepresentable: NSViewRepresentable {
    var model: PlayerModel
    var cutFocus: CutCommandFocus

    func makeNSView(context: Context) -> MetalVideoView {
        let view = MetalVideoView()
        view.model = model
        connectFrames(model: model, view: view)
        bindWindow(view, context: context)
        return view
    }

    func updateNSView(_ view: MetalVideoView, context: Context) {
        view.model = model
        view.aspect = CGFloat(model.displayAspect)
        connectFrames(model: model, view: view)
        bindWindow(view, context: context)
    }

    static func dismantleNSView(_ nsView: MetalVideoView, coordinator: KeyMonitor) {
        LiveVideoViews.remove(nsView)
        nsView.onWindowChange = nil
        coordinator.stop()
        if LiveVideoViews.isEmpty {
            nsView.model?.endHeldStepping()
            nsView.model?.frameHandler = nil
        }
        nsView.model = nil
    }

    /// One handler draws every live player view. A new view replays the retained frame.
    private func connectFrames(model: PlayerModel, view: MetalVideoView) {
        let inserted = LiveVideoViews.insert(view)
        if model.frameHandler == nil {
            model.frameHandler = { LiveVideoViews.draw($0) }
        } else if inserted {
            model.replayRetainedFrame()
        }
    }

    private func bindWindow(_ view: MetalVideoView, context: Context) {
        let coordinator = context.coordinator
        let model = model
        let cutFocus = cutFocus
        view.onWindowChange = { [weak view, weak coordinator, weak model] in
            MainActor.assumeIsolated {
                guard let view, let coordinator, let model else { return }
                coordinator.install(model: model, view: view, cutFocus: cutFocus)
            }
        }
        coordinator.install(model: model, view: view, cutFocus: cutFocus)
    }

    func makeCoordinator() -> KeyMonitor { KeyMonitor() }
}

/// Holds the player across the key-monitor and drop callbacks without capturing a main-actor class.
private final class KeyTarget: @unchecked Sendable {
    nonisolated(unsafe) weak var model: PlayerModel?
    nonisolated(unsafe) weak var view: NSView?
    nonisolated(unsafe) var cutFocus: CutCommandFocus?

    func bind(model: PlayerModel, view: NSView?, cutFocus: CutCommandFocus? = nil) {
        self.model = model
        self.view = view
        if let cutFocus {
            self.cutFocus = cutFocus
        }
    }

    func open(_ url: URL) {
        Task { @MainActor in
            self.model?.open(url: url)
        }
    }

    func releaseStep() {
        Task { @MainActor in
            self.model?.releaseHeldKey()
        }
    }

    /// True when this window handled the key and the monitor should swallow it.
    func consume(
        keyCode: UInt16,
        characters: String?,
        repeated: Bool,
        command: Bool,
        option: Bool,
        shift: Bool,
        windowNumber: Int
    ) -> Bool {
        let lowered = characters?.lowercased()
        return MainActor.assumeIsolated {
            let playerWindow = self.view?.window
            let playerKey = playerWindow != nil
                && playerWindow === NSApp.keyWindow
                && playerWindow?.windowNumber == windowNumber
            if let playerWindow {
                PlayerCutWindow.window = playerWindow
            }
            let focus = CutCommandPerformer.currentFocus(playerWindowIsKey: playerKey)
            self.cutFocus?.apply(focus)
            switch CutShortcut.disposition(
                keyCode: keyCode,
                characters: lowered,
                command: command,
                focus: focus,
                canCut: self.model?.canCut ?? false,
                playerWindowIsKey: playerKey,
                repeated: repeated
            ) {
            case .timelineCut:
                guard let model = self.model else { return false }
                model.deleteSelection()
                return true
            case .textCut:
                CutCommandPerformer.performTextCut()
                return true
            case .ignore:
                return true
            case .pass:
                if command { return false }
            }
            guard playerKey, focus != .editableText,
                  let action = Self.action(
                    keyCode: keyCode,
                    characters: lowered,
                    repeated: repeated,
                    option: option,
                    shift: shift
                  ),
                  let model = self.model else {
                return false
            }
            switch action {
            case .transport(let key):
                model.handle(key)
            case .fullscreen:
                model.toggleFullscreen()
            case .markIn:
                model.setInAtPlayhead()
            case .markOut:
                model.setOutAtPlayhead()
            case .goToMark(let edge):
                model.goToMark(edge)
            case .cancelSelection:
                model.cancelSelection()
            case .extendSelection(let direction):
                model.extendSelection(direction: direction)
            case .repeatSelection:
                model.toggleRepeatedSelection()
            }
            return true
        }
    }

    private enum Action: Sendable {
        case transport(TransportKey)
        case fullscreen
        case markIn
        case markOut
        case goToMark(MarkJumpEdge)
        case cancelSelection
        case extendSelection(SelectionDirection)
        case repeatSelection
    }

    private static func action(
        keyCode: UInt16,
        characters: String?,
        repeated: Bool,
        option: Bool,
        shift: Bool
    ) -> Action? {
        if option {
            switch keyCode {
            case 123: return repeated ? nil : .goToMark(.markIn)
            case 124: return repeated ? nil : .goToMark(.markOut)
            default: break
            }
            switch characters {
            case "j": return repeated ? nil : .transport(.slowBackward)
            case "l": return repeated ? nil : .transport(.slowForward)
            default: break
            }
        }
        if option, characters == "k" {
            return repeated ? nil : .repeatSelection
        }
        if shift {
            switch keyCode {
            case 123: return .extendSelection(.backward)
            case 124: return .extendSelection(.forward)
            case 125: return .extendSelection(.forward)
            case 126: return .extendSelection(.backward)
            default: break
            }
        }
        if let key = ArrowKeys.transport(keyCode) {
            return .transport(key)
        }
        switch keyCode {
        case 49: return repeated ? nil : .transport(.space)
        case CutShortcut.deleteKeyCode, CutShortcut.forwardDeleteKeyCode:
            return nil
        case 7: return repeated ? nil : .cancelSelection
        default: break
        }
        switch characters {
        case "j": return repeated ? nil : .transport(.j)
        case "k": return repeated ? nil : .transport(.k)
        case "l": return repeated ? nil : .transport(.l)
        case " ": return repeated ? nil : .transport(.space)
        case "f": return repeated ? nil : .fullscreen
        case "i": return repeated ? nil : .markIn
        case "o": return repeated ? nil : .markOut
        default: return nil
        }
    }
}

@MainActor
private final class KeyMonitor {
    private var token: Any?
    private var upToken: Any?
    private var focusToken: Any?
    private var focusObserver: NSObjectProtocol?
    private let target = KeyTarget()
    private let closeWatch = CloseWatch()

    func install(model: PlayerModel, view: NSView, cutFocus: CutCommandFocus) {
        target.bind(model: model, view: view, cutFocus: cutFocus)
        if let window = view.window {
            PlayerCutWindow.window = window
        }
        closeWatch.sync(window: view.window, model: model)
        publishFocus()
        guard token == nil else { return }
        let target = target
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let consumed = target.consume(
                keyCode: event.keyCode,
                characters: event.charactersIgnoringModifiers,
                repeated: event.isARepeat,
                command: event.modifierFlags.contains(.command),
                option: event.modifierFlags.contains(.option),
                shift: event.modifierFlags.contains(.shift),
                windowNumber: event.windowNumber
            )
            return consumed ? nil : event
        }
        upToken = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { event in
            target.releaseStep()
            return event
        }
        focusToken = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            MainActor.assumeIsolated {
                self?.publishFocus()
            }
            return event
        }
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.publishFocus()
            }
        }
    }

    func publishFocus() {
        let playerKey = target.view?.window != nil && target.view?.window === NSApp.keyWindow
        if let window = target.view?.window {
            PlayerCutWindow.window = window
        }
        target.cutFocus?.apply(CutCommandPerformer.currentFocus(playerWindowIsKey: playerKey))
    }

    func stop() {
        closeWatch.dismantle()
        if let token {
            NSEvent.removeMonitor(token)
            self.token = nil
        }
        if let upToken {
            NSEvent.removeMonitor(upToken)
            self.upToken = nil
        }
        if let focusToken {
            NSEvent.removeMonitor(focusToken)
            self.focusToken = nil
        }
        if let focusObserver {
            NotificationCenter.default.removeObserver(focusObserver)
            self.focusObserver = nil
        }
    }
}

/// Observes the player view's own window. Does not replace SwiftUI's window delegate.
private final class CloseWatch: @unchecked Sendable {
    nonisolated(unsafe) private weak var model: PlayerModel?
    nonisolated(unsafe) private var observer: NSObjectProtocol?
    nonisolated(unsafe) private weak var window: NSWindow?
    nonisolated(unsafe) private var tracking = false

    @MainActor
    func sync(window: NSWindow?, model: PlayerModel) {
        self.model = model
        guard let window else {
            // Keep the observer. willClose can arrive after the view's window is nil.
            return
        }
        if self.window === window, observer != nil, tracking {
            return
        }
        if tracking {
            tracking = false
            removeObserver()
            model.noteWindowDetached()
        } else {
            removeObserver()
        }
        self.window = window
        tracking = true
        model.noteWindowOpened(.player)
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.receiveWillClose()
            }
        }
    }

    /// Posted for a real close. Minimize and fullscreen do not post this.
    @MainActor
    private func receiveWillClose() {
        guard tracking else { return }
        tracking = false
        removeObserver()
        window = nil
        model?.noteWindowClosed(.player)
    }

    /// View removed without willClose (a rebuild). Does not pause.
    @MainActor
    func dismantle() {
        if tracking {
            tracking = false
            model?.noteWindowDetached()
        }
        removeObserver()
        window = nil
        model = nil
    }

    private func removeObserver() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }
}

@MainActor
private enum LiveVideoViews {
    private static let table = NSHashTable<MetalVideoView>.weakObjects()

    static func insert(_ view: MetalVideoView) -> Bool {
        if table.contains(view) { return false }
        table.add(view)
        return true
    }

    static func remove(_ view: MetalVideoView) {
        table.remove(view)
    }

    static var isEmpty: Bool {
        table.allObjects.isEmpty
    }

    static func draw(_ frame: FrameBuffer) {
        for view in table.allObjects {
            view.draw(frame)
        }
    }
}

final class MetalVideoView: NSView {
    var model: PlayerModel?
    var aspect: CGFloat = 0
    var onWindowChange: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?()
    }
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var texture: MTLTexture?
    private var textureSize = CGSize.zero
    private let metalLayer = CAMetalLayer()
    /// Last frame asked for. The layer often has no drawable until layout, so a close/reopen retries there.
    private var pendingFrame: FrameBuffer?
    private var frameNeedsDraw = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = metalLayer
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        device = MTLCreateSystemDefaultDevice()
        metalLayer.device = device
        queue = device?.makeCommandQueue()
        pipeline = makePipeline()
    }

    required init?(coder: NSCoder) { return nil }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        renderIfPossible()
    }

    func draw(_ frame: FrameBuffer) {
        pendingFrame = frame
        frameNeedsDraw = true
        renderIfPossible()
    }

    /// True when the frame was committed. False when the layer has no drawable yet.
    private func render(_ frame: FrameBuffer) -> Bool {
        aspect = model?.displayAspect ?? aspect
        guard bounds.width > 1, bounds.height > 1,
              let device, let queue, let pipeline,
              let drawable = metalLayer.nextDrawable(),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass(drawable)) else { return false }
        let tex = texture(device: device, frame: frame)
        encoder.setRenderPipelineState(pipeline)
        var verts = vertices(view: drawable.layer.drawableSize, aspect: aspect > 0 ? aspect : CGFloat(frame.width) / CGFloat(max(frame.height, 1)))
        encoder.setVertexBytes(&verts, length: MemoryLayout<Float>.stride * verts.count, index: 0)
        encoder.setFragmentTexture(tex, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
        return true
    }

    private func renderIfPossible() {
        guard frameNeedsDraw, let pendingFrame else { return }
        if render(pendingFrame) {
            frameNeedsDraw = false
        }
    }

    private func pass(_ drawable: CAMetalDrawable) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        return pass
    }

    private func texture(device: MTLDevice, frame: FrameBuffer) -> MTLTexture? {
        if texture == nil || Int(textureSize.width) != frame.width || Int(textureSize.height) != frame.height {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: frame.width, height: frame.height, mipmapped: false)
            desc.usage = [.shaderRead]
            texture = device.makeTexture(descriptor: desc)
            textureSize = CGSize(width: frame.width, height: frame.height)
        }
        frame.pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture?.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height), mipmapLevel: 0, withBytes: base, bytesPerRow: frame.stride)
        }
        return texture
    }

    private func vertices(view: CGSize, aspect: CGFloat) -> [Float] {
        let rect = letterbox(videoAspect: aspect, view: view)
        let x0 = Float(rect.minX / view.width) * 2 - 1
        let x1 = Float(rect.maxX / view.width) * 2 - 1
        let y0 = Float(rect.minY / view.height) * 2 - 1
        let y1 = Float(rect.maxY / view.height) * 2 - 1
        return [
            x0, y1, 0, 0,
            x0, y0, 0, 1,
            x1, y0, 1, 1,
            x0, y1, 0, 0,
            x1, y0, 1, 1,
            x1, y1, 1, 0,
        ]
    }

    private func letterbox(videoAspect: CGFloat, view: CGSize) -> CGRect {
        guard videoAspect > 0, view.width > 0, view.height > 0 else {
            return CGRect(origin: .zero, size: view)
        }
        let viewAspect = view.width / view.height
        if videoAspect > viewAspect {
            let h = view.width / videoAspect
            return CGRect(x: 0, y: (view.height - h) / 2, width: view.width, height: h)
        }
        let w = view.height * videoAspect
        return CGRect(x: (view.width - w) / 2, y: 0, width: w, height: view.height)
    }

    private func makePipeline() -> MTLRenderPipelineState? {
        guard let device else { return nil }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct V { float4 p [[position]]; float2 uv; };
        vertex V vmain(uint id [[vertex_id]], constant float4 *verts [[buffer(0)]]) {
            float4 c = verts[id];
            V out;
            out.p = float4(c.x, c.y, 0, 1);
            out.uv = c.zw;
            return out;
        }
        fragment float4 fmain(V in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler s(filter::linear);
            float4 c = tex.sample(s, in.uv);
            c.a = 1.0;
            return c;
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil),
              let v = library.makeFunction(name: "vmain"),
              let f = library.makeFunction(name: "fmain") else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v
        desc.fragmentFunction = f
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: desc)
    }
}
#endif
