import Foundation
import os

enum AppLanguage: String, CaseIterable {
    case system, english = "en", chinese = "zh-Hans"

    static let preferenceKey = "interfaceLanguage"
    private static let selection = OSAllocatedUnfairLock(initialState: AppLanguage.english)
    static var current: AppLanguage {
        get { selection.withLock { $0 } }
        set { selection.withLock { $0 = newValue } }
    }
    static func load() -> Self {
        Self(rawValue: UserDefaults.standard.string(forKey: preferenceKey) ?? "") ?? .system
    }

    private static let systemUsesChinese = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    private static let chineseBundle = Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj")
        .flatMap(Bundle.init(url:))

    static func text(_ key: String) -> String {
        let language = current
        guard language == .chinese || (language == .system && systemUsesChinese) else { return key }
        return chineseBundle?.localizedString(forKey: key, value: key, table: nil) ?? key
    }
}

func localized(_ key: String) -> String {
    AppLanguage.text(key)
}

func localized(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: AppLanguage.text(key), arguments: arguments)
}
