import Foundation
import XCTest
@testable import mtsk

/// Isolated database. A scripted runner captures the inputs to each stage.
/// The format fixtures also run the real importer, router and parsers offline.
final class SourceReadingWorkflowTests: XCTestCase {
    @MainActor
    private func withSource(payload: String? = nil, _ exercise: (DependencyContainer, StoredSource) async throws -> Void) async throws {
        let file = "source-workflow-\(UUID().uuidString).sqlite"
        let dir = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk")
        defer {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(file + suffix))
            }
        }
        let container = DependencyContainer(databaseFilename: file)
        let json = """
        [{"bookSourceName":"离线样例","bookSourceUrl":"https://workflow.example","enabled":true,
          "searchUrl":"https://workflow.example/search?q={{key}}",
          "ruleSearch":{"bookList":".item","name":"a@text","bookUrl":"a@href"},
          "enabledExplore":true,"exploreUrl":"推荐::https://workflow.example/list",
          "ruleExplore":{"bookList":".item","name":"a@text","bookUrl":"a@href"},
          "ruleToc":{"chapterList":".item","chapterName":"a@text","chapterUrl":"a@href"},
          "ruleContent":{"content":".body@text"}}]
        """
        do {
            _ = try await container.importSourcesUseCase.execute(rawJSON: payload ?? json)
            let sources = try await container.sourceRepository.fetchAll()
            try await exercise(container, XCTUnwrap(sources.first))
        } catch {
            await container.database.closeForAppReset()
            throw error
        }
        await container.database.closeForAppReset()
    }

    @MainActor
    private func debug(_ key: String, container: DependencyContainer, source: StoredSource,
                       runner: SourceActionRunning) async throws -> [String] {
        let socket = WorkflowSocket()
        let session = LegadoSourceDebugSession(connection: socket, repository: container.sourceRepository,
                                               workflow: .init(runner: runner), logger: nil)
        let payload = try JSONEncoder().encode(["key": key, "tag": source.alias])
        session.handle(String(decoding: payload, as: UTF8.self))
        await fulfillment(of: [socket.closed], timeout: 5)
        return socket.messages
    }

    @MainActor
    func testSameChapterAndVariablesAcrossCheckReplayDebugAndReader() async throws {
        try await withSource { container, source in
            let runner = WorkflowRunner()
            let repo = container.sourceRepository
            let result = try await SourceCheckService(sourceRepository: repo, workflow: .init(runner: runner),
                                                      options: .init(mode: .reading)).check(source: source)
            XCTAssertEqual(result.outcome, .success)
            let replay = try await ReplaySourceWorkflowUseCase(sourceRepository: repo, workflow: .init(runner: runner))
                .execute(sourceAlias: source.alias, keyword: "样例")
            XCTAssertNil(replay.diagnostics.firstFailureStage)
            let messages = try await debug("样例", container: container, source: source, runner: runner)
            XCTAssertTrue(messages.contains { $0.contains("调试完成") })
            let fetch = FetchChapterContentUseCase(environment: .current, sourceRepository: repo,
                cacheRepository: container.cacheRepository, runner: runner, contentCleaner: ContentCleaner())
            _ = try await fetch.execute(sourceID: source.alias, chapterURL: WorkflowRunner.first,
                nextChapterURL: WorkflowRunner.second, chapterTitle: "第一章",
                bookContext: ["bookUrl": WorkflowRunner.book, "chapterBaseUrl": WorkflowRunner.base,
                              "tocHtml": "目录数据"], chapterVariables: ["value": "42"], prepareDisplayRichText: false)
            let calls = await runner.calls
            XCTAssertEqual(calls.count, 4)
            for call in calls {
                XCTAssertEqual(call.url, "https://workflow.example/c/1?q=%20")
                XCTAssertEqual(call.next, "https://workflow.example/c/2?q=%20")
                XCTAssertEqual(call.pages, AppEnvironment.current.maxChapterPageCount)
                XCTAssertEqual(call.variables, ["value": "42"])
                XCTAssertEqual(call.book["chapterBaseUrl"], WorkflowRunner.base)
                XCTAssertEqual(call.book["bookUrl"], WorkflowRunner.book)
                XCTAssertEqual(call.book["tocHtml"], "目录数据")
            }
            let detailRequests = await runner.detailRequests
            XCTAssertEqual(detailRequests, Array(repeating: WorkflowRunner.request, count: 3))
        }
    }

    @MainActor
    func testNonemptyNavigationIsNotAChapter() async throws {
        try await withSource { container, source in
            let runner = WorkflowRunner(body: "下一页", toc: WorkflowRunner.toc)
            let repo = container.sourceRepository
            let check = try await SourceCheckService(sourceRepository: repo, workflow: .init(runner: runner),
                                                     options: .init(mode: .reading)).check(source: source)
            XCTAssertEqual(check.outcome, .fail)
            let replay = try await ReplaySourceWorkflowUseCase(sourceRepository: repo, workflow: .init(runner: runner))
                .execute(sourceAlias: source.alias, keyword: "样例")
            XCTAssertEqual(replay.diagnostics.firstFailureStage, "content")
            let messages = try await debug("--" + WorkflowRunner.first, container: container, source: source, runner: runner)
            XCTAssertFalse(messages.contains { $0.contains("调试完成") })
            let fetch = FetchChapterContentUseCase(environment: .current, sourceRepository: repo,
                cacheRepository: container.cacheRepository, runner: runner, contentCleaner: ContentCleaner())
            do {
                _ = try await fetch.execute(sourceID: source.alias, chapterURL: WorkflowRunner.first)
                XCTFail("导航文案不能进入正文缓存")
            } catch ReaderError.parserFailure { }
        }
    }

    @MainActor
    func testQuickStopsAtSearchAndFullAlsoRunsDiscovery() async throws {
        try await withSource { container, source in
            let runner = WorkflowRunner()
            let repo = container.sourceRepository
            let quick = try await SourceCheckService(sourceRepository: repo, workflow: .init(runner: runner),
                                                     options: .init(mode: .quick)).check(source: source)
            XCTAssertEqual(quick.outcome, .success)
            let count = await runner.calls.count
            XCTAssertEqual(count, 0)
            let full = try await SourceCheckService(sourceRepository: repo, workflow: .init(runner: runner)).check(source: source)
            XCTAssertEqual(full.outcome, .success)
            let calls = await runner.calls
            XCTAssertEqual(calls.count, 2)
        }
    }

    @MainActor
    func testCancellationNeverDisablesOrRewritesSource() async throws {
        try await withSource { container, source in
            let repo = container.sourceRepository
            let workflow = SourceReadingWorkflow(runner: WorkflowRunner(cancelSearch: true))
            let check = await SourceCheckService(sourceRepository: repo, workflow: workflow)
                .checkAndUpdate(source: source, autoDisable: true)
            XCTAssertEqual(check.outcome, .cancelled)
            XCTAssertNil(check.failureGroup)
            let stored = try await repo.fetchSource(alias: source.alias)
            XCTAssertEqual(stored?.source.sourceGroup, source.source.sourceGroup)
            XCTAssertEqual(stored?.source.enable, source.source.enable)
            do {
                _ = try await ReplaySourceWorkflowUseCase(sourceRepository: repo, workflow: workflow)
                    .execute(sourceAlias: source.alias, keyword: "样例")
                XCTFail("回放取消不应生成书源失效报告")
            } catch is CancellationError { }
        }
    }

    @MainActor
    func testAccessRestrictionsDoNotDisableSourcesOrPassAsContent() async throws {
        try await withSource { container, source in
            let repo = container.sourceRepository
            for (action, status) in [("search", 401), ("detail", 403), ("list", 429), ("content", 401)] {
                let workflow = SourceReadingWorkflow(runner: WorkflowRunner(restriction: (action, status)))
                let check = await SourceCheckService(sourceRepository: repo, workflow: workflow)
                    .checkAndUpdate(source: source, autoDisable: true)
                XCTAssertEqual(check.outcome, .blocked, action)
                let stages = ["search": "search", "detail": "search.detail", "list": "search.chapterList",
                              "content": "search.chapterContent"]
                XCTAssertEqual(check.stages.last?.stage, stages[action])
                XCTAssertEqual(check.stages.last?.outcome, .blocked)
                XCTAssertEqual(check.failureGroup, "访问受限")
                XCTAssertNotEqual(check.didAutoDisable, true)
                let replay = try await ReplaySourceWorkflowUseCase(sourceRepository: repo, workflow: workflow)
                    .execute(sourceAlias: source.alias, keyword: "样例")
                XCTAssertEqual(replay.diagnostics.firstFailureStage, action)
                XCTAssertEqual(replay.diagnostics.firstFailureCategory, .externalBlocked)
                XCTAssertEqual(replay.overallOutcome, .blocked)
                XCTAssertEqual(replay.diagnostics.firstFailureGroup, "访问受限")
                XCTAssertEqual(replay.diagnostics.blockedStages, [action])
                XCTAssertEqual(replay.diagnostics.failedStages, [action])
                let later = replay.stages.drop(while: { $0.stage != action }).dropFirst()
                XCTAssertTrue(later.allSatisfy { $0.outcome == .skipped && $0.failureGroup == nil })
            }
            let stored = try await repo.fetchSource(alias: source.alias)
            XCTAssertEqual(stored?.source.sourceGroup, source.source.sourceGroup)
            XCTAssertEqual(stored?.source.enable, source.source.enable)
        }
    }

    @MainActor
    func testVolumeOnlyCatalogStopsBeforeContent() async throws {
        try await withSource { container, source in
            let runner = WorkflowRunner(onlyVolume: true)
            let workflow = SourceReadingWorkflow(runner: runner)
            let checker = SourceCheckService(sourceRepository: container.sourceRepository,
                                             workflow: workflow, options: .init(mode: .reading))
            let check = try await checker.check(source: source)
            XCTAssertEqual(check.outcome, .fail)
            XCTAssertEqual(check.stages.last?.stage, "search.chapterList")
            let replay = try await ReplaySourceWorkflowUseCase(sourceRepository: container.sourceRepository, workflow: workflow)
                .execute(sourceAlias: source.alias, keyword: "样例")
            XCTAssertEqual(replay.diagnostics.firstFailureStage, "list")
            XCTAssertEqual(replay.diagnostics.failedStages, ["list"])
            XCTAssertEqual(replay.stages.last?.outcome, .skipped)
            let messages = try await debug("++" + WorkflowRunner.toc, container: container, source: source, runner: runner)
            XCTAssertTrue(messages.contains { $0.contains("目录为空") })
            let calls = await runner.calls
            XCTAssertTrue(calls.isEmpty)
        }
    }

    func testLegadoDiscoveryResolvesMenuOnceAndPreservesDirectRequests() {
        let request = "https://[2001:db8::1]/explore?filter=a::b"
        let menu = "热门::https://workflow.example/hot\n推荐::\(request)"
        XCTAssertEqual(LegadoSourceAdapter.parseExploreKinds(exploreURL: menu)?.last?.url, request)
        XCTAssertEqual(LegadoSourceActionRunner.resolvedLineStyleExploreURL(menu, category: "推荐"), request)
        for url in [request, "https://workflow.example/explore?filter=a::b", "/explore?filter=a::b",
                    "@js:'https://workflow.example/list?q=a::b'"] {
            XCTAssertNil(LegadoSourceAdapter.parseExploreKinds(exploreURL: url))
            XCTAssertEqual(LegadoSourceActionRunner.resolvedLineStyleExploreURL(url, category: "推荐"), url)
        }
    }

    @MainActor
    func testDebugUsesConfiguredDiscoveryKeyAndPreservesColonsInDirectURLs() async throws {
        try await withSource { container, source in
            let runner = WorkflowRunner()
            let action = try XCTUnwrap(source.normalized.bookWorld.first)
            let commands = ["推荐::https://workflow.example/list",
                            "++https://workflow.example/toc?id=a::b",
                            "--https://workflow.example/page?id=x::y"]
            for command in commands {
                let messages = try await debug(command, container: container, source: source, runner: runner)
                XCTAssertTrue(messages.contains { $0.contains("调试完成") }, command)
            }
            let discovery = await runner.discoveryKeys
            XCTAssertEqual(discovery, [action.key])
            let catalogs = await runner.catalogURLs
            XCTAssertEqual(catalogs.last, "https://workflow.example/toc?id=a::b")
            let calls = await runner.calls
            XCTAssertEqual(calls.last?.url, "https://workflow.example/page?id=x::y")
        }
    }

    @MainActor
    func testDebugCanStartAtDiscoveryDetailCatalogOrContent() async throws {
        try await withSource { container, source in
            let runner = WorkflowRunner()
            for key in ["推荐::https://workflow.example/list", WorkflowRunner.book,
                        "++" + WorkflowRunner.toc, "--" + WorkflowRunner.first] {
                let messages = try await debug(key, container: container, source: source, runner: runner)
                XCTAssertTrue(messages.contains { $0.contains("调试完成") }, key)
            }
            let calls = await runner.calls
            XCTAssertEqual(calls.count, 4)
            for call in calls.dropLast() {
                XCTAssertEqual(call.variables, ["value": "42"])
                XCTAssertEqual(call.next, "https://workflow.example/c/2?q=%20")
            }
            let direct = try XCTUnwrap(calls.last)
            XCTAssertTrue(direct.variables.isEmpty)
            XCTAssertNil(direct.next)
            XCTAssertEqual(direct.url, "https://workflow.example/c/1?q=%20")
        }
    }

    // Exercise the production importer, source router and actual engines with fixed local data.
    @MainActor
    private func verifySource(_ json: String, keyword: String, expected: String) async throws {
        try await withSource(payload: json) { container, source in
            let checker = SourceCheckService(sourceRepository: container.sourceRepository,
                workflow: .init(runner: container.jsSourceAwareRunner, cacheRepository: container.cacheRepository),
                defaultKeyword: keyword, options: .init(mode: .reading))
            let result = try await checker.check(source: source)
            XCTAssertEqual(result.outcome, .success, "\(result.stages)")
            let report = try await container.replaySourceWorkflowUseCase.execute(sourceAlias: source.alias, keyword: keyword)
            XCTAssertNil(report.diagnostics.firstFailureStage, "\(report.stages.compactMap(\.message))")
            let messages = try await debug(keyword, container: container, source: source, runner: container.jsSourceAwareRunner)
            XCTAssertTrue(messages.contains { $0.contains("调试完成") }, "\(messages.last ?? "")")

            let cached = try await container.cacheRepository.fetchAll(limit: 1)
            XCTAssertTrue(cached.isEmpty, "检测及调试不能预先写入阅读缓存")
            let (books, searchRun) = try await container.searchBooksUseCase.executeSingleSource(
                sourceID: source.alias, keyword: keyword)
            XCTAssertEqual(searchRun.runtimeEngine, report.stages.first?.report?.runtimeEngine)

            // Enter from the actual detail screen model. This exercises UI context
            // construction independently of the book context assembled by probes.
            let detail = BookDetailViewModel(
                item: try XCTUnwrap(books.first),
                searchBooksUseCase: container.searchBooksUseCase,
                fetchBookDetailUseCase: container.fetchBookDetailUseCase,
                fetchChapterListUseCase: container.fetchChapterListUseCase,
                fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                saveReadingProgressUseCase: container.saveReadingProgressUseCase,
                progressRepository: container.progressRepository,
                bookExtraRepository: container.bookExtraRepository,
                removeBookFromBookshelfUseCase: container.removeBookFromBookshelfUseCase,
                sourceRepository: container.sourceRepository,
                commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase
            )
            await detail.load()
            XCTAssertNotNil(detail.detail, detail.errorMessage ?? "")
            let opened = await detail.makeReaderViewModel()
            let reader = try XCTUnwrap(opened, detail.errorMessage ?? "")
            defer { reader.cancelReaderLoads() }
            await reader.load()
            let content = try XCTUnwrap(reader.content, reader.errorMessage ?? "")
            XCTAssertTrue(content.cleanContent.contains(expected))
            XCTAssertEqual(reader.currentChapter.url, report.stages.first { $0.stage == "list" }?.metrics?.firstURL)
            XCTAssertEqual(report.stages.last?.metrics?.contentLength,
                           content.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).count)
        }
    }

    #if DEBUG
    @MainActor
    func testNativeXBSFixture() async throws {
        try await verifySource(C15ReadingFlowFixture.sourceJSON, keyword: "C15", expected: "第一章正文")
    }
    #endif

    @MainActor
    func testStandaloneJSFixture() async throws {
        let script = """
        var config = {bookSourceUrl:"https://js-workflow.example", bookSourceName:"单文件样例", enabled:true};
        function search(key, page) {
          return [{name:"样例", author:"作者", bookUrl:"https://js-workflow.example/book"}];
        }
        function getBookInfo(book) {
          return {name:"样例", tocUrl:"https://js-workflow.example/contents"};
        }
        function getChapters(book) {
          return [{title:"第一章",url:"/chapters/1"}, {title:"第二章",url:"/chapters/2"}];
        }
        function getContent(chapter, book, nextChapterUrl) {
          if (!nextChapterUrl || nextChapterUrl.indexOf("/chapters/2") < 0) throw Error("missing next chapter");
          return "第一章正文 " + "夜色渐深，灯火在窗外依次亮起。".repeat(15);
        }
        """
        try await verifySource(script, keyword: "样例", expected: "第一章正文")
    }

    @MainActor
    func testLegadoJSONFixture() async throws {
        try await verifyJSONFixture(usingJavaScriptObjects: false)
    }

    @MainActor
    func testLegadoJavaScriptObjectFixture() async throws {
        try await verifyJSONFixture(usingJavaScriptObjects: true)
    }

    @MainActor
    private func verifyJSONFixture(usingJavaScriptObjects: Bool) async throws {
        func url(_ object: Any) throws -> String {
            "data:application/json;base64," + (try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).base64EncodedString()
        }
        let text = "第一章正文 " + String(repeating: "长街尽头，传来几声悠远的钟声。", count: 16)
        let chapter = try url(["body": text])
        let entry = ["title": "第一章", "link": chapter]
        let toc = usingJavaScriptObjects
            ? try url(["items": [["meta": entry]]])
            : try url(["items": [entry]])
        let detail = try url(["title": "样例", "toc": toc])
        let search = try url(["items": [["title": "样例", "link": detail]]])
        var rule: [String: Any] = [
            "bookSourceName": "离线阅读样例", "bookSourceUrl": "https://legado-workflow.example",
            "searchUrl": search, "enabled": true,
            "ruleSearch": ["bookList": "$.items", "name": "$.title", "bookUrl": "$.link"],
            "ruleBookInfo": ["name": "$.title", "tocUrl": "$.toc"],
            "ruleToc": ["chapterList": "$.items", "chapterName": "$.title", "chapterUrl": "$.link"],
            "ruleContent": ["content": "$.body"]
        ]
        if usingJavaScriptObjects {
            rule["ruleSearch"] = ["bookList": "@js:JSON.parse(result).items", "name": "$.title",
                                  "bookUrl": "@js:result.link"]
            // No fallback title/link keys. A chapter-scoped value produced
            // by the JS item rule must survive through the reader request.
            rule["ruleToc"] = [
                "chapterList": "@js:JSON.parse(result).items",
                "chapterName": "@js:java.put('fixtureTitle', result.meta.title); result.meta.title",
                "chapterUrl": "@json:$.meta.link"
            ]
            rule["ruleContent"] = [
                "content": "@js:java.get('fixtureTitle') == '第一章' ? java.getString('$.body', JSON.parse(result)) : ''"
            ]
        }
        let payload = try JSONSerialization.data(withJSONObject: [rule], options: [.sortedKeys])
        try await verifySource(String(decoding: payload, as: UTF8.self), keyword: "样例", expected: "第一章正文")
    }

}

