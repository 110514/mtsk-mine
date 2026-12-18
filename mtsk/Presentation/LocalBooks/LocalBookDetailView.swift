import SwiftUI

/// 本地书详情入口：从 `LocalBookLibrary` 取数据，复用在线阅读书的详情页。
struct LocalBookDetailRoute: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var library: LocalBookLibrary
    let book: LocalBook
    let onOpenReader: (LocalBook, ChapterItem?) -> Void

    init(
        book: LocalBook,
        library: LocalBookLibrary,
        onOpenReader: @escaping (LocalBook, ChapterItem?) -> Void
    ) {
        self.book = book
        self.library = library
        self.onOpenReader = onOpenReader
    }

    var body: some View {
        LocalBookDetailHost(
            container: container,
            book: book,
            library: library,
            onOpenReader: onOpenReader
        )
    }
}

private struct LocalBookDetailHost: View {
    @StateObject private var viewModel: BookDetailViewModel
    @ObservedObject var library: LocalBookLibrary
    let onOpenReader: (LocalBook, ChapterItem?) -> Void

    init(
        container: DependencyContainer,
        book: LocalBook,
        library: LocalBookLibrary,
        onOpenReader: @escaping (LocalBook, ChapterItem?) -> Void
    ) {
        self.library = library
        self.onOpenReader = onOpenReader
        _viewModel = StateObject(wrappedValue: BookDetailViewModel(
            item: SearchBookItem.localBook(book),
            searchBooksUseCase: container.searchBooksUseCase,
            fetchBookDetailUseCase: container.fetchBookDetailUseCase,
            fetchChapterListUseCase: container.fetchChapterListUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            saveReadingProgressUseCase: container.saveReadingProgressUseCase,
            progressRepository: container.progressRepository,
            bookExtraRepository: container.bookExtraRepository,
            removeBookFromBookshelfUseCase: container.removeBookFromBookshelfUseCase,
            sourceRepository: container.sourceRepository,
            switchBookSourceUseCase: container.switchBookSourceUseCase,
            commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase,
            appLogger: container.logger,
            comicProgressRepository: container.comicReadingProgressRepository,
            localBook: book,
            localLibrary: library
        ))
    }

    var body: some View {
        BookDetailView(viewModel: viewModel, onOpenLocalReader: onOpenReader)
            .task {
                guard let book = viewModel.localBook, book.format == .pdf,
                      viewModel.chapterListViewModel?.chapters.isEmpty != false else { return }
                let pages = await Task.detached(priority: .userInitiated) {
                    LocalBookReaderView.pdfCatalog(for: book)
                }.value
                guard !Task.isCancelled else { return }
                viewModel.applyPDFCatalog(pages)
            }
            .onChangeCompat(of: library.books) { _ in
                Task { await viewModel.refreshReadingProgress() }
            }
    }
}

/// 本地书目录页：沿用在线阅读书的目录组件，点章节交给本地阅读器打开。
struct LocalBookChapterListView: View {
    let bookTitle: String
    let chapters: [ChapterItem]
    let catalogSnapshot: ChapterCatalogSnapshot
    let currentChapterURL: String?
    let onSelectChapter: (ChapterItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isReversed = false
    @State private var selectedSegment = 0
    @State private var searchText = ""

    init(
        bookTitle: String,
        chapters: [ChapterItem],
        catalogSnapshot: ChapterCatalogSnapshot,
        currentChapterURL: String?,
        onSelectChapter: @escaping (ChapterItem) -> Void
    ) {
        self.bookTitle = bookTitle
        self.chapters = chapters
        self.catalogSnapshot = catalogSnapshot
        self.currentChapterURL = currentChapterURL
        self.onSelectChapter = onSelectChapter
    }

    private var currentChapterID: String? {
        guard let currentChapterURL else { return nil }
        return chapters.first(where: { $0.url == currentChapterURL })?.id
    }

    var body: some View {
        CatalogPageView(
            bookTitle: bookTitle,
            chapters: chapters,
            currentChapterID: currentChapterID,
            cachedChapterIDs: [],
            bookmarks: [],
            showsBookmarks: false,
            isLoading: false,
            errorMessage: nil,
            continuationTitle: nil,
            isReversed: $isReversed,
            selectedSegment: $selectedSegment,
            searchText: $searchText,
            onClose: { dismiss() },
            onSelectChapter: onSelectChapter,
            onSelectBookmark: { _ in },
            onRefresh: nil,
            onSwitchSource: nil,
            catalogSnapshot: catalogSnapshot,
            accent: XiangseStyle.accent
        )
    }
}
