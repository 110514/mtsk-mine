import PDFKit
import SwiftUI
import UIKit
import os

/// Single-page PDF comic reading. The native PDF viewer remains available for links and text selection.
struct LocalPDFComicReaderView: View {
    private enum Sheet: String, Identifiable {
        case catalog, original
        var id: String { rawValue }
    }

    private struct RenderRequest: Equatable {
        let page: Int
        let viewport: LocalPDFPageRenderer.Viewport
        let trim: Bool
        let revision: Int
    }

    private struct RenderedPage {
        let index: Int
        let image: UIImage
    }

    let book: LocalBook
    let library: LocalBookLibrary
    private let fileURL: URL
    private let initialPage: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bookCloseAction) private var bookCloseAction
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var inheritedColorScheme
    @Environment(\.readerSystemColorScheme) private var readerSystemColorScheme
    @Environment(\.appRootColorScheme) private var appRootColorScheme
    @State private var renderer: LocalPDFPageRenderer
    @State private var page: Int
    @State private var pageCount = 0
    @State private var rendered: RenderedPage?
    @State private var renderRequest: RenderRequest?
    @State private var confirmedPage: Int?
    @State private var error: String?
    @State private var revision = 0
    @State private var trim: Bool
    @State private var chromeVisible = true
    @State private var showsOptions = false
    @State private var sheet: Sheet?
    @State private var isVisible = false
    @State private var isClosing = false
    @State private var readsForward = true
    @State private var allowsPrefetch = true
    @State private var actualReading = ActualReadingSessionGate(isActive: false)
    @State private var readingSession = ReadingSessionCoordinator(mediaType: .comic)
    @State private var openMeasurement: OSSignpostID?
    @StateObject private var readerPreferences = ReaderPreferencesStore()
    @AppStorage(ReaderTimedKeepScreenOn.storageKey) private var keepScreenOnMinutes = 0

    init(book: LocalBook, library: LocalBookLibrary, initialChapter: Int?) {
        self.book = book
        self.library = library
        let url = library.rootURL.appendingPathComponent(book.id, isDirectory: true).appendingPathComponent("original.pdf")
        fileURL = url
        let start = max(0, initialChapter ?? book.chapterIndex)
        initialPage = start
        _page = State(initialValue: start)
        _renderer = State(initialValue: LocalPDFPageRenderer(url: url))
        let previousMode = UserDefaults.standard.integer(forKey: book.pdfDisplayModePreferenceKey)
        _trim = State(initialValue: previousMode == LocalPDFDisplayMode.trimmed.rawValue)
    }

    private var currentImage: UIImage? { rendered?.index == page ? rendered?.image : nil }
    private var counter: String { pageCount > 0 ? "\(page + 1)/\(pageCount)" : "" }
    private var barColorScheme: ColorScheme {
        if AppSkinBehavior.active.comicForcesDarkScheme { return .dark }
        return appRootColorScheme ?? readerSystemColorScheme ?? inheritedColorScheme
    }

    var body: some View {
        GeometryReader { viewport in
            ZStack {
                Color.black.ignoresSafeArea()
                pageSurface(size: viewport.size)
                if chromeVisible {
                    chrome(insets: viewport.safeAreaInsets)
                        .transition(.opacity)
                }
            }
        }
        .environment(\.colorScheme, barColorScheme)
        .readerSystemStatusBar(followsSystemAppearance: appRootColorScheme == nil, menuVisible: chromeVisible,
                               backgroundColor: .black, resolvedColorScheme: barColorScheme)
        .readerKeepScreenOn(readerPreferences.keepScreenOn, minutes: keepScreenOnMinutes)
        .readerPersistentOverlaysHidden(readerPreferences.autoHideHomeIndicator && !chromeVisible)
        .hidesNavigationBarCompat(allowsBackGesture: false)
        .confirmationDialog("PDF 漫画", isPresented: $showsOptions, titleVisibility: .visible) {
            Button("目录") { sheet = .catalog }
            Button(trim ? "显示原版页边" : "切白边") { trim.toggle() }
            Button("查看原页") { sheet = .original }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .catalog:
                LocalPDFComicCatalog(renderer: renderer, bookID: book.id, currentPage: page, onSelect: move)
            case .original:
                LocalPDFComicOriginal(fileURL: fileURL, initialPage: page)
            }
        }
        .task(id: revision) { await openDocument() }
        .onAppear {
            isClosing = false
            isVisible = true
            actualReading.reset()
            LocalReaderPresentationState.shared.begin()
            updateReadingState()
        }
        .onDisappear {
            LocalReaderPresentationState.shared.end()
            endReading()
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .background { saveProgress(refreshShelf: false) }
            updateReadingState()
        }
        .onChangeCompat(of: sheet) { _ in updateReadingState() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            readingSession.pause()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            allowsPrefetch = false
            Task { await renderer.clearCachedPages() }
        }
    }

    private func pageSurface(size: CGSize) -> some View {
        let request = LocalPDFPageRenderer.Viewport(size: size, scale: displayScale).flatMap { viewport in
            pageCount > 0 ? RenderRequest(page: page, viewport: viewport, trim: trim, revision: revision) : nil
        }
        return ZStack {
            if let image = currentImage {
                Image(uiImage: image)
                    .resizable().scaledToFit()
                    .accessibilityLabel("PDF 第 \(page + 1) 页")
                    .accessibilityIdentifier("localPDFComic.page")
            }
            if let error {
                VStack(spacing: AppSpacing.compact) {
                    Text(error).multilineTextAlignment(.center)
                    Button("重试", action: retry).buttonStyle(.borderedProminent)
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            } else if currentImage == nil {
                ProgressView("正在打开页面…").tint(.white).foregroundStyle(.white)
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .onTapGesture {
            guard pageCount > 0 else { return }
            withAnimation(ReaderChromePolicy.animation(reduceMotion: reduceMotion)) { chromeVisible.toggle() }
        }
        .gesture(DragGesture(minimumDistance: 28).onEnded { value in
            let x = value.translation.width
            guard abs(x) > abs(value.translation.height), abs(x) >= 36 else { return }
            move(to: page + (x < 0 ? 1 : -1))
        })
        .accessibilityScrollAction { edge in
            switch edge {
            case .leading: move(to: page - 1)
            case .trailing: move(to: page + 1)
            default: break
            }
        }
        .task(id: request) {
            guard let request else { return }
            await display(request)
        }
    }

    private func chrome(insets: EdgeInsets) -> some View {
        let isInk = AppSkinLayout.active.readerBars.isInk
        return VStack(spacing: 0) {
            ReaderTopBar(
                style: isInk ? .ink : .classic,
                bookTitle: book.title,
                isBookmarked: false,
                showsBookmark: false,
                chapterAccessibilityValue: counter,
                titleAccessibilityIdentifier: "localPDFComic.title",
                backAccessibilityIdentifier: "localPDFComic.back",
                moreAccessibilityIdentifier: "localPDFComic.more",
                trailingAccessory: pageCount > 0 ? AnyView(Text(counter).monospacedDigit().font(.footnote)
                    .foregroundStyle(isInk ? InkReader.secondary : ReadingChromeStyle.iconTint)) : nil,
                onBack: finish,
                onBookmark: {},
                onMore: { if pageCount > 0 { showsOptions = true } }
            )
            .background((isInk ? InkChrome.paperBar : ReadingChromeStyle.background).ignoresSafeArea(edges: .top))
            Spacer(minLength: 0)
            if pageCount > 0 {
                ReaderBottomChapterStepper(
                    canGoPrevious: page > 0,
                    canGoNext: page + 1 < pageCount,
                    progress: ReaderPaginationController.progress(currentPage: page, totalPages: pageCount),
                    currentPage: page,
                    totalPages: pageCount,
                    onPrevious: { move(to: page - 1) },
                    onNext: { move(to: page + 1) },
                    onScrub: { value in
                        if let target = ReaderPaginationController.pageIndex(forProgress: value, totalPages: pageCount) {
                            move(to: target)
                        }
                    },
                    previousTitle: "上一页",
                    nextTitle: "下一页"
                )
                .padding(.leading, insets.leading)
                .padding(.trailing, insets.trailing)
                .background(ReaderBottomBarLayout().background.ignoresSafeArea(edges: .bottom))
            }
        }
    }

    private func move(to index: Int) {
        guard !isClosing, (0..<pageCount).contains(index), index != page else { return }
        readsForward = index > page
        page = index
        rendered = nil
        error = nil
        updateReadingState()
    }

    private func retry() {
        error = nil
        revision += 1
    }

    @MainActor private func openDocument() async {
        guard pageCount == 0 else { return }
        finishOpenMeasurement()
        openMeasurement = ReaderPerformance.begin("LocalPDFComicOpen")
        do {
            let count = try await renderer.pageCount()
            guard !Task.isCancelled, !isClosing else { return }
            page = min(initialPage, count - 1)
            pageCount = count
        } catch {
            guard !Task.isCancelled, !isClosing else { return }
            self.error = error.localizedDescription
            finishOpenMeasurement()
        }
    }

    @MainActor private func display(_ request: RenderRequest) async {
        guard !isClosing else { return }
        renderRequest = request
        let measurement = ReaderPerformance.begin("LocalPDFComicVisiblePage")
        do {
            let result = try await renderer.image(at: request.page, viewport: request.viewport, trimMargins: request.trim)
            ReaderPerformance.end("LocalPDFComicVisiblePage", id: measurement)
            guard matches(request) else { return }
            if result.reused { ReaderPerformance.event("LocalPDFComicMemoryHit") }
            rendered = RenderedPage(index: request.page, image: result.image)
            error = nil
            finishOpenMeasurement(displayed: true)
            updateReadingState()
        } catch {
            ReaderPerformance.end("LocalPDFComicVisiblePage", id: measurement)
            guard matches(request) else { return }
            self.error = error.localizedDescription
            finishOpenMeasurement()
            updateReadingState()
            return
        }

        // The current page is already available. Delay the single adjacent request during rapid turns.
        do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
        guard matches(request), allowsPrefetch, scenePhase == .active, sheet == nil,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let direction = readsForward ? 1 : -1
        let preferred = request.page + direction
        let neighbor = (0..<pageCount).contains(preferred) ? preferred : request.page - direction
        guard (0..<pageCount).contains(neighbor) else { return }
        _ = try? await renderer.image(at: neighbor, viewport: request.viewport, trimMargins: request.trim)
    }

    private func matches(_ request: RenderRequest) -> Bool {
        !Task.isCancelled && !isClosing && renderRequest == request
            && request.page == page && request.trim == trim && request.revision == revision
    }

    private func finishOpenMeasurement(displayed: Bool = false) {
        guard let openMeasurement else { return }
        if displayed { ReaderPerformance.event("LocalPDFComicFirstPage") }
        ReaderPerformance.end("LocalPDFComicOpen", id: openMeasurement)
        self.openMeasurement = nil
    }

    private func updateReadingState() {
        let isReading = ReadingSessionPolicy.canTrack(isSceneActive: scenePhase == .active,
                                                      isViewVisible: isVisible && sheet == nil,
                                                      isClosing: isClosing, hasReadableContent: currentImage != nil)
        if isReading {
            confirmedPage = page
            if !actualReading.hasConfirmedActualReading, let date = actualReading.confirmActualReading() {
                LastActualReadingStore.shared.record(bookID: book.id, sourceID: "", mediaKind: "comic",
                                                     isLocal: true, lastReadAt: date, source: .actualReading)
            }
        }
        readingSession.sync(bookID: LocalBookReadAloudSource.bookID(for: book), bookTitle: book.title, canTrack: isReading)
    }

    private func saveProgress(refreshShelf: Bool) {
        guard let confirmedPage, actualReading.hasConfirmedActualReading else { return }
        let samePage = confirmedPage == book.chapterIndex
        let captured = Date()
        let source = actualReading.progressSaveUpdateSource
        Task {
            await library.saveProgress(id: book.id, chapter: confirmedPage, progression: samePage ? book.progression : 0,
                                       resourcePath: samePage ? book.lastResourcePath : nil,
                                       textOffset: samePage ? book.textOffset : nil, comicPageOffset: 0,
                                       refreshShelf: refreshShelf, eventTime: captured, readingUpdateSource: source)
        }
    }

    private func endReading() {
        guard isVisible else { return }
        saveProgress(refreshShelf: true)
        actualReading.invalidate()
        isVisible = false
        readingSession.end()
        finishOpenMeasurement()
    }

    private func finish() {
        guard !isClosing else { return }
        isClosing = true
        endReading()
        if bookCloseAction?() != true { dismiss() }
    }
}

private struct LocalPDFComicCatalog: View {
    let renderer: LocalPDFPageRenderer
    let bookID: String
    let currentPage: Int
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pages: [ChapterItem] = []
    @State private var error: String?

    var body: some View {
        CompatibleNavigationRoot {
            ScrollViewReader { proxy in
                List(pages, id: \.index) { page in
                    Button {
                        onSelect(page.index)
                        dismiss()
                    } label: {
                        HStack {
                            Text(page.title)
                            Spacer()
                            if page.index == currentPage { Image(systemName: "checkmark") }
                        }
                    }
                    .id(page.index)
                    .accessibilityIdentifier("localPDFComic.catalog.\(page.index)")
                }
                .overlay {
                    if let error { Text(error).padding() }
                    else if pages.isEmpty { ProgressView("正在读取目录…") }
                }
                .onChangeCompat(of: pages.count) { count in
                    if count > currentPage { proxy.scrollTo(currentPage, anchor: .center) }
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .task {
            do {
                let items = try await renderer.catalog(bookID: bookID)
                if !Task.isCancelled { pages = items }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct LocalPDFComicOriginal: View {
    let fileURL: URL
    let initialPage: Int
    @Environment(\.dismiss) private var dismiss
    @State private var document: PDFDocument?
    @State private var failed = false

    var body: some View {
        CompatibleNavigationRoot {
            Group {
                if let document {
                    LocalPDFReader(document: document, pageIndex: initialPage, background: .systemBackground,
                                   onToggleChrome: {}, onPage: { _ in })
                } else if failed {
                    Text("PDF 原页无法打开。")
                } else {
                    ProgressView("正在打开原页…")
                }
            }
            .navigationTitle("PDF 原页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .task {
            let url = fileURL
            let opening = Task.detached(priority: .userInitiated) { PDFDocument(url: url) }
            let pdf = await withTaskCancellationHandler { await opening.value } onCancel: { opening.cancel() }
            guard !Task.isCancelled else { return }
            if let pdf, !pdf.isLocked, pdf.pageCount > initialPage { document = pdf }
            else { failed = true }
        }
    }
}
