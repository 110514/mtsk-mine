import Foundation

enum ShelfCustomField: String, CaseIterable, Codable, Identifiable, Sendable {
    case title, author, percentage, readingPosition, latestChapter, unreadCount, updateStatus, bookType

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: return String(localized: "书名")
        case .author: return String(localized: "作者")
        case .percentage: return String(localized: "阅读进度")
        case .readingPosition: return String(localized: "读到章节")
        case .latestChapter: return String(localized: "最新章节")
        case .unreadCount: return String(localized: "未读章数")
        case .updateStatus: return String(localized: "更新状态")
        case .bookType: return String(localized: "书籍类型")
        }
    }

    var prefix: String? {
        switch self {
        case .readingPosition: return String(localized: "读到")
        case .latestChapter: return String(localized: "最新")
        default: return nil
        }
    }

    var defaultStyle: ShelfFieldStyle {
        switch self {
        case .title: return ShelfFieldStyle(fontSize: 17, isBold: true, color: .primary)
        case .percentage: return ShelfFieldStyle(fontSize: 14, isBold: true, color: .accent)
        case .unreadCount, .updateStatus: return ShelfFieldStyle(fontSize: 12, color: .accent)
        case .author, .readingPosition, .latestChapter: return ShelfFieldStyle(fontSize: 13)
        case .bookType: return ShelfFieldStyle(fontSize: 12)
        }
    }
}

enum ShelfFieldSeparator: String, CaseIterable, Codable, Sendable {
    case none, dot, space

    var title: String {
        switch self {
        case .none: return String(localized: "关闭")
        case .dot: return "·"
        case .space: return String(localized: "空格")
        }
    }
}

enum ShelfFieldColor: String, Codable, CaseIterable, Sendable {
    case primary, secondary, accent, custom

    var title: String {
        switch self {
        case .primary: return String(localized: "主文字")
        case .secondary: return String(localized: "次文字")
        case .accent: return String(localized: "主题色")
        case .custom: return String(localized: "自选")
        }
    }
}

/// 字段自选色的十六进制工具，模型与 UIKit/SwiftUI 两侧共用。
enum ShelfHexColor {
    static let fallback = "#C25B3A"

    static func normalized(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, text.allSatisfy({ $0.isHexDigit }) else { return nil }
        return "#" + text
    }

    static func rgb(_ raw: String) -> (red: Double, green: Double, blue: Double)? {
        guard let hex = normalized(raw) else { return nil }
        let digits = hex.dropFirst()
        guard let value = Int(digits, radix: 16) else { return nil }
        return (Double((value >> 16) & 0xFF) / 255,
                Double((value >> 8) & 0xFF) / 255,
                Double(value & 0xFF) / 255)
    }
}

struct ShelfFieldStyle: Codable, Equatable, Sendable {
    static let fontSizeRange = 10...36
    static let weightDeltaRange = -3...3

    var fontSize: Int
    var fontName: String
    var isBold: Bool
    /// 以 0 为基准的相对字重，不直接保存绝对字重数值。
    var weightDelta: Int
    var isItalic: Bool
    var color: ShelfFieldColor
    /// 仅在 `color == .custom` 时使用，统一保存为 #RRGGBB。
    var customColorHex: String
    var showsPrefix: Bool
    var percentageFractionDigits: Int

    init(fontSize: Int = 15, fontName: String = "", isBold: Bool = false,
         weightDelta: Int = 0, isItalic: Bool = false, color: ShelfFieldColor = .secondary,
         customColorHex: String = ShelfHexColor.fallback,
         showsPrefix: Bool = true, percentageFractionDigits: Int = 1) {
        self.fontSize = fontSize
        self.fontName = fontName
        self.isBold = isBold
        self.weightDelta = weightDelta
        self.isItalic = isItalic
        self.color = color
        self.customColorHex = customColorHex
        self.showsPrefix = showsPrefix
        self.percentageFractionDigits = percentageFractionDigits
    }

    /// `ReaderFontWeightResolver` 使用的相对字重：0 常规、2 半粗、3 加粗。
    var resolvedWeightValue: Double { Double((isBold ? 2 : 0) + weightDelta) }

    mutating func normalize() {
        fontSize = min(max(fontSize, Self.fontSizeRange.lowerBound), Self.fontSizeRange.upperBound)
        weightDelta = min(max(weightDelta, Self.weightDeltaRange.lowerBound), Self.weightDeltaRange.upperBound)
        fontName = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        customColorHex = ShelfHexColor.normalized(customColorHex) ?? ShelfHexColor.fallback
        percentageFractionDigits = min(max(percentageFractionDigits, 0), 2)
    }

