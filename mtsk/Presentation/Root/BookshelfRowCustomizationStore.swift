import Foundation
import Combine

@MainActor
final class BookshelfRowCustomizationStore: ObservableObject {
    static let shared = BookshelfRowCustomizationStore()
    nonisolated static let storageKey = "bs_shelfRowCustomization"
    /// 编辑页实时草稿单独保存；书架仍只读取 `storageKey` 中已应用的样式。
    nonisolated static let draftStorageKey = "bs_shelfRowCustomization.draft"

    @Published private(set) var library: ShelfLayoutLibrary

    var configuration: BookshelfRowCustomizationConfiguration { library.current }

    private let defaults: UserDefaults
    private var defaultsObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.library = Self.load(from: defaults)
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reloadFromDefaultsIfNeeded()
            }
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    /// 备份恢复等外部写入会直接改 UserDefaults，这里同步回内存中的发布状态。
    private func reloadFromDefaultsIfNeeded() {
        let next = Self.load(from: defaults)
        guard next != library else { return }
        library = next
        // 已应用样式被外部恢复/导入替换后，旧草稿不再适用，避免下次进入编辑页时显示过期内容。
        defaults.removeObject(forKey: Self.draftStorageKey)
    }

    nonisolated static func loadDraft(from defaults: UserDefaults) -> ShelfLayoutLibrary? {
        guard let raw = defaults.string(forKey: draftStorageKey) else { return nil }
        return decode(raw)
    }

    /// 编辑页进入时恢复实时保存的当前编辑配置；个人样式库以已保存的 `library.saved` 为准。
    func editingLibrary() -> ShelfLayoutLibrary {
        var result = library
        if let draft = Self.loadDraft(from: defaults) {
            result.current = draft.current
        }
        return result
    }

    /// 编辑状态自动保存；只写当前编辑配置（草稿），不改变书架正在使用的 `library.current`。
    func saveDraft(_ value: ShelfLayoutLibrary) {
        var draft = value
        draft.saved = library.saved
        draft.normalize()
        guard let encoded = Self.encode(draft) else { return }
        if defaults.string(forKey: Self.draftStorageKey) != encoded {
            defaults.set(encoded, forKey: Self.draftStorageKey)
        }
    }

    /// 保存、重命名、复制或删除个人样式后立即写入已保存样式库并落盘，不等待「应用」；
    /// 书架使用的 `library.current` 保持不变。
    @discardableResult
    func persistSavedStyles(_ saved: [ShelfLayoutEntry]) -> Bool {
        var next = library
        next.saved = saved
        next.normalize()
        guard next != library else { return true }
        guard let encoded = Self.encode(next) else { return false }
        library = next
        defaults.set(encoded, forKey: Self.storageKey)
        return true
    }

    /// 应用当前编辑布局，同时保留已保存样式库中最新的个人样式列表，避免旧草稿快照覆盖刚保存的样式。
    @discardableResult
    func applyConfiguration(_ configuration: BookshelfRowCustomizationConfiguration) -> Bool {
        var next = library
        next.current = configuration
        next.normalize()
        guard let encoded = Self.encode(next) else { return false }
        if next != library { library = next }
        if defaults.string(forKey: Self.storageKey) != encoded {
            defaults.set(encoded, forKey: Self.storageKey)
        }
        saveDraft(next)
        return true
    }

    nonisolated static func decode(_ raw: String) -> ShelfLayoutLibrary? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return ShelfLayoutLibrary.decode(from: data)
    }

    /// 配置导入/备份恢复专用的严格校验，避免损坏记录被本地默认值兜底后覆盖原样式。
    nonisolated static func isValidImportRecord(_ raw: String) -> Bool {
        ShelfLayoutImportValidator.validate(raw)
    }

    nonisolated static func encode(_ library: ShelfLayoutLibrary) -> String? {
        var normalized = library
        normalized.normalize()
        guard let data = try? JSONEncoder().encode(normalized) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func load(from defaults: UserDefaults) -> ShelfLayoutLibrary {
        guard let raw = defaults.string(forKey: storageKey),
              let decoded = decode(raw) else {
            return ShelfLayoutLibrary()
        }
        return decoded
    }

    /// 写回书架和草稿中的个人样式。编码失败时不覆盖内存里的旧值。
    @discardableResult
    func replace(with next: ShelfLayoutLibrary) -> Bool {
        var normalized = next
        normalized.normalize()
        guard let encoded = Self.encode(normalized) else { return false }
        if normalized != library { library = normalized }
        // 即使内容等同于当前默认值，也在「应用」时落盘，并用新版格式替换旧备份字符串。
        if defaults.string(forKey: Self.storageKey) != encoded {
            defaults.set(encoded, forKey: Self.storageKey)
        }
        return true
    }

    @discardableResult
    func resetToDefault() -> Bool {
        replace(with: ShelfLayoutLibrary())
    }
}
