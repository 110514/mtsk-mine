import SwiftUI

/// 本地书详情入口：从 `LocalBookLibrary` 取数据，复用在线阅读书的详情页。
struct LocalBookDetailRoute: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var library: LocalBookLibrary
    let book: LocalBook
    var authorSearchFactory: ((String) -> AnyView)? = nil
    let onOpenReader: (LocalBook, ChapterItem?) -> Void

    init(
        book: LocalBook,
        library: LocalBookLibrary,
        authorSearchFactory: ((String) -> AnyView)? = nil,
        onOpenReader: @escaping (LocalBook, ChapterItem?) -> Void
    ) {
        self.book = book
        self.library = library
        self.authorSearchFactory = authorSearchFactory
        self.onOpenReader = onOpenReader
    }

    var body: some View {
        LocalBookDetailHost(
            container: container,
            book: book,
            library: library,
            authorSearchFactory: authorSearchFactory,
            onOpenReader: onOpenReader
        )
    }
}

private struct LocalBookDetailHost: View {
    @StateObject private var viewModel: BookDetailViewModel
    @ObservedObject var library: LocalBookLibrary
    let authorSearchFactory: ((String) -> AnyView)?
    let onOpenReader: (LocalBook, ChapterItem?) -> Void

    init(
        container: DependencyContainer,
        book: LocalBook,
        library: LocalBookLibrary,
        authorSearchFactory: ((String) -> AnyView)? = nil,
        onOpenReader: @escaping (LocalBook, ChapterItem?) -> Void
    ) {
        self.library = library
        self.authorSearchFactory = authorSearchFactory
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
        BookDetailView(
            viewModel: viewModel,
            authorSearchFactory: authorSearchFactory,
            onOpenLocalReader: onOpenReader
        )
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
