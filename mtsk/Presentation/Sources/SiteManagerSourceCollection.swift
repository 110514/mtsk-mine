import Foundation

/// A list projection shares the source buffer and copies only integer offsets.
/// Each summary excludes rules; filters and sections additionally reuse the
/// same summary buffer rather than copying it for every projection.
struct SiteManagerSourceCollection: RandomAccessCollection {
    typealias Index = Int

    let sourceBuffer: [SourceSummary]
    private let sourceIndices: [Int]

    init(_ sources: [SourceSummary]) {
        sourceBuffer = sources
        sourceIndices = Array(sources.indices)
    }

    private init(sourceBuffer: [SourceSummary], sourceIndices: [Int]) {
        self.sourceBuffer = sourceBuffer
        self.sourceIndices = sourceIndices
    }

    var startIndex: Int { sourceIndices.startIndex }
    var endIndex: Int { sourceIndices.endIndex }

    subscript(position: Int) -> SourceSummary {
        sourceBuffer[sourceIndices[position]]
    }

    func filtering(
        state: SiteReplicaStateFilter,
        format: SiteReplicaFormatFilter = .all,
        group: SiteReplicaGroupFilter = .all,
        query: String
    ) -> Self {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state != .all || format != .all || group != .all || !trimmedQuery.isEmpty else { return self }
        let normalizedQuery = trimmedQuery.folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: .current
        )
        let indices = sourceIndices.filter { index in
            let source = sourceBuffer[index]
            switch state {
            case .all: break
            case .enabled: if !source.isEnabled { return false }
            case .disabled: if source.isEnabled { return false }
            }
            if let wanted = format.format, source.format != wanted { return false }
            switch group {
            case .all: break
            case .ungrouped: if !SourceGroupTags.parse(source.group).isEmpty { return false }
            case .group(let name): if !SourceGroupTags.parse(source.group).contains(name) { return false }
            }
            guard !normalizedQuery.isEmpty else { return true }
            return [source.name, source.sourceURL, source.alias].contains { value in
                value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .contains(normalizedQuery)
            }
        }
        return Self(sourceBuffer: sourceBuffer, sourceIndices: indices)
    }

    /// 分节：TOP（置顶）/ 小说 / 漫画 / 音频 / 视频。
    /// 本页新导入的书源排在自己所在分区第一项（置顶分区之外即「置顶下方」）；
    /// 其余仍按权重降序、名称升序。
    func sectionModels(
        pinnedTopIDs: Set<String>,
        highlightedIDs: Set<String> = []
    ) -> [SiteManagerSectionModel] {
        var groups = Array(repeating: [Int](), count: 5)
        for index in sourceIndices {
            let source = sourceBuffer[index]
            let group: Int
            if pinnedTopIDs.contains(source.id) {
                group = 0
            } else {
                switch SiteReplicaType(sourceTypeValue: source.sourceType) {
                case .text: group = 1
                case .comic: group = 2
                case .audio: group = 3
                case .video: group = 4
                }
            }
            groups[group].append(index)
        }
        let titles = SiteManagerSectionIndex.titles
        return groups.enumerated().map { group, indices in
            let sortedIndices = indices.sorted { lhs, rhs in
                let left = sourceBuffer[lhs]
                let right = sourceBuffer[rhs]
                let leftHighlighted = highlightedIDs.contains(left.id)
                let rightHighlighted = highlightedIDs.contains(right.id)
                if leftHighlighted != rightHighlighted {
                    return leftHighlighted
                }
                if left.weight != right.weight {
                    return left.weight > right.weight
                }
                return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
            }
            return SiteManagerSectionModel(
                title: titles[group],
                sources: Self(sourceBuffer: sourceBuffer, sourceIndices: sortedIndices)
            )
        }
    }
}

/// Body updates for typing, toasts or check progress reuse the same projection.
@MainActor
final class SiteManagerProjectionCache {
    struct Projection {
        let sources: SiteManagerSourceCollection
        let sections: [SiteManagerSectionModel]
    }
    private struct Key: Equatable {
        let owner: ObjectIdentifier
        let revision: Int
        let state: SiteReplicaStateFilter
        let format: SiteReplicaFormatFilter
        let group: SiteReplicaGroupFilter
        let query: String
        let pinned: Set<String>
        let newlyImported: Set<String>
    }
    private var key: Key?
    private var value: Projection?
    private struct FormatCountsKey: Equatable {
        let owner: ObjectIdentifier
        let revision: Int
        let state: SiteReplicaStateFilter
        let query: String
        let group: SiteReplicaGroupFilter
    }
    private var formatCountsKey: FormatCountsKey?
    private var formatCountsValue: [SourceFormat: Int] = [:]

    /// 与启用状态、搜索结果同一范围；不叠加格式本身，保留切换到其他格式的入口。
    func formatCounts(owner: ObjectIdentifier, revision: Int, sources: [SourceSummary],
                      state: SiteReplicaStateFilter = .all, query: String = "",
                      group: SiteReplicaGroupFilter = .all) -> [SourceFormat: Int] {
        let newKey = FormatCountsKey(owner: owner, revision: revision, state: state, query: query, group: group)
        if formatCountsKey == newKey { return formatCountsValue }
        var counts: [SourceFormat: Int] = [:]
        for source in SiteManagerSourceCollection(sources).filtering(state: state, group: group, query: query) {
            counts[source.format, default: 0] += 1
        }
        formatCountsKey = newKey
        formatCountsValue = counts
        return counts
    }

    func project(owner: ObjectIdentifier, revision: Int, sources: [SourceSummary],
                 state: SiteReplicaStateFilter, format: SiteReplicaFormatFilter = .all,
                 group: SiteReplicaGroupFilter = .all,
                 query: String, pinned: Set<String>,
                 newlyImported: Set<String> = []) -> Projection {
        let newKey = Key(owner: owner, revision: revision, state: state, format: format, group: group,
                         query: query, pinned: pinned, newlyImported: newlyImported)
        if key == newKey, let value { return value }
        let filtered = SiteManagerSourceCollection(sources).filtering(state: state, format: format, group: group, query: query)
        let projection = Projection(sources: filtered, sections: filtered.sectionModels(
            pinnedTopIDs: pinned,
            highlightedIDs: newlyImported.intersection(sources.map(\.id))
        ))
        key = newKey; value = projection
        return projection
    }
}
