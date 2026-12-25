#if os(macOS)
import SwiftUI

struct TimelineScrubber: View {
    var model: PlayerModel
    @State private var session = ScrubSession()

    var body: some View {
        let playhead = model.time
        let span = model.duration
        let ticks = model.keyframeTimes
        let inMark = model.inMark
        let outMark = model.outMark
        GeometryReader { geo in
            let width = geo.size.width
            Canvas { context, size in
                let track = CGRect(x: 12, y: (size.height - 8) / 2, width: max(0, size.width - 24), height: 8)
                context.fill(
                    Path(roundedRect: track, cornerRadius: 2),
                    with: .color(.white.opacity(0.16))
                )
                if let inMark, let outMark, span > 0 {
                    let start = xPosition(min(inMark, outMark), span: span, width: size.width)
                    let end = xPosition(max(inMark, outMark), span: span, width: size.width)
                    let selection = CGRect(x: start, y: track.minY, width: max(1, end - start), height: track.height)
                    context.fill(Path(selection), with: .color(Self.selection))
                }
                if span > 0 {
                    var lastX = -2.0
                    for tick in ticks {
                        let x = xPosition(tick, span: span, width: size.width)
                        if x - lastX < 1 { continue }
                        lastX = x
                        var mark = Path()
                        mark.move(to: CGPoint(x: x, y: track.minY - 7))
                        mark.addLine(to: CGPoint(x: x, y: track.minY))
                        context.stroke(mark, with: .color(.white.opacity(0.42)), lineWidth: 1)
                    }
                }
                if let inMark {
                    context.fill(flag(at: xPosition(inMark, span: span, width: size.width), leading: true, height: size.height), with: .color(Self.selection))
                }
                if let outMark {
                    context.fill(flag(at: xPosition(outMark, span: span, width: size.width), leading: false, height: size.height), with: .color(Self.selection))
                }
                if span > 0 {
                    let head = xPosition(playhead, span: span, width: size.width)
                    context.fill(
                        Path(CGRect(x: head - 1, y: 3, width: 2, height: size.height - 6)),
                        with: .color(.white)
                    )
                }
            }
            .contentShape(Rectangle())
            .gesture(drag(width: width))
        }
        .frame(height: 36)
        .background(Color(red: 0.07, green: 0.07, blue: 0.07))
        .help("I sets In. O sets Out. Delete cuts the selection.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue("\(model.currentTimecode) of \(model.durationTimecode)")
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard model.duration > 0, width > 24 else { return }
                if session.target == nil {
                    session.target = hit(value.startLocation.x, width: width)
                }
                let timelineTime = time(at: value.location.x, width: width)
                switch session.target {
                case .markIn:
                    model.previewIn(at: timelineTime)
                case .markOut:
                    model.previewOut(at: timelineTime)
                case .playhead, nil:
                    model.seek(to: timelineTime)
                }
            }
            .onEnded { _ in
                switch session.target {
                case .markIn:
                    model.commitIn()
                case .markOut:
                    model.commitOut()
                case .playhead, nil:
                    model.finishScrub()
                }
                session.target = nil
            }
    }

    private func hit(_ x: CGFloat, width: CGFloat) -> ScrubTarget {
        let inDistance = model.inMark.map { abs(x - xPosition($0, span: model.duration, width: width)) } ?? .greatestFiniteMagnitude
        let outDistance = model.outMark.map { abs(x - xPosition($0, span: model.duration, width: width)) } ?? .greatestFiniteMagnitude
        if inDistance <= 10 && inDistance <= outDistance { return .markIn }
        if outDistance <= 10 { return .markOut }
        return .playhead
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        let track = width - 24
        guard track > 0, model.duration > 0 else { return 0 }
        let fraction = min(max((x - 12) / track, 0), 1)
        return fraction * model.duration
    }

    private func xPosition(_ time: TimeInterval, span: TimeInterval, width: CGFloat) -> CGFloat {
        let track = max(0, width - 24)
        guard span > 0 else { return 12 }
        return 12 + CGFloat(min(max(time, 0), span) / span) * track
    }

    private func flag(at x: CGFloat, leading: Bool, height: CGFloat) -> Path {
        let y0 = 5.0
        let y1 = height - 5
        let mid = height / 2
        var path = Path()
        if leading {
            path.move(to: CGPoint(x: x, y: y0))
            path.addLine(to: CGPoint(x: x, y: y1))
            path.addLine(to: CGPoint(x: x + 8, y: mid))
        } else {
            path.move(to: CGPoint(x: x, y: y0))
            path.addLine(to: CGPoint(x: x, y: y1))
            path.addLine(to: CGPoint(x: x - 8, y: mid))
        }
        path.closeSubpath()
        return path
    }

    private static let selection = Color(red: 0.93, green: 0.62, blue: 0.16)
}

private final class ScrubSession {
    var target: ScrubTarget?
}

private enum ScrubTarget {
    case playhead
    case markIn
    case markOut
}
#endif
