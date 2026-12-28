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
    var plate: Color {
        switch self {
        case .waking, .working: Color(hex: 0x2d2c2a)
        case .asks: Color(hex: 0x4a352a)
        case .stuck, .lost: Color(hex: 0x45292c)
        case .done: Color(hex: 0x2f3a32)
        case .asleep: Color(hex: 0x1f1f1f)
        }
    }
    var art: String {
        switch self {
        case .waking: "wake"
        case .working: "walk"
        case .asks: "ask"
        case .stuck: "stuck"
        case .lost: "lost"
        case .done: "bow"
        case .asleep: "sleep"
        }
    }
}
