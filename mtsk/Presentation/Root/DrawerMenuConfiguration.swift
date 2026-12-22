import Foundation

// Side menu configuration for the bookshelf drawer.
//
// Shared rules live here: default groups/order/visibility, candidate items,
// required items, cross-group moving, normalization and migration.
// Theme drawers only render the resolved entries in their own visual style.

enum DrawerMenuSection: String, CaseIterable, Codable, Identifiable, Sendable {
    case shelves
    case tools
    case more

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shelves: return String(localized: "藏书")
        case .tools: return String(localized: "工具")
        case .more: return String(localized: "更多")
        }
    }
}

enum DrawerMenuEntryID {
    static let defaultShelf = "defaultShelf"
    static let manageGroups = "manageGroups"
    static let shelfCustomization = "shelfCustomization"
    static let readingHistory = "readingHistory"
    static let siteManager = "siteManager"
    static let rssSubscriptions = "rssSubscriptions"
    static let cloudBackup = "cloudBackup"
    static let readingStats = "readingStats"
    static let cacheManagement = "cacheManagement"
    static let themeManager = "themeManager"
    static let settings = "settings"
    static let about = "about"

    static let customGroupPrefix = "customShelf."

    static func customGroup(_ groupID: String) -> String {
        customGroupPrefix + groupID
    }

    static func customGroupID(from entryID: String) -> String? {
        guard entryID.hasPrefix(customGroupPrefix) else { return nil }
        let groupID = String(entryID.dropFirst(customGroupPrefix.count))
        return groupID.isEmpty ? nil : groupID
    }
}

/// Titles and SF Symbols used by the editor page. Drawer rows with counts keep
/// their own existing formatting helpers in `DrawerSidebar`.
enum DrawerMenuEntryMetadata {
    static func title(for entryID: String, customGroups: [BookshelfCustomGroup]) -> String {
        switch entryID {
        case DrawerMenuEntryID.defaultShelf: return String(localized: "默认书架")
        case DrawerMenuEntryID.manageGroups: return String(localized: "管理分组")
        case DrawerMenuEntryID.shelfCustomization: return String(localized: "书架自定义")
        case DrawerMenuEntryID.readingHistory: return String(localized: "阅读足迹")
        case DrawerMenuEntryID.siteManager: return String(localized: "书源管理")
        case DrawerMenuEntryID.rssSubscriptions: return String(localized: "RSS 订阅")
        case DrawerMenuEntryID.cloudBackup: return String(localized: "云备份")
        case DrawerMenuEntryID.readingStats: return String(localized: "阅读统计")
        case DrawerMenuEntryID.cacheManagement: return String(localized: "存储与缓存管理")
        case DrawerMenuEntryID.themeManager: return String(localized: "主题广场")
        case DrawerMenuEntryID.settings: return String(localized: "设置")
        case DrawerMenuEntryID.about: return String(localized: "关于我们")
        default:
            guard let groupID = DrawerMenuEntryID.customGroupID(from: entryID),
                  let group = customGroups.first(where: { $0.id == groupID }) else {
                return entryID
            }
            return group.name
        }
    }

    static func symbolName(for entryID: String) -> String {
        switch entryID {
        case DrawerMenuEntryID.defaultShelf: return "books.vertical"
        case DrawerMenuEntryID.manageGroups: return "folder.badge.plus"
        case DrawerMenuEntryID.shelfCustomization: return "textformat.size"
        case DrawerMenuEntryID.readingHistory: return "clock.arrow.circlepath"
        case DrawerMenuEntryID.siteManager: return "globe"
        case DrawerMenuEntryID.rssSubscriptions: return "dot.radiowaves.left.and.right"
        case DrawerMenuEntryID.cloudBackup: return "icloud"
        case DrawerMenuEntryID.readingStats: return "chart.bar"
        case DrawerMenuEntryID.cacheManagement: return "externaldrive.badge.timemachine"
        case DrawerMenuEntryID.themeManager: return "paintpalette"
        case DrawerMenuEntryID.settings: return "slider.horizontal.3"
        case DrawerMenuEntryID.about: return "info.circle"
        default:
            return DrawerMenuEntryID.customGroupID(from: entryID) != nil ? "folder" : "circle"
        }
    }
}

