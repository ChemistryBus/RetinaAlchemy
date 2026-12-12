import Foundation

// MARK: - 界面语言

enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system
    case zh
    case en

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.tr("跟随系统", "System")
        case .zh: return "中文"
        case .en: return "English"
        }
    }
}

// MARK: - 轻量双语（讲人话：不搞 .strings 文件，直接中英成对写字符串）

enum L10n {
    /// 当前界面语言（由设置控制；system 表示跟随 macOS 偏好）
    static var language: AppLanguage = .system

    static var systemPrefersChinese: Bool {
        Locale.preferredLanguages.first?.hasPrefix("zh") ?? true
    }

    static var isChinese: Bool {
        switch language {
        case .system: return systemPrefersChinese
        case .zh: return true
        case .en: return false
        }
    }

    /// 成对取词：tr("中文", "English")
    static func tr(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }
}
