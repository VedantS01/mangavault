import SwiftUI

@main
struct MangaVaultApp: App {
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

enum Theme {
    static let bg = Color(hex: 0x0E1013)
    static let bg2 = Color(hex: 0x16191E)
    static let card = Color(hex: 0x1B1F26)
    static let line = Color(hex: 0x2A2F38)
    static let text = Color(hex: 0xE8EAED)
    static let muted = Color(hex: 0x9AA2AD)
    static let accent = Color(hex: 0x6EA8FE)
    static let good = Color(hex: 0x57C48A)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