struct DrawerMenuEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    let id: String
    var isEnabled: Bool

    init(id: String, isEnabled: Bool = true) {
        self.id = id
        self.isEnabled = isEnabled
    }
}

/// Side menu preferences stored as JSON. Entries can live in any section;
/// section headers stay in fixed order (藏书 / 工具 / 更多).
struct DrawerMenuConfiguration: Codable, Equatable, Sendable {
    struct Section: Codable, Equatable, Identifiable, Sendable {
        let section: DrawerMenuSection
        var entries: [DrawerMenuEntry]

        var id: DrawerMenuSection { section }

        init(section: DrawerMenuSection, entries: [DrawerMenuEntry]) {
            self.section = section
            self.entries = entries
        }
    }

    enum FlatRow: Hashable, Sendable {
        case section(DrawerMenuSection)
        case entry(DrawerMenuEntry)
    }

    static let storageKey = "drawer.menu.configuration.v1"

    static let fixedEntryIDs: [String] = [
        DrawerMenuEntryID.defaultShelf,
        DrawerMenuEntryID.manageGroups,
        DrawerMenuEntryID.shelfCustomization,
        DrawerMenuEntryID.readingHistory,
        DrawerMenuEntryID.siteManager,
        DrawerMenuEntryID.rssSubscriptions,
        DrawerMenuEntryID.cloudBackup,
        DrawerMenuEntryID.readingStats,
        DrawerMenuEntryID.cacheManagement,
        DrawerMenuEntryID.themeManager,
        DrawerMenuEntryID.settings,
        DrawerMenuEntryID.about
    ]

    /// Confirmed candidates are hidden by default and can be enabled in the editor.
    static let candidateEntryIDs: Set<String> = [
        DrawerMenuEntryID.readingStats,
        DrawerMenuEntryID.cacheManagement,
        DrawerMenuEntryID.themeManager
    ]

    private(set) var sections: [Section]

    init(sections: [Section]) {
        self.sections = Self.normalized(sections)
    }

    // MARK: Defaults

    static var standard: DrawerMenuConfiguration {
        standard(customGroups: [])
    }

    static func standard(customGroups: [BookshelfCustomGroup]) -> DrawerMenuConfiguration {
        let shelfEntries = [DrawerMenuEntry(id: DrawerMenuEntryID.defaultShelf)]
            + customGroups.map { DrawerMenuEntry(id: DrawerMenuEntryID.customGroup($0.id), isEnabled: true) }
            + [
                DrawerMenuEntry(id: DrawerMenuEntryID.manageGroups),
                DrawerMenuEntry(id: DrawerMenuEntryID.shelfCustomization)
            ]
        let toolIDs = [
            DrawerMenuEntryID.readingHistory,
            DrawerMenuEntryID.siteManager,
            DrawerMenuEntryID.rssSubscriptions,
            DrawerMenuEntryID.cloudBackup,
            DrawerMenuEntryID.readingStats,
            DrawerMenuEntryID.cacheManagement,
            DrawerMenuEntryID.themeManager
        ]
        let toolEntries = toolIDs.map {
            DrawerMenuEntry(id: $0, isEnabled: defaultEnabled(for: $0))
        }
        let moreEntries = [
            DrawerMenuEntry(id: DrawerMenuEntryID.settings, isEnabled: true),
            DrawerMenuEntry(id: DrawerMenuEntryID.about, isEnabled: true)
        ]
        return DrawerMenuConfiguration(sections: [
            Section(section: .shelves, entries: shelfEntries),
            Section(section: .tools, entries: toolEntries),
            Section(section: .more, entries: moreEntries)
        ])
    }

