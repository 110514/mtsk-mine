import Foundation
import Testing
@testable import mtsk

@Suite("Book detail snapshot cache")
struct BookDetailSnapshotCacheTests {
    private func makeDetail(desc: String = "简介") -> BookDetailModel {
        BookDetailModel(
            sourceID: "s1",
            sourceName: "书源",
            title: "书名",
            bookName: "书名",
            author: "作者",
            cover: "https://example.com/cover.jpg",
            desc: desc,
            category: "玄幻",
            status: "连载",
            lastChapterTitle: "第10章",
            updateTime: "2024-01-01",
            chapterListUrl: "https://example.com/toc",
            url: "https://example.com/book",
            infoHtml: "<html>detail</html>",
            tocHtml: "<html>toc</html>"
        )
    }

    @Test func snapshotDropsRawHTMLButKeepsDisplayFields() {
        let snapshot = makeDetail().displaySnapshot
        #expect(snapshot.title == "书名")
        #expect(snapshot.author == "作者")
        #expect(snapshot.desc == "简介")
        #expect(snapshot.category == "玄幻")
        #expect(snapshot.lastChapterTitle == "第10章")
        #expect(snapshot.chapterListUrl == "https://example.com/toc")
        #expect(snapshot.infoHtml == nil)
        #expect(snapshot.tocHtml == nil)
    }

    @Test func snapshotTruncatesOverlongIntroduction() {
        let long = String(repeating: "字", count: 25_000)
        #expect(makeDetail(desc: long).displaySnapshot.desc?.count == 20_000)
    }

    @Test func detailSnapshotRoundTripsAndPreservesOtherKeys() {
        var extra = BookExtraEntry(bookID: "book-1")
        #expect(extra.detailSnapshot == nil)

        extra.detailSnapshot = makeDetail().displaySnapshot
        #expect(extra.detailSnapshot?.title == "书名")
        #expect(extra.detailSnapshot?.desc == "简介")
        #expect(extra.detailSnapshot?.infoHtml == nil)

        // 同一个 extraJSON 列里的其他自定义字段必须保留。
        extra.fanjianMode = 1
        #expect(extra.detailSnapshot?.title == "书名")
        #expect(extra.fanjianMode == 1)

        extra.detailSnapshot = nil
        #expect(extra.detailSnapshot == nil)
        #expect(extra.fanjianMode == 1)
    }

    @Test func legacyExtraJSONWithoutSnapshotStaysReadable() {
        var extra = BookExtraEntry(bookID: "book-2")
        extra.fanjianMode = 2
        #expect(extra.detailSnapshot == nil)
        #expect(extra.fanjianMode == 2)
    }
}
