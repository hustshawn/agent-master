import SwiftUI

enum AppAppearance: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    static var saved: Self {
        get { UserDefaults.standard.string(forKey: "appAppearance").flatMap(Self.init(rawValue:)) ?? .dark }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "appAppearance") }
    }

    var native: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var icon: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

struct AppearancePicker: View {
    @Binding var selection: AppAppearance

    var body: some View {
        Picker("Appearance", selection: $selection) {
            ForEach(AppAppearance.allCases, id: \.self) { mode in
                Label(mode.rawValue, systemImage: mode.icon).tag(mode)
            }
        }
    }
}
