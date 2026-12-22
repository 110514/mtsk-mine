import XCTest
@testable import mtsk

final class SiteManagerSourceCollectionTests: XCTestCase {
    private func makeSummary(
        alias: String,
        name: String? = nil,
        group: String? = nil,
        sourceType: String = "text",
        weight: Int = 0
    ) -> SourceSummary {
        let action = SourceAction(
            actionID: "searchBook", parserID: "Legado", host: nil, httpHeaders: nil, validConfig: nil,
            responseFormatType: "json", responseDecryptType: nil, jsParser: nil, requestInfo: "",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: nil
        )
        let normalizedAction = NormalizedSourceAction(
            actionID: "searchBook", parserID: "Legado", host: "", httpHeaders: [:], validConfig: nil,
            responseFormatType: "json", responseDecryptType: nil, jsParser: nil, requestInfo: "",
            list: nil, bookName: nil, title: nil, detailUrl: nil, url: nil, author: nil, cover: nil,
            desc: nil, cat: nil, status: nil, lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil,
            content: nil, nextPageUrl: nil, moreKeys: [:]
        )
        let resolvedName = name ?? alias
        let bookSource = BookSource(
            sourceName: resolvedName, sourceUrl: "https://example.com/" + alias, sourceGroup: group,
            sourceType: sourceType, enable: 1, weight: String(weight), miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: nil, searchBook: action, bookDetail: action,
            chapterList: action, chapterContent: action, bookWorld: nil, legadoSource: nil, loginUrl: nil
        )
        let normalized = NormalizedBookSource(
            alias: alias, sourceName: resolvedName, sourceUrl: "https://example.com/" + alias,
            sourceType: sourceType, isEnabled: true, weight: weight, miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: [:], searchBook: normalizedAction,
            bookDetail: normalizedAction, chapterList: normalizedAction,
            chapterContent: normalizedAction, bookWorld: [:], ruleEngine: "legado", legadoSource: nil
        )
        let stored = StoredSource(
            alias: alias, rawJSON: "{}", importedAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0), source: bookSource, normalized: normalized
        )
        return SourceSummary(stored)
    }

    func testGroupFilterSelectsOnlyMembersAndUngroupedSelectsRest() {
        let sources = [
            makeSummary(alias: "a", group: "🌙 小说,收藏"),
            makeSummary(alias: "b", group: "📚 漫画"),
            makeSummary(alias: "c", group: nil)
        ]
        let collection = SiteManagerSourceCollection(sources)

        let comics = collection.filtering(state: .all, group: .group("📚 漫画"), query: "")
        XCTAssertEqual(comics.map(\.alias), ["b"])

        let multi = collection.filtering(state: .all, group: .group("收藏"), query: "")
        XCTAssertEqual(multi.map(\.alias), ["a"])

        let ungrouped = collection.filtering(state: .all, group: .ungrouped, query: "")
        XCTAssertEqual(ungrouped.map(\.alias), ["c"])
    }

    func testGroupFilterCombinesWithStateAndQuery() {
        let sources = [
            makeSummary(alias: "a", name: "Alpha", group: "漫画"),
            makeSummary(alias: "b", name: "Beta", group: "漫画"),
            makeSummary(alias: "c", name: "Alpha2", group: "小说")
        ]
        let collection = SiteManagerSourceCollection(sources)

        let result = collection.filtering(
            state: .enabled, group: .group("漫画"), query: "alp"
        )
        XCTAssertEqual(result.map(\.alias), ["a"])
    }

    func testSectionModelsFollowsNovelComicAudioVideoOrder() {
        let sources = [
            makeSummary(alias: "v", sourceType: "video"),
            makeSummary(alias: "a", sourceType: "audio"),
            makeSummary(alias: "c", sourceType: "comic"),
            makeSummary(alias: "t", sourceType: "text"),
            makeSummary(alias: "top", sourceType: "text")
        ]
        let sections = SiteManagerSourceCollection(sources).sectionModels(pinnedTopIDs: ["top"])
        XCTAssertEqual(sections.map(\.title), ["TOP", "小说", "漫画", "音频", "视频"])
        XCTAssertEqual(sections.map { $0.sources.map(\.alias) }, [["top"], ["t"], ["c"], ["a"], ["v"]])
    }

    func testHighlightedImportsSortFirstInsideOwnSectionBelowPinned() {
        let sources = [
            makeSummary(alias: "pinned", sourceType: "text", weight: 1),
            makeSummary(alias: "oldHeavy", sourceType: "text", weight: 99),
            makeSummary(alias: "newImport", sourceType: "text", weight: 1),
            makeSummary(alias: "newComic", sourceType: "comic", weight: 1)
        ]
        let sections = SiteManagerSourceCollection(sources).sectionModels(
            pinnedTopIDs: ["pinned"],
            highlightedIDs: ["newImport", "newComic"]
        )
        XCTAssertEqual(sections[0].sources.map(\.alias), ["pinned"])
        XCTAssertEqual(sections[1].sources.map(\.alias), ["newImport", "oldHeavy"])
        XCTAssertEqual(sections[2].sources.map(\.alias), ["newComic"])
    }
}