    static func defaultSection(for entryID: String) -> DrawerMenuSection {
        switch entryID {
        case DrawerMenuEntryID.defaultShelf,
             DrawerMenuEntryID.manageGroups,
             DrawerMenuEntryID.shelfCustomization:
            return .shelves
        case DrawerMenuEntryID.readingHistory,
             DrawerMenuEntryID.siteManager,
             DrawerMenuEntryID.rssSubscriptions,
             DrawerMenuEntryID.cloudBackup,
             DrawerMenuEntryID.readingStats,
             DrawerMenuEntryID.cacheManagement,
             DrawerMenuEntryID.themeManager:
            return .tools
        case DrawerMenuEntryID.settings,
             DrawerMenuEntryID.about:
            return .more
        default:
            if DrawerMenuEntryID.customGroupID(from: entryID) != nil { return .shelves }
            return .more
        }
    }

    static func defaultEnabled(for entryID: String) -> Bool {
        if entryID == DrawerMenuEntryID.settings { return true }
        return !candidateEntryIDs.contains(entryID)
    }

    static func isKnownEntryID(_ entryID: String) -> Bool {
        fixedEntryIDs.contains(entryID) || DrawerMenuEntryID.customGroupID(from: entryID) != nil
    }

    // MARK: Persistence

    static func current(
        customGroups: [BookshelfCustomGroup] = [],
        defaults: UserDefaults = .standard
    ) -> DrawerMenuConfiguration {
        decoded(from: defaults.string(forKey: storageKey), customGroups: customGroups)
    }

