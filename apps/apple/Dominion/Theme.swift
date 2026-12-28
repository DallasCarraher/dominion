import CoreText
import ImageIO
import SwiftUI

// The colors, type and motion of the style guide. design/theme.css holds the same values for the web.
extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)
    }
    static let ground = Color(hex: 0x191919)
    static let card = Color(hex: 0x222222)
    static let raised = Color(hex: 0x343433)
    static let ink = Color(hex: 0xf2f1ec)
    static let muted = Color(hex: 0xb4b1a9)
    static let rule = Color(hex: 0x42423f)
    static let edge = Color(hex: 0x706e67)
    static let copper = Color(hex: 0xbd7652)
    static let rose = Color(hex: 0xd67a80)
    static let added = Color(hex: 0x26352b)
    static let deleted = Color(hex: 0x40292a)
}

enum Typeface: String, CaseIterable {
    case serif = "DominionLiterata-Regular", serifMedium = "DominionLiterata-Medium"
    case sans = "DominionGeist-Regular", sansMedium = "DominionGeist-Medium", sansBold = "DominionGeist-SemiBold"
    case mono = "DominionGeistMono-Regular"

    static func register() {
        for face in allCases {
            guard let url = Bundle.main.url(forResource: face.rawValue, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Font {
    // Scales with the reader's text size
    static func face(_ face: Typeface, _ size: CGFloat) -> Font { .custom(face.rawValue, size: size, relativeTo: .body) }
}

extension Animation {
    static let glide = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.22)
    static let message = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
    static let scene = Animation.timingCurve(0.65, 0, 0.2, 1, duration: 0.52)
}

enum Metric {
    static let card: CGFloat = 22, block: CGFloat = 14
    #if os(macOS)
    static let touch = false
    #else
    static let touch = true
    #endif
}

extension View {
    // Apple's Liquid Glass buttons. Copper marks the one that is your turn.
    @ViewBuilder func glass(primary: Bool = false) -> some View {
        if primary { buttonStyle(.glassProminent).tint(.copper) } else { buttonStyle(.glass) }
    }
    func glassInput() -> some View { glassEffect(.regular.interactive(), in: .capsule) }
}

// Drawings come straight from design/art, so every client shares one set
enum Art {
    private static var loaded: [String: CGImage] = [:]
    static func image(_ name: String) -> Image {
        if loaded[name] == nil, let url = Bundle.main.url(forResource: name, withExtension: "webp"), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            loaded[name] = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        return loaded[name].map { Image(decorative: $0, scale: 1) } ?? Image(systemName: "photo")
    }
}

// The flat plate he stands on, with hatching under his boots
struct Plate: View {
    let color: Color
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color))
            let top = size.height * 0.8, tall = size.height - top
            context.clip(to: Path(CGRect(x: 0, y: top, width: size.width, height: tall)))
            var lines = Path()
            for x in stride(from: 0, to: size.width + tall, by: 8.5) {
                lines.move(to: CGPoint(x: x, y: top)); lines.addLine(to: CGPoint(x: x - tall, y: size.height))
            }
            context.stroke(lines, with: .color(.ink.opacity(0.12)), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}
