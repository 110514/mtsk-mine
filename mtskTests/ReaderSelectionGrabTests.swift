import Foundation
import SwiftUI
import Testing
import UIKit
@testable import mtsk

@Suite("Reader long-press word selection")
struct ReaderSelectionGrabTests {
    private static let bookmarkChapterText = """
    第一章 风起
    山雨欲来风满楼。他站在檐下，看檐水成线。
    檐水连成一道帘子。他退了一步，鞋底踩到青苔。
    院子尽头，有人推门进来，带着一身的雨气。
    那人没有说话，只把一把伞靠在门边。
    """

    @Test func bookmarkOnlyMarksTheExactPageItWasAddedOn() {
        let text = Self.bookmarkChapterText
        let anchor = BookmarkAnchorResolver.capture(in: text, utf16Offset: 30)
        let entry = ReaderBookmarkController.makeEntry(
            bookID: "book-1", bookTitle: "书", chapterURL: "https://example.com/c2",
            chapterTitle: "第二章", pageIndex: 3, anchor: anchor
        )
        let page = ReaderPageRange(location: 30, length: 20)          // 区间 [30, 50]
        let otherPage = ReaderPageRange(location: 50, length: 20)     // 区间 [50, 70]

        // 同一章的其他页没有书签，右上角必须是「添加书签」。
        #expect(ReaderBookmarkController.containsPage(entry, pageIndex: 0, pageRange: page))
        #expect(!ReaderBookmarkController.containsPage(entry, pageIndex: 1, pageRange: otherPage))
        #expect(!ReaderBookmarkController.containsPage(nil, pageIndex: 0, pageRange: page))
        #expect(ReaderBookmarkController.toggleAction(isCurrentPageBookmarked: true) == .remove)
        #expect(ReaderBookmarkController.toggleAction(isCurrentPageBookmarked: false) == .add)

        let bookmarks = [entry]
        #expect(ReaderBookmarkController.entry(
            in: bookmarks, chapterURL: "https://example.com/c2", pageIndex: 0, pageRange: page,
            currentChapterURL: "https://example.com/c2"
        ) != nil)
        #expect(ReaderBookmarkController.entry(
            in: bookmarks, chapterURL: "https://example.com/c2", pageIndex: 1, pageRange: otherPage,
            currentChapterURL: "https://example.com/c2"
        ) == nil)
        // 别的章节不继承本章的已收藏状态。
        #expect(ReaderBookmarkController.entry(
            in: bookmarks, chapterURL: "https://example.com/c3", pageIndex: 0, pageRange: page,
            currentChapterURL: "https://example.com/c3"
        ) == nil)
    }

    /// 核心验收：同一锚点在不同排版（不同分页）下都落在「内容相同」的那一页。
    @Test func bookmarkAnchorSurvivesRepagination() {
        let text = Self.bookmarkChapterText
        let length = (text as NSString).length
        let anchor = BookmarkAnchorResolver.capture(in: text, utf16Offset: 42)

        // 三种完全不同的分页方式：等分 3 页、等分 7 页、以及一页装下全章。
        let layouts: [[ReaderPageRange]] = [
            Self.evenPages(length, count: 3),
            Self.evenPages(length, count: 7),
            [ReaderPageRange(location: 0, length: length)]
        ]
        for pages in layouts {
            guard let offset = BookmarkAnchorResolver.resolve(anchor, in: text) else {
                Issue.record("锚点解析失败")
                return
            }
            let page = pages.firstIndex { offset >= $0.location && offset < $0.endLocation }
            #expect(page != nil, "锚点必须落在某一页里")
            guard let page else { continue }
            // 落在该页的内容与原锚点一致：说明定位到的是同一段文字，而不是某个页号。
            let restored = (text as NSString).substring(
                with: NSRange(location: offset, length: min(anchor.quote.utf16.count, length - offset))
            )
            #expect(restored == anchor.quote)
        }
    }

    @Test func bookmarkAnchorRelocatesAfterTextShift() {
        let text = Self.bookmarkChapterText
        let anchor = BookmarkAnchorResolver.capture(in: text, utf16Offset: 42)
        // 正文前插入了 3 个字符：偏移整体后移，精确偏移失效，靠引文 + 上下文找回。
        let shifted = "【序】" + text
        guard let resolved = BookmarkAnchorResolver.resolve(anchor, in: shifted) else {
            Issue.record("加入前缀后应能靠上下文重定位")
            return
        }
        let restored = (shifted as NSString).substring(
            with: NSRange(location: resolved, length: anchor.quote.utf16.count)
        )
        #expect(restored == anchor.quote)
        #expect(resolved == anchor.utf16Offset + 3)
    }

    @Test func bookmarkAnchorRejectsUnresolvedLegacyEntry() {
        // 迁移后的旧书签：只有页码，没有偏移，不能当成「已锚定」参与区间判定。
        let legacy = BookmarkEntry(
            bookID: "book-1", bookTitle: "书", chapterURL: "https://example.com/c1",
            chapterTitle: "第一章", pageIndex: 2, createdAt: Date(), updatedAt: Date()
        )
        #expect(!legacy.anchor.isResolved)
        #expect(BookmarkAnchorResolver.resolve(legacy.anchor, in: "任意正文") == nil)
        // 未锚定时退回页码判定：第 2 页命中，第 3 页不命中。
        let entry = ReaderBookmarkController.makeEntry(
            bookID: "book-1", bookTitle: "书", chapterURL: "https://example.com/c1",
            chapterTitle: "第一章", pageIndex: 2, anchor: .empty
        )
        #expect(ReaderBookmarkController.containsPage(entry, pageIndex: 2, pageRange: ReaderPageRange(location: 500, length: 10)))
        #expect(!ReaderBookmarkController.containsPage(entry, pageIndex: 3, pageRange: ReaderPageRange(location: 500, length: 10)))
    }

    @Test func bookmarkAnchorStaysOnGraphemeBoundary() {
        let text = "😀笑着走。" as NSString
        // 偏移 1 落在 emoji 的低位代理上，捕获时必须对齐到字素簇起点 0。
        let anchor = BookmarkAnchorResolver.capture(in: text as String, utf16Offset: 1)
        #expect(anchor.utf16Offset == 0)
        #expect(anchor.quote.hasPrefix("😀"))
    }

    @Test func bookmarkExistsAndRemoveAreScopedToPage() async throws {
        let db = Database(filename: "bookmarks-page-\(UUID().uuidString).sqlite")
        let repo = SQLiteBookmarkRepository(database: db)
        let text = Self.bookmarkChapterText
        let first = BookmarkAnchorResolver.capture(in: text, utf16Offset: 10)
        let second = BookmarkAnchorResolver.capture(in: text, utf16Offset: 80)
        try await repo.save(ReaderBookmarkController.makeEntry(
            bookID: "book-1", bookTitle: "书", chapterURL: "https://example.com/c1",
            chapterTitle: "第一章", pageIndex: 1, anchor: first
        ))
        // 同章另一页再存一条：内容坐标不同，两条必须并存。
        try await repo.save(ReaderBookmarkController.makeEntry(
            bookID: "book-1", bookTitle: "书", chapterURL: "https://example.com/c1",
            chapterTitle: "第一章", pageIndex: 4, anchor: second
        ))
        #expect(try await repo.fetch(bookID: "book-1").count == 2)

        // 删除别的页不该动这两条书签。
        try await repo.remove(bookID: "book-1", chapterURL: "https://example.com/c1", pageIndex: 2)
        #expect(try await repo.fetch(bookID: "book-1").count == 2)

        // 按偏移精确删除：只删第一条。
        try await repo.remove(bookID: "book-1", chapterURL: "https://example.com/c1", utf16Offset: first.utf16Offset)
        let remaining = try await repo.fetch(bookID: "book-1")
        #expect(remaining.count == 1)
        #expect(remaining.first?.anchor.utf16Offset == second.utf16Offset)
    }

    private static func evenPages(_ length: Int, count: Int) -> [ReaderPageRange] {
        guard count > 0, length > 0 else { return [.empty] }
        let size = max(length / count, 1)
        var pages: [ReaderPageRange] = []
        var start = 0
        while start < length, pages.count < count {
            let end = pages.count == count - 1 ? length : min(start + size, length)
            pages.append(ReaderPageRange(location: start, length: end - start))
            start = end
        }
        return pages
    }

    private func substring(_ range: NSRange, _ text: String) -> String {
        (text as NSString).substring(with: range)
    }

    @Test func wordRangeSelectsMoreThanOneCharacterInChinese() {
        let text = "他缓缓抬起头来，望向远处的山峦。" as NSString
        let range = ReaderSelectionGrab.wordRange(at: 1, in: text)
        #expect(range.location <= 1)
        #expect(NSMaxRange(range) > 1, "选中应覆盖到按下的字之后，而不是只选一个字")
        #expect(NSMaxRange(range) <= text.length)
    }

    @Test func wordRangeOnWhitespaceSnapsToNeighbouringWord() {
        let text = "第五章\n\n  山雨欲来风满楼" as NSString
        let newlineIndex = text.range(of: "\n").location
        let range = ReaderSelectionGrab.wordRange(at: newlineIndex, in: text)
        #expect(range.length > 0)
        #expect(!substring(range, text as String).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func wordRangeClampsOutOfBoundsIndices() {
        let text = "正文内容" as NSString
        #expect(ReaderSelectionGrab.wordRange(at: -5, in: text).length > 0)
        #expect(ReaderSelectionGrab.wordRange(at: 999, in: text).length > 0)
        #expect(ReaderSelectionGrab.wordRange(at: 0, in: "" as NSString).length == 0)
    }

    @Test func dragRightKeepsAnchorStartAndExtends() {
        let text = "他缓缓抬起头来，望向远处。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 1, in: text)
        let unchanged = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: 1, text: text)
        #expect(unchanged == anchor, "手指还在锚点词内时选区不跳变")

        let extended = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: 9, text: text)
        #expect(extended.location == anchor.location, "向右拖动时起点固定在锚点词起点")
        #expect(NSMaxRange(extended) > NSMaxRange(anchor))
        #expect(NSMaxRange(extended) <= text.length)
    }

    @Test func dragLeftKeepsAnchorEndAndMovesStart() {
        let text = "他缓缓抬起头来，望向远处。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 5, in: text)
        let extended = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: 0, text: text)
        #expect(extended.location < anchor.location)
        #expect(NSMaxRange(extended) >= NSMaxRange(anchor) - 1)
    }

    @Test func dragRangeIgnoresNilHitAndClampsToTextBounds() {
        let text = "短短一句。" as NSString
        let anchor = NSRange(location: 0, length: 2)
        #expect(ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: nil, text: text) == anchor)

        let clamped = ReaderSelectionGrab.clamp(NSRange(location: 3, length: 999), in: text)
        #expect(clamped.location == 3)
        #expect(NSMaxRange(clamped) == text.length)

        #expect(ReaderSelectionGrab.clamp(NSRange(location: 0, length: 5), in: "" as NSString).length == 0)
    }

    @Test func dragRangeBoundariesStayInsideTextAndOffWhitespace() {
        let text = "张青衫缓缓抬起头，笑道：“原来如此。”" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 1, in: text)
        for hit in 0..<text.length {
            let range = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: hit, text: text)
            #expect(range.length > 0)
            #expect(range.location >= 0)
            #expect(NSMaxRange(range) <= text.length)
            let first = text.character(at: range.location)
            #expect(!CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(UInt32(first))!))
            #expect(!CharacterSet.punctuationCharacters.contains(UnicodeScalar(UInt32(first))!))
        }
    }

    @Test func contentCharacterClassifiesPunctuationAndWhitespace() {
        #expect(ReaderSelectionGrab.isContentCharacter(("中" as NSString).character(at: 0)))
        #expect(ReaderSelectionGrab.isContentCharacter(("a" as NSString).character(at: 0)))
        #expect(!ReaderSelectionGrab.isContentCharacter(("，" as NSString).character(at: 0)))
        #expect(!ReaderSelectionGrab.isContentCharacter((" " as NSString).character(at: 0)))
        #expect(!ReaderSelectionGrab.isContentCharacter(("\n" as NSString).character(at: 0)))
    }

    // MARK: - 代理对（扩展区汉字）

    /// `𠮷` 占两个 UTF-16 码元。两个代理码元都必须按完整字符判定为正文，
    /// 否则会跳过该字和左侧空格、吸附到左边的 `甲`。
    @Test func wordRangeCoversGraphemeAtBothSurrogateOffsets() {
        let text = "甲 𠮷 乙" as NSString
        // 甲=0，空格=1，𠮷=2..3，空格=4，乙=5
        let jiyi = text.range(of: "𠮷")
        #expect(jiyi.location == 2 && jiyi.length == 2, "测试前提：𠮷 位于偏移 2，占两个码元")

        for offset in [jiyi.location, jiyi.location + 1] {
            let glyph = ReaderSelectionGrab.glyphRange(at: offset, in: text)
            #expect(glyph == jiyi, "偏移 \(offset) 应归到 𠮷 的完整范围")
            #expect(ReaderSelectionGrab.isContentCharacter(glyph, in: text), "扩展区汉字应判定为正文")

            let range = ReaderSelectionGrab.wordRange(at: offset, in: text)
            #expect(NSLocationInRange(jiyi.location, range), "选区必须覆盖 𠮷")
            #expect(NSLocationInRange(jiyi.location + 1, range), "选区必须覆盖 𠮷 的第二个码元")
            #expect(range.location != 0, "不应吸附到左侧的 甲")
        }
    }

    /// 拖动时手指落在代理对中间，不能把选区掉回锚点词之外。
    @Test func dragRangeExtendsAcrossSupplementaryPlaneCharacter() {
        let text = "甲 𠮷 乙" as NSString
        let jiyi = text.range(of: "𠮷")
        let anchor = ReaderSelectionGrab.wordRange(at: 0, in: text)

        for offset in [jiyi.location, jiyi.location + 1] {
            let range = ReaderSelectionGrab.dragRange(wordRange: anchor, hitIndex: offset, text: text)
            #expect(NSLocationInRange(jiyi.location, range))
            #expect(NSLocationInRange(jiyi.location + 1, range))
            #expect(NSMaxRange(range) <= text.length)
        }
    }

    // MARK: - 覆盖层下拉关闭

    /// 手势被系统取消时不按松手判定：下拉 110 pt 后取消，目录必须仍在。
    @Test func panelDismissDragIgnoresCancelledGesture() {
        #expect(!PanelDismissDrag.shouldDismiss(
            translation: CGSize(width: 0, height: 110),
            predicted: CGSize(width: 0, height: 110),
            velocity: .zero,
            completed: false
        ), "取消的手势即便位移越过阈值也不能关闭")
        #expect(!PanelDismissDrag.shouldDismiss(
            translation: CGSize(width: 0, height: 110),
            predicted: CGSize(width: 0, height: 110),
            velocity: CGPoint(x: 0, y: 2000),
            completed: false
        ), "取消的手势即便带下甩速度也不能关闭")

        // 同样位移正常松手：关闭。
        #expect(PanelDismissDrag.shouldDismiss(
            translation: CGSize(width: 0, height: 110),
            predicted: CGSize(width: 0, height: 110),
            velocity: .zero,
            completed: true
        ))
    }

    @Test func panelDismissDragKeepsSmallDragOpenOnRelease() {
        #expect(!PanelDismissDrag.shouldDismiss(
            translation: CGSize(width: 0, height: 40),
            predicted: CGSize(width: 0, height: 40),
            velocity: CGPoint(x: 0, y: 100),
            completed: true
        ), "位移和速度都没到阈值时松手应回弹")
    }

    // MARK: - 手势状态机

    /// 拖动状态不能用「选区是否等于整段」推断：两词短段落拖到词尾时，选区恰好等于整段。
    /// 如果这时再拖回锚点附近，必须缩回锚点词，而不是卡在整段。
    @Test func draggingBackToAnchorAfterSelectingWholeParagraphShrinksToAnchorWord() {
        let text = "alpha beta" as NSString
        let anchorStart = ReaderSelectionGrab.wordRange(at: 0, in: text)
        let fullRange = NSRange(location: 0, length: text.length)
        var state = ReaderSelectionDragState(anchorWord: anchorStart)

        // 1. 长按后手指未动：仍在防抖窗口内，不产生选区。
        #expect(state.update(hitIndex: 0, translation: CGSize(width: 2, height: 1), text: text) == nil)

        // 2. 拖到词尾：越过阈值，选中整段。
        let toEnd = state.update(hitIndex: text.length - 1, translation: CGSize(width: 60, height: 0), text: text)
        #expect(toEnd == fullRange, "拖到词尾时应覆盖整段，这一步的选区恰好等于整段")

        // 3. 快速拖回锚点附近（位移回到阈值内）：不应被防抖拦下，选区必须缩回锚点词。
        let backToAnchor = state.update(hitIndex: 0, translation: CGSize(width: 2, height: 1), text: text)
        #expect(backToAnchor == anchorStart, "拖回锚点附近后选区应缩回锚点词，而不是卡在整段")
    }

    @Test func dragStateLatchesOnceThresholdIsCrossed() {
        let text = "他缓缓抬起头来。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 1, in: text)
        var state = ReaderSelectionDragState(anchorWord: anchor)

        #expect(!state.hasStartedDragging)
        #expect(state.update(hitIndex: 1, translation: .zero, text: text) == nil)
        #expect(!state.hasStartedDragging)

        _ = state.update(hitIndex: 1, translation: CGSize(width: 8, height: 0), text: text)
        #expect(state.hasStartedDragging, "越过阈值后应锁存")

        // 锁存后即使位移归零，也继续返回选区而不是回到防抖分支。
        #expect(state.update(hitIndex: 1, translation: .zero, text: text) == anchor)
    }

    @Test func dragStateIgnoresHitFailureBeforeThreshold() {
        let text = "短短一句。" as NSString
        let anchor = ReaderSelectionGrab.wordRange(at: 0, in: text)
        var state = ReaderSelectionDragState(anchorWord: anchor)
        #expect(state.update(hitIndex: nil, translation: CGSize(width: 1, height: 1), text: text) == nil)
        #expect(!state.hasStartedDragging, "未越过阈值前不应锁存")
    }
}
