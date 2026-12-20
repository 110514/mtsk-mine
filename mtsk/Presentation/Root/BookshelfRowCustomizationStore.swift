import Foundation
import Combine

@MainActor
final class BookshelfRowCustomizationStore: ObservableObject {
    static let shared = BookshelfRowCustomizationStore()
    nonisolated static let storageKey = "bs_shelfRowCustomization"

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
