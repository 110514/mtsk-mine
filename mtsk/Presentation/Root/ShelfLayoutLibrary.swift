import Foundation

struct ShelfLayoutEntry: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var configuration: BookshelfRowCustomizationConfiguration

    init(id: UUID = UUID(), name: String, configuration: BookshelfRowCustomizationConfiguration) {
        self.id = id
        self.name = name
        self.configuration = configuration
    }

    enum CodingKeys: String, CodingKey {
        case id, name, configuration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        name = (try? container.decode(String.self, forKey: .name)) ?? ""
        configuration = (try? container.decode(BookshelfRowCustomizationConfiguration.self, forKey: .configuration))
            ?? BookshelfRowCustomizationConfiguration()
    }
}

/// 当前生效的样式和用户另存的个人样式放在同一份 JSON 里，备份时一起迁移。
struct ShelfLayoutLibrary: Codable, Equatable, Sendable {
    static let currentVersion = 2
    static let maxSavedCount = 20
    static let nameLimit = 30

    var version: Int
    var current: BookshelfRowCustomizationConfiguration
    var saved: [ShelfLayoutEntry]

    init() {
        version = Self.currentVersion
        current = BookshelfRowCustomizationConfiguration()
        saved = []
    }

    init(current: BookshelfRowCustomizationConfiguration, saved: [ShelfLayoutEntry] = []) {
        version = Self.currentVersion
        self.current = current
        self.saved = saved
        normalize()
    }

    enum CodingKeys: String, CodingKey {
        case version, current, saved
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? container.decode(Int.self, forKey: .version)) ?? Self.currentVersion
        current = (try? container.decode(BookshelfRowCustomizationConfiguration.self, forKey: .current))
            ?? BookshelfRowCustomizationConfiguration()
        let wrapped = (try? container.decode([LossyEntry].self, forKey: .saved)) ?? []
        saved = wrapped.compactMap(\.value)
        normalize()
    }

    private struct LossyEntry: Decodable {
        let value: ShelfLayoutEntry?

        init(from decoder: Decoder) throws {
            value = try? ShelfLayoutEntry(from: decoder)
        }
    }

    mutating func normalize() {
        version = Self.currentVersion
        current.normalize()
        saved = saved.map { entry in
            var next = entry
            next.configuration.normalize()
            next.name = Self.cleanedName(next.name)
            return next
        }
        if saved.count > Self.maxSavedCount { saved = Array(saved.prefix(Self.maxSavedCount)) }
    }

    /// 按是否包含新版的 `current` 分支选择解码或旧版迁移，避免旧 JSON 被当作默认新版吞掉。
    static func decode(from data: Data) -> ShelfLayoutLibrary? {
        guard let header = try? JSONDecoder().decode(FormatHeader.self, from: data) else { return nil }
        if header.hasCurrent, let library = try? JSONDecoder().decode(ShelfLayoutLibrary.self, from: data) {
            return library
        }
        return ShelfLegacyLayoutMigrator.migrate(data)
    }

    private struct FormatHeader: Decodable {
        let hasCurrent: Bool
        let version: Int?

        enum CodingKeys: String, CodingKey {
            case version, current
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try? container.decode(Int.self, forKey: .version)
            hasCurrent = container.contains(.current)
        }
    }

    static func cleanedName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "未命名样式") : String(trimmed.prefix(nameLimit))
    }
}

/// 兼容旧版「3 列 × 4 行槽位 + 四向吸附」配置：按原行列顺序折叠成行，保留启用字段和字体样式。
enum ShelfLegacyLayoutMigrator {
    private struct Slot: Decodable {
        var column: Int?
        var row: Int?
    }

    private struct Style: Decodable {
        var fontSize: Double?
        var fontName: String?
        var isBold: Bool?
        var weightDelta: Int?
        var isItalic: Bool?
    }

    private struct Field: Decodable {
        var field: String
        var isEnabled: Bool?
        var slot: Slot?
        var style: Style?
        var percentageFractionDigits: Int?
    }

    private struct WrappedField: Decodable {
        let value: Field?

        init(from decoder: Decoder) throws {
            value = try? Field(from: decoder)
        }
    }

    private struct Legacy: Decodable {
        var separator: String?
        var fields: [WrappedField]?

        enum CodingKeys: String, CodingKey {
            case separator, fields
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard container.contains(.fields) || container.contains(.separator) else {
                throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                                                        debugDescription: "Not a legacy shelf layout"))
            }
            separator = try? container.decode(String.self, forKey: .separator)
            fields = try? container.decode([WrappedField].self, forKey: .fields)
        }
    }

    static func migrate(_ data: Data) -> ShelfLayoutLibrary? {
        guard let legacy = try? JSONDecoder().decode(Legacy.self, from: data) else { return nil }
        var configuration = BookshelfRowCustomizationConfiguration()
        configuration.lines = []
        var grouped: [Int: [(column: Int, field: ShelfCustomField)]] = [:]
        if let separator = legacy.separator.flatMap(ShelfFieldSeparator.init(rawValue:)) {
            configuration.separator = separator
        }
        for wrapped in legacy.fields ?? [] {
            guard let field = wrapped.value, let kind = ShelfCustomField(rawValue: field.field),
                  field.isEnabled ?? true else { continue }
            let row = min(max(field.slot?.row ?? 0, 0), 3)
            let column = min(max(field.slot?.column ?? 0, 0), 2)
            grouped[row, default: []].append((column, kind))
            var style = configuration.style(for: kind)
            if let old = field.style {
                if let size = old.fontSize, size.isFinite {
                    style.fontSize = Int(min(max(size, Double(ShelfFieldStyle.fontSizeRange.lowerBound)),
                                             Double(ShelfFieldStyle.fontSizeRange.upperBound)).rounded())
                }
                if let name = old.fontName { style.fontName = name }
                if let bold = old.isBold { style.isBold = bold }
                if let weight = old.weightDelta { style.weightDelta = weight }
                if let italic = old.isItalic { style.isItalic = italic }
            }
            if kind == .percentage, let digits = field.percentageFractionDigits {
                style.percentageFractionDigits = min(max(digits, 0), 2)
            }
            configuration.setStyle(style, for: kind)
        }
        for row in grouped.keys.sorted() {
            let entries = grouped[row, default: []].sorted { $0.column < $1.column }.map(\.field)
            guard !entries.isEmpty else { continue }
            let trailing: ShelfCustomField? = entries.count > 1 ? entries.last : nil
            configuration.lines.append(ShelfLine(entries, trailing: trailing))
        }
        configuration.normalize()
        return ShelfLayoutLibrary(current: configuration)
    }
}
