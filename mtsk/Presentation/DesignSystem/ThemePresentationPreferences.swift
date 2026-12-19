import CoreFoundation
import Foundation

/// 发现页首屏展示模式。
enum DiscoverDisplayMode: String, CaseIterable, Sendable, Equatable {
    case list
    case curated
}

/// 书架页头排序入口位置。
enum BookshelfHeaderSortPlacement: String, CaseIterable, Sendable, Equatable {
    case header
    case settingsOnly
}

/// 主题声明的默认展示配置（后续可接入主题包 V2）。
/// 仅作为用户选择「跟随主题」时的解析默认值；主题不得直接修改持久化偏好。
struct ThemePresentationDefaults: Equatable, Sendable {
    var discoverDisplayMode: DiscoverDisplayMode
    var showsBookshelfResumeCard: Bool
    var bookshelfSortPlacement: BookshelfHeaderSortPlacement

    static let classic = ThemePresentationDefaults(
        discoverDisplayMode: .list,
        showsBookshelfResumeCard: false,
        bookshelfSortPlacement: .settingsOnly
    )

    static let refined = ThemePresentationDefaults(
        discoverDisplayMode: .list,
        showsBookshelfResumeCard: false,
        bookshelfSortPlacement: .settingsOnly
    )

    static let dengxia = ThemePresentationDefaults(
        discoverDisplayMode: .curated,
        showsBookshelfResumeCard: true,
        bookshelfSortPlacement: .settingsOnly
    )

    static let yelan = ThemePresentationDefaults(
        discoverDisplayMode: .curated,
        showsBookshelfResumeCard: false,
        bookshelfSortPlacement: .settingsOnly
    )

    static func builtin(_ skin: AppSkin) -> ThemePresentationDefaults {
        skin == .classic ? .classic : .refined
    }

    static var active: ThemePresentationDefaults {
        AppTheme.current.presentationDefaults
    }
}

/// 发现页展示模式的用户偏好（三态：跟随主题 / 始终列表 / 始终精选）。
enum DiscoverDisplayModePreference: String, CaseIterable, Identifiable, Sendable {
    case followTheme = "followTheme"
    case list = "list"
    case curated = "curated"

    static let discoverModeStorageKey = "discover.displayMode"
    static let legacyBoolKey = "discover.prefersCurated"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followTheme: return String(localized: "跟随主题")
        case .list: return String(localized: "始终列表")
        case .curated: return String(localized: "始终精选")
        }
    }

    static func fromRaw(_ raw: String?) -> Self {
        raw.flatMap(Self.init(rawValue:)) ?? .followTheme
    }

    static func legacyBoolValue(in defaults: UserDefaults) -> Bool? {
        guard let raw = defaults.object(forKey: legacyBoolKey) else { return nil }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue
            }
            return nil
        }
        if let string = raw as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes":
                return true
            case "false", "0", "no":
                return false
            default:
                return nil
            }
        }
        return nil
    }

    static func stored(in defaults: UserDefaults = .standard) -> Self {
        if let raw = defaults.string(forKey: discoverModeStorageKey) {
            return fromRaw(raw)
        }
        if let legacy = legacyBoolValue(in: defaults) {
            return legacy ? .curated : .list
        }
        return .followTheme
    }

    func resolved(themeDefault: DiscoverDisplayMode) -> DiscoverDisplayMode {
        switch self {
        case .followTheme: return themeDefault
        case .list: return .list
        case .curated: return .curated
        }
    }

    static func resolved(
        in defaults: UserDefaults = .standard,
        themeDefault: DiscoverDisplayMode = ThemePresentationDefaults.active.discoverDisplayMode
    ) -> DiscoverDisplayMode {
        stored(in: defaults).resolved(themeDefault: themeDefault)
    }

    @discardableResult
    static func migrateLegacyIfNeeded(in defaults: UserDefaults = .standard) -> Bool {
        let hasCanonical = defaults.object(forKey: discoverModeStorageKey) != nil
        let hasLegacy = defaults.object(forKey: legacyBoolKey) != nil
        guard hasLegacy else { return false }

        if hasCanonical {
            defaults.removeObject(forKey: legacyBoolKey)
            return false
        }

        guard let legacy = legacyBoolValue(in: defaults) else { return false }
        let migrated: Self = legacy ? .curated : .list
        defaults.set(migrated.rawValue, forKey: discoverModeStorageKey)
        defaults.removeObject(forKey: legacyBoolKey)
        return true
    }
}

/// 书架顶部续读卡片的用户偏好（三态：跟随主题 / 始终显示 / 始终隐藏）。
enum BookshelfResumeCardPreference: String, CaseIterable, Identifiable, Sendable {
    case followTheme = "followTheme"
    case show = "show"
    case hide = "hide"

    static let resumeCardStorageKey = "bookshelf.resumeCardMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followTheme: return String(localized: "跟随主题")
        case .show: return String(localized: "始终显示")
        case .hide: return String(localized: "始终隐藏")
        }
    }

    static func fromRaw(_ raw: String?) -> Self {
        raw.flatMap(Self.init(rawValue:)) ?? .followTheme
    }

    static func stored(in defaults: UserDefaults = .standard) -> Self {
        fromRaw(defaults.string(forKey: resumeCardStorageKey))
    }

    func resolved(themeDefault: Bool) -> Bool {
        switch self {
        case .followTheme: return themeDefault
        case .show: return true
        case .hide: return false
        }
    }

    static func resolved(
        in defaults: UserDefaults = .standard,
        themeDefault: Bool = ThemePresentationDefaults.active.showsBookshelfResumeCard
    ) -> Bool {
        stored(in: defaults).resolved(themeDefault: themeDefault)
    }
}
