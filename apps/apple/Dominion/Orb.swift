import SwiftUI

// The etched glass orb from design/thread-icons.js, drawn on a 24 unit grid.
// While he works a line carves a spiral as the orb rolls. A new status is carved in, then the orb makes one gesture and holds still.
struct Orb: View {
    let status: Status
    var index = 0 // keeps neighboring orbs out of step
    var size: CGFloat = 22
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var from: Status?
    @State private var changed = Date.distantPast

    var body: some View {
        TimelineView(.animation(paused: calm || (status != .working && from == nil))) { time in
            Canvas { context, canvas in
                context.translateBy(x: canvas.width / 2, y: canvas.height / 2)
                context.scaleBy(x: size / 24, y: size / 24)
                context.translateBy(x: -12, y: -12)
                OrbDrawing(status: status, from: calm ? nil : from, changed: changed, now: time.date, index: index, calm: calm).draw(in: context)
            }
        }
        .frame(width: size * 1.8, height: size * 1.8) // room for the hop and the ring
        .padding(-size * 0.4)
        .onChange(of: status) { old, _ in from = old; changed = .now }
        .task(id: changed) {
            guard from != nil else { return }
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { from = nil }
        }
        .accessibilityHidden(true)
    }
}

private struct OrbDrawing {
    let status: Status, from: Status?, changed: Date, now: Date, index: Int, calm: Bool

