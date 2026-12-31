import SwiftUI

extension Status {
    var glass: Color {
        switch self {
        case .waking: Color(hex: 0x8b877e)
        case .working: Color(hex: 0xa5a198)
        case .asks: Color(hex: 0xc77d58)
        case .stuck: Color(hex: 0xc0686f)
        case .lost: Color(hex: 0x45292c)
        case .done: Color(hex: 0x86a58e)
        case .asleep: Color(hex: 0x2c2c2b)
        }
    }
    var shade: Color {
        switch self {
        case .waking: Color(hex: 0x5f5c55)
        case .working: Color(hex: 0x6b675f)
        case .asks: Color(hex: 0x8c5136)
        case .stuck: Color(hex: 0x7f3f45)
        case .lost: Color(hex: 0x2b1b1d)
        case .done: Color(hex: 0x56705f)
        case .asleep: Color(hex: 0x212120)
        }
    }
    // Which frames of design/art/wizard.png show it. More than one makes him walk.
    var frames: [Int] {
        switch self {
        case .waking, .working: [1, 0, 2, 0]
        case .asks: [3]
        case .done: [4]
        case .stuck: [5]
        case .lost: [6]
        case .asleep: [7]
        }
    }
}

// The small wizard. Each frame is 48 pixels square, so he stays sharp at 48 points and its multiples.
struct Sprite: View {
    var frames = [0]
    var size: CGFloat = 48
    @State private var blinking = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private static let closed = [0: 8, 3: 9, 5: 10] // the poses that wait for you, with his eyes shut
    private var blink: Int? { calm || frames.count > 1 ? nil : Self.closed[frames[0]] }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.18, paused: calm || frames.count < 2)) { time in
            let step = calm || frames.count < 2 ? 0 : Int(time.date.timeIntervalSinceReferenceDate / 0.18) % frames.count
            let frame = blinking ? blink ?? frames[step] : frames[step]
            Art.image("wizard").interpolation(.none).resizable().frame(width: size * 11, height: size).offset(x: -size * CGFloat(frame))
                .frame(width: size, height: size, alignment: .leading).clipped()
        }
        .accessibilityHidden(true)
        .task(id: blink) {
            blinking = false
            guard blink != nil else { return }
            while (try? await Task.sleep(for: .seconds(.random(in: 2.5...6)))) != nil {
                blinking = true
                try? await Task.sleep(for: .milliseconds(150))
                blinking = false
            }
        }
    }
}