    enum CodingKeys: String, CodingKey {
        case fontSize, fontName, isBold, weightDelta, isItalic, color, customColorHex, showsPrefix,
             percentageFractionDigits
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fontSize = (try? container.decode(Int.self, forKey: .fontSize)) ?? 15
        fontName = (try? container.decode(String.self, forKey: .fontName)) ?? ""
        isBold = (try? container.decode(Bool.self, forKey: .isBold)) ?? false
        weightDelta = (try? container.decode(Int.self, forKey: .weightDelta)) ?? 0
        isItalic = (try? container.decode(Bool.self, forKey: .isItalic)) ?? false
        color = (try? container.decode(ShelfFieldColor.self, forKey: .color)) ?? .secondary
        customColorHex = (try? container.decode(String.self, forKey: .customColorHex)) ?? ShelfHexColor.fallback
        showsPrefix = (try? container.decode(Bool.self, forKey: .showsPrefix)) ?? true
        percentageFractionDigits = (try? container.decode(Int.self, forKey: .percentageFractionDigits)) ?? 1
        normalize()
    }
}

/// 顺序就是显示顺序。最后一个字段可独立靠右；即使它是这一行唯一的字段，也会保留靠右标记。
struct ShelfLine: Codable, Equatable, Sendable {
    var fields: [ShelfCustomField]
    var trailing: ShelfCustomField?

    init(_ fields: [ShelfCustomField], trailing: ShelfCustomField? = nil) {
        self.fields = fields
        self.trailing = trailing
    }

    enum CodingKeys: String, CodingKey {
        case fields, trailing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = (try? container.decode([String].self, forKey: .fields)) ?? []
        fields = names.compactMap(ShelfCustomField.init(rawValue:))
        if let raw = try? container.decode(String.self, forKey: .trailing) {
            trailing = ShelfCustomField(rawValue: raw)
        } else {
            trailing = nil
        }
    }
}

enum ShelfLayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case compact, daily, updates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: return String(localized: "精简")
        case .daily: return String(localized: "日常")
        case .updates: return String(localized: "追更")
        }
    }

    var lines: [ShelfLine] {
        let headline = ShelfLine([.title, .percentage], trailing: .percentage)
        switch self {
        case .compact:
            return [ShelfLine([.title]),
                    ShelfLine([.readingPosition, .percentage], trailing: .percentage)]
        case .daily:
            return [headline, ShelfLine([.author, .readingPosition]), ShelfLine([.latestChapter])]
        case .updates:
            return [headline, ShelfLine([.author, .unreadCount], trailing: .unreadCount),
                    ShelfLine([.readingPosition]), ShelfLine([.latestChapter])]
        }
    }
}

struct BookshelfRowCustomizationConfiguration: Codable, Equatable, Sendable {
    static let spacingRange = 0...16

    var lines: [ShelfLine]
    var separator: ShelfFieldSeparator
    var lineSpacing: Int
    /// 固定按 `ShelfCustomField.allCases` 的顺序保存，隐藏字段后样式仍然保留。
    var styles: [ShelfFieldStyle]

    init() {
        lines = ShelfLayoutPreset.daily.lines
        separator = .dot
        lineSpacing = 3
        styles = ShelfCustomField.allCases.map(\.defaultStyle)
    }

    func style(for field: ShelfCustomField) -> ShelfFieldStyle {
        guard let index = ShelfCustomField.allCases.firstIndex(of: field),
              styles.indices.contains(index) else { return field.defaultStyle }
        return styles[index]
    }

    mutating func setStyle(_ style: ShelfFieldStyle, for field: ShelfCustomField) {
        guard let index = ShelfCustomField.allCases.firstIndex(of: field) else { return }
        var next = style
        next.normalize()
        var all = ShelfCustomField.allCases.map { self.style(for: $0) }
        all[index] = next
        styles = all
    }

    var unusedFields: [ShelfCustomField] {
        ShelfCustomField.allCases.filter { lineIndex(of: $0) == nil }
    }

    func lineIndex(of field: ShelfCustomField) -> Int? {
        lines.firstIndex { $0.fields.contains(field) }
    }

    mutating func normalize() {
        var seen = Set<ShelfCustomField>()
        for index in lines.indices {
            lines[index].fields = lines[index].fields.filter { seen.insert($0).inserted }
        }
        cleanLines()
        if lines.isEmpty { lines = [ShelfLine([.title])] }
        lineSpacing = min(max(lineSpacing, Self.spacingRange.lowerBound), Self.spacingRange.upperBound)
        let currentStyles = styles
        styles = ShelfCustomField.allCases.enumerated().map { index, field in
            var style = currentStyles.indices.contains(index) ? currentStyles[index] : field.defaultStyle
            style.normalize()
            return style
        }
    }