    private static let easeOut = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.23, y: 1), endControlPoint: UnitPoint(x: 0.32, y: 1))
    private static let easeBoth = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.45, y: 0), endControlPoint: UnitPoint(x: 0.55, y: 1))
    private static let center = CGPoint(x: 12, y: 12)
    private static func circle(_ x: Double, _ y: Double, _ r: Double) -> Path { Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
    private static func spiral(_ radius: Double) -> Path {
        var path = Path(); path.move(to: center)
        for i in 1...120 {
            let u = Double(i) / 120, a = u * 6 * .pi
            path.addLine(to: CGPoint(x: 12 + cos(a) * u * radius, y: 12 + sin(a) * u * radius))
        }
        return path
    }
    private static let engraving = spiral(7.6), carving = spiral(9)
    private static let arcs: Path = {
        var path = Path()
        for r in [7.8, 5.6, 3.4] {
            let start = Angle.degrees(-6)
            path.move(to: CGPoint(x: 11.5 + cos(start.radians) * r, y: 11.5 + sin(start.radians) * r))
            path.addArc(center: CGPoint(x: 11.5, y: 11.5), radius: r, startAngle: start, endAngle: .degrees(96), clockwise: false)
        }
        return path
    }()
    private static let shine: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 5.7, y: 10.2)); path.addQuadCurve(to: CGPoint(x: 9.7, y: 5.7), control: CGPoint(x: 6.6, y: 7))
        path.addLine(to: CGPoint(x: 10.4, y: 7.5)); path.addQuadCurve(to: CGPoint(x: 7.5, y: 10.8), control: CGPoint(x: 8.2, y: 8.5))
        path.closeSubpath()
        return path
    }()
    private static let crack = Path { p in p.addLines([(13.5, 3.2), (10.8, 8.2), (14.4, 11), (10.2, 14.5), (12.4, 20.5)].map { CGPoint(x: $0.0, y: $0.1) }) }

    // Straight lines between (time, value) stops
    private func along(_ x: Double, _ stops: [(Double, Double)]) -> Double {
        guard x > 0, x < 1 else { return 0 }
        var last = (0.0, 0.0)
        for stop in stops {
            if x <= stop.0 { return last.1 + (stop.1 - last.1) * (x - last.0) / (stop.0 - last.0) }
            last = stop
        }
        return 0
    }
    private func loop(_ date: Date) -> Double { ((date.timeIntervalSinceReferenceDate + Double(index) * 0.7) / 2.4).truncatingRemainder(dividingBy: 1) }
    private func roll(_ p: Double) -> Double { p < 0.5 ? Self.easeBoth.value(at: p * 2) * 2 - 1 : 1 - Self.easeBoth.value(at: p * 2 - 1) * 2 }

    func draw(in canvas: GraphicsContext) {
        let elapsed = from == nil ? 9 : max(0, now.timeIntervalSince(changed))
        let glide = Self.easeOut.value(at: min(1, elapsed / 0.3)), p = calm ? 0.5 : loop(now)
        var x = 0.0, y = 0.0, turn = 0.0, scale = 1.0
        if status == .working, !calm { x = 2 * roll(p) * glide } else if from == .working { x = 2 * roll(loop(changed)) * (1 - glide) }
        let gesture = elapsed - 0.22
        switch status {
        case .asks: y = along(gesture / 0.56, [(0.2, -4), (0.45, 0), (0.65, -2.5), (1, 0)])
        case .stuck: x += along(gesture / 0.42, [(0.15, -1.8), (0.35, 1.8), (0.55, -1.8), (0.75, 1.8), (1, 0)])
        case .lost: turn = along(gesture / 0.36, [(0.2, -12), (0.5, 6), (1, 0)])
        case .asleep: y = along(elapsed / 0.7, [(0.4, 1.5), (1, 0)]); scale = 1 - y / 1.5 * 0.07
        case .done where gesture > 0 && gesture < 0.62:
            let out = Self.easeOut.value(at: gesture / 0.62)
            canvas.stroke(Self.circle(12, 12, 10.4 * (1 + 0.55 * out)), with: .color(status.glass.opacity(1 - out)), lineWidth: 1.5)
        default: break
        }

        var body = canvas
        body.translateBy(x: 12 + x, y: 12 + y); body.rotate(by: .degrees(turn)); body.scaleBy(x: scale, y: scale); body.translateBy(x: -12, y: -12)
        var inside = body
        inside.clip(to: Self.circle(12, 12, 8.7))
        if let from, elapsed < 0.42 {
            fill(inside, from)
            var over = inside
            over.translateBy(x: 12, y: 12); over.rotate(by: .degrees(-360 * (1 - Self.easeOut.value(at: elapsed / 0.42)))); over.translateBy(x: -12, y: -12)
            over.stroke(Self.carving.trimmedPath(from: 0, to: elapsed / 0.42), with: .color(status.glass), style: StrokeStyle(lineWidth: 3.8, lineCap: .round, lineJoin: .round))
            if elapsed > 0.336 { fill(inside, status) }
        } else { fill(inside, status) }

        var face = body
        face.opacity = min(1, max(0, (elapsed - 0.26) / 0.06))
        let ink = Color.ground, asleep = status == .asleep
        if status == .working {
            var spin = face
            spin.translateBy(x: 12, y: 12); spin.rotate(by: .degrees(calm ? 0 : 65 * roll(p))); spin.translateBy(x: -12, y: -12)
            let start = p > 0.55 ? Self.easeBoth.value(at: (p - 0.55) / 0.45) : 0, end = p < 0.45 ? Self.easeBoth.value(at: p / 0.45) : 1
            spin.stroke(Self.engraving.trimmedPath(from: start, to: end), with: .color(ink), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
        } else if status == .lost {
            let drawn = Self.easeBoth.value(at: min(1, max(0, (elapsed - 0.26) / 0.36)))
            face.stroke(Self.crack.trimmedPath(from: 0, to: drawn), with: .color(Color(hex: 0xe08d93)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        } else {
            face.stroke(Self.arcs, with: .color(asleep ? .edge : ink), style: StrokeStyle(lineWidth: 1, lineCap: .round))
        }
        face.fill(Self.shine, with: .color(asleep ? .edge : .ink))
        body.stroke(Self.circle(12, 12, 10.4), with: .color(asleep ? .edge : status == .lost ? Color(hex: 0xc0686f) : Color(hex: 0xceccc5)), lineWidth: 1.1)
    }

    private func fill(_ context: GraphicsContext, _ status: Status) {
        context.fill(Self.circle(12, 12, 9), with: .color(status.shade))
        context.fill(Self.circle(10.3, 9.9, 8.4), with: .color(status.glass))
    }
}
