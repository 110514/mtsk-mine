import Foundation

/// 书签以「章 + 页」定位：同一条记录（章节 URL 唯一）里存的是用户加书签时的那一页。
/// 因此右上角按钮的亮灭、以及点下去是「添加」还是「删除」，都只能看当前这一页，
/// 不能只看本章有没有书签 —— 否则翻到同章其他页仍会显示「取消书签」。
enum ReaderBookmarkController {
    enum TapAction: Equatable {
        case add
        case remove
    }

    static func makeEntry(
        bookID: String,
        bookTitle: String,
        chapterURL: String,
        chapterTitle: String,
        pageIndex: Int
    ) -> BookmarkEntry {
        BookmarkEntry(
            bookID: bookID,
            bookTitle: bookTitle,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            pageIndex: pageIndex,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    /// 当前这一页是否已经加了书签。
    static func containsPage(_ entry: BookmarkEntry?, pageIndex: Int) -> Bool {
        guard let entry else { return false }
        return max(entry.pageIndex, 0) == max(pageIndex, 0)
    }

    /// 在本章书签记录里挑出与正在显示的章节、页码一致的那条；章节不同或页码不同都算「这一页没有书签」。
    ///
    /// - Parameters:
    ///   - chapterURL: 正在显示的章节 URL（`ReaderVisibleChapterContext.chapterURL`）。
    ///   - pageIndex: 正在显示的页码。
    ///   - currentChapterURL: 视图模型当前章节 URL。翻到相邻章预览时它可能还停在上一章，
    ///     这时不能用它的书签记录来判断。
    static func entry(
        in bookmarks: [BookmarkEntry],
        chapterURL: String,
        pageIndex: Int,
        currentChapterURL: String
    ) -> BookmarkEntry? {
        let key = normalizedChapterURLMatchText(chapterURL)
        guard !key.isEmpty else { return nil }
        let currentKey = normalizedChapterURLMatchText(currentChapterURL)
        // 显示的章节不是当前章节：视图模型的数据可能还是上一章的，按「这一页没有书签」处理，
        // 避免把上一章的已收藏状态显示到别的章节上。
        guard key == currentKey else { return nil }
        return bookmarks.first {
            normalizedChapterURLMatchText($0.chapterURL) == key && containsPage($0, pageIndex: pageIndex)
        }
    }

    static func toggleAction(isCurrentPageBookmarked: Bool) -> TapAction {
        isCurrentPageBookmarked ? .remove : .add
    }
}
