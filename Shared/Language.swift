import SwiftUI

/// Local to each device. Changing the labels keeps the room, queue, and audio session alive.
@Observable
final class AppLanguage {
    static let shared = AppLanguage()
    private static let key = "RoomtoneLanguage"
    var chinese: Bool {
        didSet { UserDefaults.standard.set(chinese ? "zh-Hant" : "en", forKey: Self.key) }
    }

    private init() {
        let preferred = UserDefaults.standard.string(forKey: Self.key) ?? Locale.preferredLanguages.first ?? "en"
        chinese = preferred.hasPrefix("zh")
    }
}

func tr(_ zh: String, _ en: String) -> String {
    AppLanguage.shared.chinese ? zh : en
}

/// Both choices stay recognizable even when the current language is unfamiliar.
struct LanguageSwitch: View {
    var body: some View {
        HStack(spacing: 0) {
            choice(true, "繁中")
            choice(false, "EN")
        }
        .padding(3)
        .background(.black.opacity(0.68), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
    }

    private func choice(_ chinese: Bool, _ title: String) -> some View {
        let selected = AppLanguage.shared.chinese == chinese
        return Button { AppLanguage.shared.chinese = chinese } label: {
            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(selected ? Color.black : Color.white)
                .frame(width: 46, height: 28)
                .background(selected ? Color(red: 1, green: 0.81, blue: 0.52) : .clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(chinese ? "繁體中文" : "English")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