    static func decoded(
        from jsonString: String?,
        customGroups: [BookshelfCustomGroup] = []
    ) -> DrawerMenuConfiguration {
        guard let jsonString,
              let data = jsonString.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DrawerMenuConfiguration.self, from: data) else {
            return standard(customGroups: customGroups)
        }
        return DrawerMenuConfiguration(sections: decoded.sections).resolved(customGroups: customGroups)
    }

    /// Used as a config-transfer validator so malformed JSON is rejected before writing defaults.
    static func isValidEncodedJSON(_ jsonString: String) -> Bool {
        guard let data = jsonString.data(using: .utf8) else { return false }
        return (try? JSONDecoder().decode(DrawerMenuConfiguration.self, from: data)) != nil
    }

    func encodedJSONString() -> String? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(to defaults: UserDefaults = .standard) {
        if let json = encodedJSONString() {
            defaults.set(json, forKey: Self.storageKey)
        }
    }

    // MARK: Normalization / custom groups

    private static func normalized(_ rawSections: [Section]) -> [Section] {
        var entriesBySection: [DrawerMenuSection: [DrawerMenuEntry]] = [:]
        var seen = Set<String>()

        for section in rawSections {
            for var entry in section.entries {
                guard isKnownEntryID(entry.id), !seen.contains(entry.id) else { continue }
                if entry.id == DrawerMenuEntryID.settings {
                    entry.isEnabled = true
                }
                seen.insert(entry.id)
                entriesBySection[section.section, default: []].append(entry)
            }
        }

        for entryID in fixedEntryIDs where !seen.contains(entryID) {
            let entry = DrawerMenuEntry(
                id: entryID,
                isEnabled: entryID == DrawerMenuEntryID.settings ? true : defaultEnabled(for: entryID)
            )
            entriesBySection[defaultSection(for: entryID), default: []].append(entry)
            seen.insert(entryID)
        }

        return DrawerMenuSection.allCases.map { section in
            Section(section: section, entries: entriesBySection[section] ?? [])
        }
    }

    /// Drops entries whose custom group no longer exists and appends newly created
    /// groups after the existing custom groups in 藏书.
    func resolved(customGroups: [BookshelfCustomGroup]) -> DrawerMenuConfiguration {
        var next = self
        let validGroupIDs = Set(customGroups.map(\.id))

        for sectionIndex in next.sections.indices {
            next.sections[sectionIndex].entries.removeAll { entry in
                guard let groupID = DrawerMenuEntryID.customGroupID(from: entry.id) else { return false }
                return !validGroupIDs.contains(groupID)
            }
        }

        let existingIDs = Set(next.sections.flatMap { $0.entries.map(\.id) })
        let missingEntries = customGroups.compactMap { group -> DrawerMenuEntry? in
            let entryID = DrawerMenuEntryID.customGroup(group.id)
            return existingIDs.contains(entryID) ? nil : DrawerMenuEntry(id: entryID, isEnabled: true)
        }

        if !missingEntries.isEmpty,
           let shelvesIndex = next.sections.firstIndex(where: { $0.section == .shelves }) {
            var entries = next.sections[shelvesIndex].entries
            var insertIndex = entries.firstIndex(where: { $0.id == DrawerMenuEntryID.defaultShelf }).map { $0 + 1 } ?? 0
            for (index, entry) in entries.enumerated() where DrawerMenuEntryID.customGroupID(from: entry.id) != nil {
                insertIndex = max(insertIndex, index + 1)
            }
            entries.insert(contentsOf: missingEntries, at: min(insertIndex, entries.count))
            next.sections[shelvesIndex].entries = entries
        }

        return DrawerMenuConfiguration(sections: next.sections)
    }

    // MARK: Queries / mutations

    var flatRows: [FlatRow] {
        sections.flatMap { section -> [FlatRow] in
            [.section(section.section)] + section.entries.map { .entry($0) }
        }
    }

    func entry(for entryID: String) -> DrawerMenuEntry? {
        for section in sections {
            if let entry = section.entries.first(where: { $0.id == entryID }) {
                return entry
            }
        }
        return nil
    }

    func isEnabled(_ entryID: String) -> Bool {
        entry(for: entryID)?.isEnabled ?? true
    }

    /// Returns false for unknown entries and for attempts to disable the required 设置 entry.
    @discardableResult
    mutating func setEnabled(_ enabled: Bool, forEntryID entryID: String) -> Bool {
        for sectionIndex in sections.indices {
            guard let entryIndex = sections[sectionIndex].entries.firstIndex(where: { $0.id == entryID }) else {
                continue
            }
            if entryID == DrawerMenuEntryID.settings && !enabled {
                return false
            }
            sections[sectionIndex].entries[entryIndex].isEnabled = enabled
            return true
        }
        return false
    }

    /// Moves rows using the flattened editor list (section captions are fixed rows).
    /// Section captions themselves cannot be moved; entries always stay under the
    /// closest preceding caption, and entries moved above the first caption belong
    /// to the first section.
    @discardableResult
    mutating func applyFlattenedMove(fromOffsets source: IndexSet, toOffset destination: Int) -> Bool {
        let original = flatRows
        let headerIndices = Set(original.indices.filter { index in
            if case .section = original[index] { return true }
            return false
        })
        guard !source.isEmpty, source.allSatisfy({ !headerIndices.contains($0) }) else { return false }

        let moved = Self.movingElements(original, fromOffsets: source, toOffset: destination)
        let headerOrder = moved.compactMap { row -> DrawerMenuSection? in
            if case .section(let section) = row { return section }
            return nil
        }
        guard headerOrder == DrawerMenuSection.allCases else { return false }

        var grouped: [DrawerMenuSection: [DrawerMenuEntry]] = [:]
        var currentSection = sections.first?.section ?? .shelves
        for row in moved {
            switch row {
            case .section(let section):
                currentSection = section
            case .entry(let entry):
                grouped[currentSection, default: []].append(entry)
            }
        }

        sections = Self.normalized(sections.map { section in
            Section(section: section.section, entries: grouped[section.section] ?? [])
        })
        return true
    }

    /// Same result as SwiftUI's `Array.move(fromOffsets:toOffset:)`, kept in
    /// Foundation so the model can be tested without importing SwiftUI.
    private static func movingElements<T>(
        _ array: [T],
        fromOffsets source: IndexSet,
        toOffset destination: Int
    ) -> [T] {
        let sorted = source.sorted()
        let moving = sorted.map { array[$0] }
        let removedBeforeDestination = sorted.filter { $0 < destination }.count
        var remaining = array
        for index in sorted.reversed() {
            remaining.remove(at: index)
        }
        let insertionIndex = max(0, min(remaining.count, destination - removedBeforeDestination))
        remaining.insert(contentsOf: moving, at: insertionIndex)
        return remaining
    }
}
