import Foundation

/// Online bookshelf access for a short-lived LAN session. Source credentials, URLs and rule context stay on the phone.
@MainActor
final class LANOnlineReading {
    struct Summary: Sendable {
        let bookID: String
        let title: String
        let author: String
        let chapterTitle: String
        let chapterIndex: Int
        let progression: Double
        let groupID: String?
        let totalChapters: Int
        let latestChapterTitle: String
    }

    struct Opened {
        let summary: Summary
        let chapters: [ChapterItem]
        let progress: ReadingProgressEntry
        let revision: String
    }

    private let cache: SQLiteCacheRepository
    private let progress: SQLiteProgressRepository
    private let fetchList: FetchChapterListUseCase
    private let fetchContent: FetchChapterContentUseCase
    private let filters = ContentProcessor()
    private let cleaner = ContentCleaner()

    init(container: DependencyContainer) {
        cache = container.cacheRepository
        progress = container.progressRepository
        fetchList = container.fetchChapterListUseCase
        fetchContent = container.fetchChapterContentUseCase
    }

    func summaries() async -> [Summary] {
        guard let entries = try? await progress.fetchBookshelfProgress(limit: 10_000) else { return [] }
        var result: [Summary] = []
        for snapshot in entries {
            let entry = snapshot.entry
            let index = max(entry.locator?.chapterIndex ?? 0, 0)
            let phase = entry.locator?.progressPercent ?? entry.offset
            let stored = try? await cache.fetchBookshelfCatalogSummary(bookID: entry.bookID)
            let total = max(snapshot.totalChapterNum, stored?.chapterCount ?? 0)
            let whole = total > 0 ? (Double(min(index, total - 1)) + min(max(phase, 0), 1)) / Double(total) : phase
            guard !entry.bookTitle.isEmpty, !ReadingDataHealth.sourceID(from: entry.bookID).isEmpty else { continue }
            result.append(Summary(bookID: entry.bookID, title: entry.bookTitle, author: entry.author,
                           chapterTitle: entry.chapterTitle, chapterIndex: index,
                           progression: whole.isFinite ? min(max(whole, 0), 1) : 0, groupID: snapshot.groupID,
                           totalChapters: total, latestChapterTitle: stored?.latestChapterTitle ?? ""))
        }
        return result
    }

    private static func revision(_ entry: ReadingProgressEntry) -> String {
        LANReadingContent.digest("\(entry.bookID)|\(entry.updatedAt.timeIntervalSince1970)|\(entry.chapterURL)|\(entry.offset)|\(entry.locator?.textOffset ?? -1)")
    }

    private func cachedCatalog(for summary: Summary) async throws -> ChapterListCacheEntry {
        let sourceID = ReadingDataHealth.sourceID(from: summary.bookID)
        if let stored = try? await cache.fetchBookshelfCatalogSummary(bookID: summary.bookID),
           let list = try? await cache.fetchChapterList(sourceID: sourceID, chapterListURL: stored.cacheChapterListURL),
           !list.chapters.isEmpty { return list }
        if let detail = ReadingDataHealth.detailURL(from: summary.bookID),
           let list = try? await cache.fetchChapterList(sourceID: sourceID, chapterListURL: detail),
           !list.chapters.isEmpty { return list }
        if let entry = try? await progress.fetch(bookID: summary.bookID),
           !entry.chapterURL.isEmpty,
           let list = try? await cache.fetchChapterListContaining(sourceID: sourceID, chapterURL: entry.chapterURL),
           !list.chapters.isEmpty { return list }
        throw LANReadingError.uncached
    }

    func open(_ summary: Summary, allowNetwork: Bool) async throws -> Opened {
        guard let entry = try await progress.fetch(bookID: summary.bookID) else { throw LANReadingError.missing }
        let sourceID = ReadingDataHealth.sourceID(from: summary.bookID)
        var chapters: [ChapterItem]
        do {
            chapters = try await cachedCatalog(for: summary).chapters
        } catch LANReadingError.uncached where allowNetwork {
            guard let url = ReadingDataHealth.detailURL(from: summary.bookID) else { throw LANReadingError.uncached }
            let (list, _) = try await fetchList.execute(sourceID: sourceID, chapterListURL: url)
            chapters = list
        }
        let visible = ReaderCatalogOrder.normalize(chapters).filter { !$0.isVolume && !$0.url.isEmpty && !$0.title.isEmpty }
        guard !visible.isEmpty else { throw LANReadingError.unavailable }
        return Opened(summary: summary, chapters: visible, progress: entry, revision: Self.revision(entry))
    }

