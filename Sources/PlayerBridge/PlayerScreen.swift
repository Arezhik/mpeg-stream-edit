#if os(macOS)
import AppKit
import Metal
import SwiftUI

public struct PlayerScreen: View {
    @Bindable var model: PlayerModel

    public init(model: PlayerModel) {
        self.model = model
    }

    public var body: some View {
        VStack(spacing: 0) {
            video
            transport
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Open…", action: model.openPanel)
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
                PlayerMetalRepresentable(model: model)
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
        .overlay(alignment: .top) { Divider() }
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
        provider.loadItem(forTypeIdentifier: "public.file-url", options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = item as? URL
            }
            guard let url else { return }
            Task { @MainActor in model.open(url: url) }
        }
        return true
    }
}

private struct PlayerMetalRepresentable: NSViewRepresentable {
    var model: PlayerModel

    func makeNSView(context: Context) -> MetalVideoView {
        let view = MetalVideoView()
        view.model = model
        model.frameHandler = { [weak view] frame in view?.draw(frame) }
        context.coordinator.install(model: model)
        return view
    }

    func updateNSView(_ view: MetalVideoView, context: Context) {
        view.model = model
        view.aspect = CGFloat(model.displayAspect)
    }

    func makeCoordinator() -> KeyMonitor { KeyMonitor() }
}

private final class KeyMonitor {
    private var token: Any?

    func install(model: PlayerModel) {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window != nil, event.window === NSApp.keyWindow else { return event }
            if event.modifierFlags.contains(.command) { return event }
            let repeated = event.isARepeat
            let key: TransportKey?
            switch event.keyCode {
            case 123: key = .stepBack
            case 124: key = .stepForward
            case 115: key = .jumpStart
            case 119: key = .jumpEnd
            case 49: key = repeated ? nil : .space
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "j": key = repeated ? nil : .j
                case "k": key = repeated ? nil : .k
                case "l": key = repeated ? nil : .l
                case " ": key = repeated ? nil : .space
                case "f": key = nil
                default: key = nil
                }
                if event.charactersIgnoringModifiers?.lowercased() == "f", !repeated {
                    Task { @MainActor in model.toggleFullscreen() }
                    return nil
                }
            }
            guard let key else { return event }
            Task { @MainActor in model.handle(key) }
            return nil
        }
    }

    deinit {
        if let token { NSEvent.removeMonitor(token) }
    }
}

final class MetalVideoView: NSView {
    var model: PlayerModel?
    var aspect: CGFloat = 0
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var texture: MTLTexture?
    private var textureSize = CGSize.zero
    private let metalLayer = CAMetalLayer()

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

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
    }

    func draw(_ frame: FrameBuffer) {
        aspect = model?.displayAspect ?? aspect
        guard let device, let queue, let pipeline,
              let drawable = metalLayer.nextDrawable(),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: pass(drawable)) else { return }
        let tex = texture(device: device, frame: frame)
        encoder.setRenderPipelineState(pipeline)
        var verts = vertices(view: drawable.layer.drawableSize, aspect: aspect > 0 ? aspect : CGFloat(frame.width) / CGFloat(max(frame.height, 1)))
        encoder.setVertexBytes(&verts, length: MemoryLayout<Float>.stride * verts.count, index: 0)
        encoder.setFragmentTexture(tex, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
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