    private mutating func cleanLines() {
        lines.removeAll { $0.fields.isEmpty }
        for index in lines.indices where lines[index].fields.last != lines[index].trailing {
            lines[index].trailing = nil
        }
    }

    mutating func hide(_ field: ShelfCustomField) {
        guard let index = lineIndex(of: field),
              lines.count > 1 || lines[index].fields.count > 1 else { return }
        lines[index].fields.removeAll { $0 == field }
        cleanLines()
    }

    /// 目标行号始终按操作前的列表解释，移动完成后再收掉空行。
    mutating func place(_ field: ShelfCustomField, in target: Int, at position: Int? = nil) {
        guard (0...lines.count).contains(target) else { return }
        let source = lineIndex(of: field)
        let wasTrailing = source.map { lines[$0].trailing == field } ?? false
        if let source {
            lines[source].fields.removeAll { $0 == field }
            if wasTrailing { lines[source].trailing = nil }
        }
        if target == lines.count { lines.append(ShelfLine([])) }
        var line = lines[target]
        let end = line.fields.count
        let beforeTrailing = line.trailing == nil ? end : max(0, end - 1)
        let index = min(max(0, position ?? beforeTrailing), end)
        line.fields.insert(field, at: index)
        if index == end && wasTrailing { line.trailing = field }
        lines[target] = line
        cleanLines()
    }

    mutating func toggleTrailing(_ field: ShelfCustomField) {
        guard let index = lineIndex(of: field) else { return }
        if lines[index].trailing == field {
            lines[index].trailing = nil
        } else {
            lines[index].fields.removeAll { $0 == field }
            lines[index].fields.append(field)
            lines[index].trailing = field
        }
    }

    mutating func moveLine(from source: Int, to destination: Int) {
        guard lines.indices.contains(source), lines.indices.contains(destination), source != destination else { return }
        let line = lines.remove(at: source)
        lines.insert(line, at: destination)
    }

    mutating func split(_ field: ShelfCustomField) {
        guard let index = lineIndex(of: field), lines[index].fields.count > 1 else { return }
        lines[index].fields.removeAll { $0 == field }
        lines.insert(ShelfLine([field]), at: index + 1)
        cleanLines()
    }

    enum CodingKeys: String, CodingKey {
        case lines, separator, lineSpacing, styles
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lines = (try? container.decode([ShelfLine].self, forKey: .lines)) ?? ShelfLayoutPreset.daily.lines
        separator = (try? container.decode(ShelfFieldSeparator.self, forKey: .separator)) ?? .dot
        lineSpacing = (try? container.decode(Int.self, forKey: .lineSpacing)) ?? 3
        styles = (try? container.decode([ShelfFieldStyle].self, forKey: .styles)) ?? []
        normalize()
    }
}

struct ShelfCustomRowValues: Equatable, Sendable {
    var title: String
    var author = ""
    var readingPosition = ""
    var percentage: Double?
    var latestChapter = ""
    var unreadCount: Int?
    var updateStatus = ""
    var bookType = ""

    func text(for field: ShelfCustomField, style: ShelfFieldStyle) -> String {
        let raw: String
        switch field {
        case .title: raw = title
        case .author: raw = author
        case .readingPosition: raw = readingPosition
        case .percentage:
            return ShelfProgressTextFormatter.percentage(fraction: percentage,
                                                        digits: style.percentageFractionDigits)
        case .latestChapter: raw = latestChapter
        case .unreadCount:
            guard let unreadCount, unreadCount > 0 else { return "" }
            // 显式转成字符串再插值，避免本地化数字格式自动加入千位分隔符（如 2,000 章）。
            return String(localized: "\(String(unreadCount)) 章未读")
        case .updateStatus: raw = updateStatus
        case .bookType: raw = bookType
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if field == .author, text == "未知作者" || text == String(localized: "未知作者") { return "" }
        let hasReadingPrefix = field == .latestChapter
            && (ShelfCustomField.readingPosition.prefix.map(text.hasPrefix) ?? false)
        guard style.showsPrefix, let prefix = field.prefix, !text.hasPrefix(prefix),
              !hasReadingPrefix,
              text != String(localized: "未开始阅读"), text != String(localized: "继续阅读") else { return text }
        return "\(prefix) \(text)"
    }
}

enum ShelfProgressTextFormatter {
    static func percentage(fraction: Double?, digits: Int) -> String {
        guard let fraction, fraction.isFinite else { return "" }
        if fraction >= 1 { return String(localized: "已读完") }
        let text = String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"),
                          min(max(digits, 0), 2), max(0, fraction) * 100)
        return "\(text)%"
    }
}