private final class WorkflowSocket: LegadoWebSocketConnectionProtocol, @unchecked Sendable {
    let path: String? = "/bookSourceDebug"
    let isOpen = true
    let closed = XCTestExpectation(description: "debug closed")
    private let lock = NSLock()
    private var lines: [String] = []
    var messages: [String] { lock.withLock { lines } }
    func sendText(_ text: String) { lock.withLock { lines.append(text) } }
    func sendPing() {}
    func close(code: UInt16, reason: String) { closed.fulfill() }
}

private actor WorkflowRunner: SourceActionRunning, LegadoChapterRuleVariableCarrying {
    static let book = "https://workflow.example/book/1"
    static let request = book + #",{"method":"POST"}"#
    static let toc = "https://workflow.example/toc/1"
    static let base = "https://workflow.example/c/"
    static let first = base + "1?q=%2520"
    static let second = base + "2?q=%2520"
    struct Call {
        let url: String
        let next: String?
        let pages: Int
        let book: [String: String]
        let variables: [String: String]
    }
    private(set) var calls: [Call] = []
    private(set) var detailRequests: [String] = []
    private(set) var discoveryKeys: [String] = []
    private(set) var catalogURLs: [String] = []
    private let body: String
    private let tocURL: String?
    private let onlyVolume: Bool
    private let cancelSearch: Bool
    private let restriction: (String, Int)?

    init(body: String = String(repeating: "雨落在窗台上，远处传来了清脆的钟声。", count: 15), toc: String? = nil,
         onlyVolume: Bool = false, cancelSearch: Bool = false, restriction: (String, Int)? = nil) {
        self.onlyVolume = onlyVolume
        self.cancelSearch = cancelSearch
        self.restriction = restriction
        self.body = body
        self.tocURL = toc
    }

    private func report(_ action: String) -> SourceRunReport {
        var result = SourceRunReport(sourceID: "fixture", sourceName: "样例", actionID: action, success: true,
                        runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 0)
        if restriction?.0 == action { result.responseStatusCode = restriction?.1 }
        return result
    }
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        if cancelSearch { throw CancellationError() }
        let item = SearchBookItem(sourceID: source.alias, sourceName: source.sourceName, sourceType: "text",
            weight: 0, bookName: "样例", author: "作者", detailUrl: Self.book, detailRequestUrl: Self.request,
            url: nil, cover: nil, desc: nil, category: nil, status: nil, lastChapterTitle: nil, wordCount: "123")
        return ([item], report("search"))
    }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?,
                      extraFilters: [String: String], actionOverride: NormalizedSourceAction?,
                      pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        discoveryKeys.append(category)
        return try await runSearch(source: source, keyword: category, page: pageIndex)
    }
    func runBookDetail(source: NormalizedBookSource, inputURL: String,
                       book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        detailRequests.append(book["detailRequestUrl"] ?? "")
        return (BookDetailModel(sourceID: source.alias, sourceName: source.sourceName, title: "样例",
                chapterListUrl: tocURL, url: Self.book, tocHtml: "目录数据"), report("detail"))
    }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String],
                        runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        catalogURLs.append(inputURL)
        let items = [
            ChapterItem(sourceID: source.alias, title: "卷一", url: "", index: 0, isVolume: true),
            ChapterItem(sourceID: source.alias, title: "第一章", url: Self.first, baseUrl: Self.base,
                        bookUrl: Self.book, index: 1, ruleVariables: ["value": "42"]),
            ChapterItem(sourceID: source.alias, title: "第二章", url: Self.second, index: 2)
        ]
        return (onlyVolume ? Array(items.prefix(1)) : items, report("list"))
    }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?,
                           chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        throw ReaderError.storageFailure("未传入章节变量")
    }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?,
                           chapterTitle: String?, book: [String: String],
                           chapterVariables: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        calls.append(Call(url: inputURL, next: nextChapterURL, pages: maxPageCount, book: book, variables: chapterVariables))
        return (ChapterContentModel(sourceID: source.alias, title: chapterTitle, rawContent: body, cleanContent: body,
                                    nextPageUrl: nil, finalURL: inputURL), report("content"))
    }
    func runChapterReviews(source: NormalizedBookSource, chapterURL: String, title: String?,
                           nextChapterURL: String?) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw ReaderError.storageFailure("unexpected review")
    }
}
