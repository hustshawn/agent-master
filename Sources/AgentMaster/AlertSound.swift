import AppKit
import UserNotifications

/// What plays when a turn ends or an agent rings the terminal bell, and with a "needs you" notification.
/// The raw value of a bundled sound is its file in Assets/Sounds, which `scripts/bundle.sh` copies into the .app.
enum AlertSound: String, CaseIterable {
    case marimba, glassBell = "glass-bell", electricPiano = "electric-piano", kalimba
    case waterDrop = "water-drop", softPad = "soft-pad", woodTap = "wood-tap"
    case system, none

    static let bundled = allCases.filter { $0 != .system && $0 != .none }

    static var saved: Self {
        get { UserDefaults.standard.string(forKey: "alertSound").flatMap(Self.init(rawValue:)) ?? .marimba }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "alertSound") }
    }

    var title: String {
        switch self {
        case .marimba: return "Marimba"
        case .glassBell: return "Glass Bell"
        case .electricPiano: return "Electric Piano"
        case .kalimba: return "Kalimba"
        case .waterDrop: return "Water Drop"
        case .softPad: return "Soft Pad"
        case .woodTap: return "Wood Tap"
        case .system: return "System Default"
        case .none: return "None"
        }
    }

    @MainActor private static var lastAlert = Date.distantPast

    /// Plays the saved sound. Some agents ring the bell as their turn ends, so the second of the two is dropped.
    @MainActor
    static func alert() {
        guard Date().timeIntervalSince(lastAlert) > 2 else { return }
        lastAlert = Date()
        saved.play()
    }

    /// Under `swift run` there is no bundle to load from, so the system beep plays instead.
    @MainActor
    func play() {
        guard self != .none else { return }
        guard self != .system, let sound = NSSound(named: rawValue) else { return NSSound.beep() }
        sound.stop()   // a sound still playing ignores play()
        sound.play()
    }

    var notificationSound: UNNotificationSound? {
        switch self {
        case .none: return nil
        case .system: return .default
        default: return UNNotificationSound(named: UNNotificationSoundName(rawValue + ".wav"))
        }
    }
}