    func content(for opened: Opened, index: Int, allowNetwork: Bool) async throws -> LANReadingContent {
        guard opened.chapters.indices.contains(index) else { throw LANReadingError.invalid }
        let chapter = opened.chapters[index]
        let sourceID = chapter.sourceID
        let bookURL = chapter.contentCacheBookURL(fallback: opened.summary.bookID)
        let raw: String
        if let entry = try await cache.fetch(sourceID: sourceID, chapterURL: chapter.url, bookURL: bookURL) {
            guard !entry.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LANReadingError.unavailable }
            let restored = filters.restoredSourceParagraphs(raw: entry.rawContent, cached: entry.cleanContent) ?? entry.cleanContent
            raw = ContentCleaner.displayTextWithoutImageMarkup(restored)
        } else if allowNetwork {
            let (model, _) = try await fetchContent.execute(sourceID: sourceID, chapterURL: chapter.url,
                chapterTitle: chapter.title, bookContext: ["bookUrl": opened.summary.bookID],
                validateReadability: true, prepareDisplayRichText: false)
            guard model.nextPageUrl == nil else { throw LANReadingError.unavailable }
            raw = model.readerDisplayableText
        } else {
            throw LANReadingError.uncached
        }
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LANReadingError.unavailable }
        // A web chapter is trusted plain text; never pass arbitrary source markup to its document.
        let text = cleaner.normalizeText(raw)
        guard !text.isEmpty, text.utf8.count <= 4 * 1024 * 1024 else { throw LANReadingError.unavailable }
        let scope = ReaderFilterBookScope(sourceID: sourceID, context: ["bookName": opened.summary.title, "author": opened.summary.author, "bookUrl": opened.summary.bookID])
        let filter = ReaderContentFilterSnapshot.shared.snapshot
        let result = filter.filter.forBook(scope).apply(to: text, mappingAnchors: [:])
        let identity = "online|\(sourceID)|\(chapter.url)|\(filter.revision)|\(opened.revision)"
        return LANReadingContent(projection: result, identity: identity, usesSourceCoordinates: false)
    }

    func currentRevision(bookID: String) async throws -> String {
        guard let entry = try await progress.fetch(bookID: bookID) else { throw LANReadingError.missing }
        return Self.revision(entry)
    }

    func save(opened: Opened, index: Int, nativeOffset: Int, chapterProgress: Double, expectedRevision: String) async throws -> String {
        guard opened.chapters.indices.contains(index), nativeOffset >= 0 else { throw LANReadingError.invalid }
        guard let existing = try await progress.fetch(bookID: opened.summary.bookID) else { throw LANReadingError.missing }
        guard Self.revision(existing) == expectedRevision else { throw LANReadingError.conflict }
        let chapter = opened.chapters[index]
        let phase = min(max(chapterProgress, 0), 1)
        let now = Date()
        let updatedAt = max(now, existing.updatedAt.addingTimeInterval(0.001))
        // Native locators store the phase inside this chapter; the shelf combines it with the chapter index.
        let locator = ReaderLocator(bookID: existing.bookID, sourceID: chapter.sourceID, chapterID: chapter.url,
            chapterURL: chapter.url, chapterTitle: chapter.title, chapterIndex: index, paragraphIndex: 0,
            textOffset: nativeOffset, scrollOffset: 0, pageIndex: 0, totalPages: 1, progressPercent: phase,
            fontSize: 0, lineHeight: 0, screenSize: .zero, readingMode: .verticalScroll, updatedAt: updatedAt)
        let entry = ReadingProgressEntry(bookID: existing.bookID, bookTitle: existing.bookTitle, author: existing.author,
            coverURL: existing.coverURL, coverLocalPath: existing.coverLocalPath, chapterURL: chapter.url,
            chapterTitle: chapter.title, offset: 0, createdAt: existing.createdAt,
            updatedAt: updatedAt, locator: locator, isInBookshelf: true)
        try await progress.save(entry)
        LastActualReadingStore.shared.record(bookID: entry.bookID, sourceID: chapter.sourceID, mediaKind: "text", isLocal: false, lastReadAt: entry.updatedAt)
        return Self.revision(entry)
    }
}
