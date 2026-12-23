import Foundation
import Testing
import LibArchiveKit
@testable import mtsk

@Suite("Local library archive and XBS related words")
struct LocalBookArchiveTests {
    @Test func crc32MatchesTheStandardCheckValue() {
        #expect(StreamingCRC32.checksum(Data("123456789".utf8)) == 0xCBF43926)
    }

    @Test func exportWritesAZipThatLibArchiveReadsBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = String(repeating: "a", count: 64)
        let bookDirectory = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: bookDirectory, withIntermediateDirectories: true)
        let original = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try original.write(to: bookDirectory.appendingPathComponent("original.txt"))
        try Data("cover".utf8).write(to: bookDirectory.appendingPathComponent("custom-cover-x.jpg"))
        var book = LocalBook(id: id, title: "改过的书名", author: "", format: .txt, chapters: [], navigation: [],
                             coverPath: nil, importedAt: Date(timeIntervalSince1970: 100))
        book.customCoverPath = "custom-cover-x.jpg"
        book.chapterIndex = 7
        book.txtChapterPattern = "^第.+章$"
        let missing = LocalBook(id: String(repeating: "b", count: 64), title: "原文件丢了", author: "", format: .epub,
                                chapters: [], navigation: [], coverPath: nil, importedAt: Date())

        let zip = try LocalBookArchive.export(books: [book, missing], root: root, to: root)
        let extracted = root.appendingPathComponent("extracted", isDirectory: true)
        try LibArchiveReader.shared.extractPublication(archivePath: zip.path, to: extracted,
                                                      maximumBytes: 100_000_000, maximumEntryBytes: 50_000_000, maximumEntries: 10)

        #expect(try Data(contentsOf: extracted.appendingPathComponent("books/\(id)/original.txt")) == original)
        #expect(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("books/\(id)/cover/custom-cover-x.jpg").path))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(LocalBookArchiveManifest.self,
                                          from: Data(contentsOf: extracted.appendingPathComponent("manifest.json")))
        #expect(manifest.books.map(\.id) == [id], "没有原文件的书不导出")
        #expect(manifest.books.first?.chapterIndex == 7)
        #expect(manifest.books.first?.txtChapterPattern == "^第.+章$")
    }

    @Test func extractionAcceptsDirectoryAliasesAndRejectsEscapes() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("archive-path-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let actual = base.appendingPathComponent("actual", isDirectory: true)
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
        let archive = base.appendingPathComponent("fixture.zip")
        var writer = try StoredZipWriter(url: archive)
        try writer.add(name: "manifest.json", data: Data("{}".utf8))
        try writer.finish()
        try LibArchiveReader.shared.extractPublication(archivePath: archive.path, to: alias)
        #expect(try Data(contentsOf: actual.appendingPathComponent("manifest.json")) == Data("{}".utf8))

        for name in ["../escaped.txt", "nested/../../escaped.txt", "../actual-sibling/escaped.txt", "/escaped.txt"] {
            let zip = base.appendingPathComponent("unsafe-\(UUID().uuidString).zip")
            var writer = try StoredZipWriter(url: zip)
            try writer.add(name: name, data: Data("must not escape".utf8))
            try writer.finish()
            #expect(throws: (any Error).self) {
                try LibArchiveReader.shared.extractPublication(archivePath: zip.path, to: alias)
            }
        }
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: actual.appendingPathComponent("linked"), withDestinationURL: outside)
        let linked = base.appendingPathComponent("linked.zip")
        var linkedWriter = try StoredZipWriter(url: linked)
        try linkedWriter.add(name: "linked/escaped.txt", data: Data("must not escape".utf8))
        try linkedWriter.finish()
        #expect(throws: (any Error).self) {
            try LibArchiveReader.shared.extractPublication(archivePath: linked.path, to: alias)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("escaped.txt").path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("escaped.txt").path))
    }

    @Test func relatedWordsAcceptStringsTitlesAndAListWrapper() {
        #expect(XBSKernelService.relatedWords(from: ["斗罗", " 斗破 ", "斗罗", ""]) == ["斗罗", "斗破"])
        #expect(XBSKernelService.relatedWords(from: ["list": [["title": "剑来"], ["title": "雪中"]]]) == ["剑来", "雪中"])
        #expect(XBSKernelService.relatedWords(from: nil).isEmpty)
    }

    @MainActor
    @Test func exportedLibraryRestoresTitleChapterRuleAndPosition() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-rt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let text = (1...6).map { "第\($0)章 标题\n" + String(repeating: "正文第\($0)章。", count: 40) }.joined(separator: "\n")
        let source = base.appendingPathComponent("原名.txt")
        try Data(text.utf8).write(to: source)

        let original = LocalBookLibrary(rootURL: base.appendingPathComponent("A", isDirectory: true))
        await original.load()
        try await original.importFile(source)
        let id = try #require(original.books.first?.id)
        try await original.edit(id: id, title: "改过的书名", coverData: nil, removeCustomCover: false)
        // 自定义目录规则会把章节重建到新的 catalog-<UUID> 目录：恢复后旧路径不存在。
        try await original.rebuildTXTChapters(id: id, pattern: "^第\\d章.*$")
        let originalPath = try #require(original.books.first?.chapters[3].path)
        await original.saveProgress(id: id, chapter: 3, progression: 0.5, resourcePath: originalPath, comicPageOffset: 0.37, refreshShelf: true)

        let zip = try LocalBookArchive.export(books: original.books, root: original.rootURL, to: base)

        let restoredLibrary = LocalBookLibrary(rootURL: base.appendingPathComponent("B", isDirectory: true))
        let result = try await LocalBookArchive.restore(from: zip, into: restoredLibrary)
        #expect(result == LocalBookArchiveRestoreResult(restored: 1, skippedExisting: 0, failed: []))
        let restored = try #require(restoredLibrary.books.first { $0.id == id })
        #expect(restored.title == "改过的书名")
        #expect(restored.chapterIndex == 3)
        #expect(restored.progression == 0.5)
        #expect(restored.comicPageOffset == 0.37)
        #expect(restored.txtChapterPattern == "^第\\d章.*$")
        let restoredPath = try #require(restored.lastResourcePath)
        #expect(restoredPath == restored.chapters[3].path)
        let directory = restoredLibrary.rootURL.appendingPathComponent(id, isDirectory: true)
        let contents = directory.appendingPathComponent("contents", isDirectory: true)
        #expect(try LocalBookNavigationTarget.resolve(restoredPath, book: restored, root: contents) == .chapter(3))
        let reader = LocalBookPublicationReader(book: restored, directoryURL: directory)
        let chapter = try await reader.chapter(at: 3)
        #expect(chapter.path == restoredPath)
        #expect(!chapter.text.isEmpty, "恢复后的阅读位置要指向新书库里可读取的正文章节")

        let again = try await LocalBookArchive.restore(from: zip, into: restoredLibrary)
        #expect(again.skippedExisting == 1, "已在书库里的书保留本地")
    }

    @MainActor
    @Test func legacyTXTBackupRestoresExactParagraphOffsetWithoutAutoResplit() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-legacy-txt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let body1 = String(repeating: "第一段常规叙述内容用于凑足有效章节字数。", count: 5)
        let marker = "第二段专属锚点句子用于核对恢复位置"
        let body2 = marker + String(repeating: "第二段后续内容。", count: 5)
        let body3 = String(repeating: "第三段收尾叙述内容用于凑足有效章节字数。", count: 5)
        let text = """
        【第1章 标题1】
        \(body1)

        【第2章 标题2】
        \(body2)

        【第3章 标题3】
        \(body3)
        """
        let source = base.appendingPathComponent("括号章节.txt")
        try Data(text.utf8).write(to: source)

        // 1. 模拟旧版普通导入（默认旧正则不识别【第1章】，全书单章，txtChapterPattern == nil）
        let legacyRoot = base.appendingPathComponent("Legacy", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyRoot, withIntermediateDirectories: true)
        let legacyLib = LocalBookLibrary(rootURL: legacyRoot)
        await legacyLib.load()
        try await legacyLib.importFile(source, forBackupRestore: true)
        let id = try #require(legacyLib.books.first?.id)
        let legacyBook = try #require(legacyLib.books.first)
        #expect(legacyBook.chapters.count == 1)
        #expect(legacyBook.txtChapterPattern == nil)

        let legacyDir = legacyRoot.appendingPathComponent(id, isDirectory: true)
        let legacyReader = LocalBookPublicationReader(book: legacyBook, directoryURL: legacyDir)
        let singleChapter = try await legacyReader.chapter(at: 0)
        let markerRange = (singleChapter.text as NSString).range(of: marker)
        #expect(markerRange.location != NSNotFound)
        let legacyProgression = Double(markerRange.location) / Double(max((singleChapter.text as NSString).length, 1))
        await legacyLib.saveProgress(
            id: id,
            chapter: 0,
            progression: legacyProgression,
            resourcePath: singleChapter.path,
            textOffset: markerRange.location,
            refreshShelf: true
        )
        let legacyZip = try LocalBookArchive.export(books: legacyLib.books, root: legacyRoot, to: base)

        let restoredLegacyLib = LocalBookLibrary(rootURL: base.appendingPathComponent("RestoredLegacy", isDirectory: true))
        let legacyResult = try await LocalBookArchive.restore(from: legacyZip, into: restoredLegacyLib)
        #expect(legacyResult == LocalBookArchiveRestoreResult(restored: 1, skippedExisting: 0, failed: []))
        let restoredLegacy = try #require(restoredLegacyLib.books.first { $0.id == id })
        #expect(restoredLegacy.chapters.count == 1)
        #expect(restoredLegacy.txtChapterPattern == nil)
        #expect(restoredLegacy.chapterIndex == 0)
        #expect(restoredLegacy.textOffset == markerRange.location)
        let restoredLegacyReader = LocalBookPublicationReader(
            book: restoredLegacy,
            directoryURL: restoredLegacyLib.rootURL.appendingPathComponent(id, isDirectory: true)
        )
        let restoredLegacyText = try await restoredLegacyReader.chapter(at: 0).text as NSString
        #expect(restoredLegacyText.substring(from: try #require(restoredLegacy.textOffset)).hasPrefix(marker))

        // 2. 新版自动分章导出（3 章，txtChapterPattern != nil）应恢复为 3 章并回到第 2 章原段落。
        let modernLib = LocalBookLibrary(rootURL: base.appendingPathComponent("Modern", isDirectory: true))
        await modernLib.load()
        try await modernLib.importFile(source)
        let modernBook = try #require(modernLib.books.first)
        #expect(modernBook.chapters.count == 3)
        #expect(modernBook.txtChapterPattern != nil)
        let modernDir = modernLib.rootURL.appendingPathComponent(id, isDirectory: true)
        let modernChapter = try await LocalBookPublicationReader(book: modernBook, directoryURL: modernDir).chapter(at: 1)
        let modernMarkerRange = (modernChapter.text as NSString).range(of: marker)
        #expect(modernMarkerRange.location != NSNotFound)
        await modernLib.saveProgress(
            id: id,
            chapter: 1,
            progression: Double(modernMarkerRange.location) / Double(max((modernChapter.text as NSString).length, 1)),
            resourcePath: modernChapter.path,
            textOffset: modernMarkerRange.location,
            refreshShelf: true
        )
        let modernZip = try LocalBookArchive.export(books: modernLib.books, root: modernLib.rootURL, to: base)

        let restoredModernLib = LocalBookLibrary(rootURL: base.appendingPathComponent("RestoredModern", isDirectory: true))
        let modernResult = try await LocalBookArchive.restore(from: modernZip, into: restoredModernLib)
        #expect(modernResult == LocalBookArchiveRestoreResult(restored: 1, skippedExisting: 0, failed: []))
        let restoredModern = try #require(restoredModernLib.books.first { $0.id == id })
        #expect(restoredModern.chapters.count == 3)
        #expect(restoredModern.chapterIndex == 1)
        #expect(restoredModern.textOffset == modernMarkerRange.location)
        let restoredModernText = try await LocalBookPublicationReader(
            book: restoredModern,
            directoryURL: restoredModernLib.rootURL.appendingPathComponent(id, isDirectory: true)
        ).chapter(at: 1).text as NSString
        #expect(restoredModernText.substring(from: try #require(restoredModern.textOffset)).hasPrefix(marker))
    }
}
