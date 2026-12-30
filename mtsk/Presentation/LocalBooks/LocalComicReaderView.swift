import SwiftUI
import ImageIO
import UIKit
import os

/// 纯图片 EPUB（漫画）的识别与页面列表。只读本书目录内的章节文件，不解码图片。
enum LocalComicPages {
    struct Anchor: Hashable, Comparable, Sendable {
        let chapter: Int
        let image: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.chapter, lhs.image) < (rhs.chapter, rhs.image)
        }
    }

    struct Page: Identifiable, Hashable, Sendable {
        /// 全书顺序，用于已确定页数的目录、进度条和 LAN 输出。
        let id: Int
        let chapterIndex: Int
        let url: URL
        var aspectRatio: CGFloat = 0.7
        var positionInChapter: Int = 0
        var anchor: Anchor { Anchor(chapter: chapterIndex, image: positionInChapter) }
    }

    private final class CachedIndex: NSObject {
        let chapterPaths: [String]
        let pages: [Page]

        init(chapterPaths: [String], pages: [Page]) {
            self.chapterPaths = chapterPaths
            self.pages = pages
        }
    }

    private static let indexes: NSCache<NSString, CachedIndex> = {
        let cache = NSCache<NSString, CachedIndex>()
        cache.countLimit = 3
        cache.totalCostLimit = 40_000
        return cache
    }()

    /// 旧判定只看卷首，插图较多的小说会被误认成漫画。
    private static let cacheKey = "local_comic_detection_v3"

    /// EPUB 导入时资源解压在 `<id>/contents`，章节路径相对它（`LocalBookLibrary`、`LocalBookPublicationReader` 同此）。
    static func contentRoot(_ book: LocalBook) -> URL {
        LocalBookFiles.directory(book.id).appendingPathComponent("contents", isDirectory: true)
    }

    /// 抽样检查章节：绝大多数章节几乎没有文字、只有图片时按漫画打开。结果按书缓存。
    static func isComic(_ book: LocalBook, root: URL? = nil) -> Bool {
        guard book.format == .epub, !book.chapters.isEmpty else { return false }
        var cache = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: Bool] ?? [:]
        if let cached = cache[book.id] { return cached }
        let root = root ?? contentRoot(book)
        let sampleCount = min(12, book.chapters.count)
        let divider = max(1, sampleCount - 1)
        let sample = (0..<sampleCount).map { (book.chapters.count - 1) * $0 / divider }
        var imageOnly = 0
        var checked = 0
        for index in sample {
            guard let (text, images) = scan(book.chapters[index].path, root: root) else { continue }
            checked += 1
            if !images.isEmpty, text.count <= 30 { imageOnly += 1 }
        }
        let result = checked > 0 && Double(imageOnly) / Double(checked) >= 0.8
        if checked == sampleCount {
            cache[book.id] = result
            UserDefaults.standard.set(cache, forKey: cacheKey)
        }
        return result
    }

    /// 进度与正文阅读器同一含义：chapterIndex + 该章内的进度（0...1）。
    /// 这样升级前用正文阅读器读到一半的漫画 EPUB，换到漫画阅读器后仍从原章节继续。
    static func restoredPage(in pages: [Page], chapter: Int, progression: Double) -> Int {
        let inChapter = pages.filter { $0.chapterIndex == chapter }
        guard let first = inChapter.first else {
            // 保存的章节没有图片：落到它之后的第一页。
            return pages.first(where: { $0.chapterIndex > chapter })?.id ?? 0
        }
        let ratio = progression.isFinite ? min(max(progression, 0), 1) : 0
        return first.id + Int((ratio * Double(inChapter.count - 1)).rounded())
    }

    /// 每个章节扫描结果独立使用，补全全书清单时页的章内锚点保持不变。
    struct OpeningIndex: Sendable {
        let firstPages: [Page]
        let scannedChapters: Set<Int>
    }

    static func openingIndex(_ book: LocalBook, root: URL, chapter: Int) -> OpeningIndex {
        let start = min(max(chapter, 0), book.chapters.count)
        var scanned = Set<Int>()
        // 同旧入口：章节无图时优先找之后的章节，再回到全书第一页。
        for range in [start..<book.chapters.count, 0..<start] {
            for index in range {
                guard !Task.isCancelled else { break }
                scanned.insert(index)
                let pages = chapterPages(book, root: root, chapter: index)
                if !pages.isEmpty { return OpeningIndex(firstPages: pages, scannedChapters: scanned) }
            }
        }
        return OpeningIndex(firstPages: [], scannedChapters: scanned)
    }

    static func cachedPages(_ book: LocalBook, root: URL) -> [Page]? {
        let key = indexKey(book, root: root)
        guard let cached = indexes.object(forKey: key), cached.chapterPaths == book.chapters.map(\.path) else { return nil }
        return cached.pages
    }

    static func pages(_ book: LocalBook, root: URL? = nil, opening: OpeningIndex? = nil) -> [Page] {
        let root = root ?? contentRoot(book)
        var result: [Page] = []
        for index in book.chapters.indices {
            guard !Task.isCancelled else { return [] }
            let chapter: [Page]
            if opening?.firstPages.first?.chapterIndex == index {
                chapter = opening?.firstPages ?? []
            } else if opening?.scannedChapters.contains(index) == true {
                continue
            } else {
                chapter = chapterPages(book, root: root, chapter: index)
            }
            let first = result.count
            result.append(contentsOf: chapter.enumerated().map { offset, page in
                Page(id: first + offset, chapterIndex: index, url: page.url,
                     aspectRatio: page.aspectRatio, positionInChapter: page.positionInChapter)
            })
        }
        if opening != nil, !Task.isCancelled { cachePages(result, book: book, root: root) }
        return result
    }

    static func cachePages(_ pages: [Page], book: LocalBook, root: URL) {
        guard !pages.isEmpty, pages.count <= indexes.totalCostLimit else { return }
        indexes.setObject(CachedIndex(chapterPaths: book.chapters.map(\.path), pages: pages),
                          forKey: indexKey(book, root: root), cost: pages.count)
    }

    private static func indexKey(_ book: LocalBook, root: URL) -> NSString {
        "\(root.standardizedFileURL.path)|\(book.id)|\(book.epubCatalogVersion ?? 0)" as NSString
    }

    private static func chapterPages(_ book: LocalBook, root: URL, chapter: Int) -> [Page] {
        guard let (_, images) = scan(book.chapters[chapter].path, root: root) else { return [] }
        var pages: [Page] = []
        for (offset, url) in images.enumerated() {
            guard !Task.isCancelled else { return [] }
            pages.append(Page(id: offset, chapterIndex: chapter, url: url, aspectRatio: imageAspectRatio(url),
                              positionInChapter: offset))
        }
        return pages
    }

    /// Image metadata is read along with the page list off the main actor. Reserve the final
    /// height before decoding, so images loading above the viewport cannot move the reading line.
    static func imageAspectRatio(_ url: URL) -> CGFloat {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.doubleValue > 0, height.doubleValue > 0 else { return 0.7 }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let ratio = CGFloat(width.doubleValue / height.doubleValue)
        return (5...8).contains(orientation) ? 1 / ratio : ratio
    }

    /// Fit a width-based display demand into a per-page bitmap budget before decoding.
    static func displayPixelSize(width: CGFloat, scale: CGFloat, aspectRatio: CGFloat) -> CGSize {
        let demandWidth = width * scale
        guard demandWidth.isFinite, demandWidth > 0, aspectRatio.isFinite, aspectRatio > 0 else { return .zero }
        let demandHeight = demandWidth / aspectRatio
        guard demandHeight.isFinite, demandHeight > 0 else { return .zero }
        let longestLimit: CGFloat = 4096
        let pixelLimit: CGFloat = 4 * 1024 * 1024
        let factor = min(1, longestLimit / max(demandWidth, demandHeight),
                         sqrt(pixelLimit / (demandWidth * demandHeight)))
        return CGSize(width: max(1, (demandWidth * factor).rounded(.down)),
                      height: max(1, (demandHeight * factor).rounded(.down)))
    }

    /// Ignore prefetched cells outside the viewport; choose the page at the reading line.
    static func visiblePage<Position: Comparable & Hashable>(frames: [Position: CGRect], viewportHeight: CGFloat) -> Position? {
        guard viewportHeight > 0 else { return nil }
        let visible = frames.filter { $0.value.maxY > 0 && $0.value.minY < viewportHeight }
            .sorted { $0.value.minY == $1.value.minY ? $0.key < $1.key : $0.value.minY < $1.value.minY }
        let line = min(40, viewportHeight * 0.1)
        return visible.first(where: { $0.value.minY <= line && $0.value.maxY > line })?.key ?? visible.first?.key
    }

    /// 返回章节的纯文字和其中图片（<img src> 与 SVG 包装里的 <image href>）的本地地址。
    static func scan(_ path: String, root: URL) -> (String, [URL])? {
        let pathWithoutFragment = path.components(separatedBy: "#").first ?? path
        guard let fileURL = try? LocalBookFiles.resource(pathWithoutFragment, in: root),
              let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber,
              size.intValue <= 4 * 1024 * 1024,
              let html = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let ns = html as NSString
        let pattern = #"<(?:img|image)\b[^>]*?\s(?:src|xlink:href|href)\s*=\s*["']([^"']+)["']"#
        let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        var images: [URL] = []
        let base = fileURL.deletingLastPathComponent()
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        for match in regex?.matches(in: html, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let raw = ns.substring(with: match.range(at: 1)).removingPercentEncoding ?? ns.substring(with: match.range(at: 1))
            guard !raw.lowercased().hasPrefix("http"), !raw.lowercased().hasPrefix("data:") else { continue }
            let resolved = base.appendingPathComponent(raw).standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(rootPath), FileManager.default.fileExists(atPath: resolved.path) else { continue }
            images.append(resolved)
        }
        var body = html
        if let start = html.range(of: "<body", options: .caseInsensitive) { body = String(html[start.lowerBound...]) }
        let text = body
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: "")
            .filter { !$0.isWhitespace }
        return (text, images)
    }
}

/// 本地漫画阅读：竖向连续滚动；接入统一阅读器外壳（ReaderTopBar / ReaderBottomControls /
/// ReaderPanelShell / ReaderChromePolicy），底部面板提供章节目录与阅读设置，底部控件随菜单沉浸收起。
struct LocalComicReaderView: View {
    let book: LocalBook
    @ObservedObject var library: LocalBookLibrary
    var initialChapter: Int? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bookCloseAction) private var bookCloseAction
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var inheritedColorScheme
    @Environment(\.readerSystemColorScheme) private var readerSystemColorScheme
    @Environment(\.appRootColorScheme) private var appRootColorScheme
    @Environment(\.displayScale) private var displayScale

    @State private var pages: [LocalComicPages.Page] = []
    @State private var pageOffsets: [LocalComicPages.Anchor: Int] = [:]
    @State private var chapterGroups: [ChapterGroup] = []
    @State private var chapterPageCounts: [Int: Int] = [:]
    @State private var isLoading = true
    @State private var indexComplete = false
    @State private var chromeVisible = true
    @State private var currentPage: LocalComicPages.Anchor?
    @State private var restored = false
    @State private var pendingRestorePage: LocalComicPages.Anchor?
    @State private var restoreAdjustment: CGFloat?
    /// 目录与进度条共用章内锚点，索引补齐不会改变跳转目标。
    @State private var programmaticJumpPage: LocalComicPages.Anchor?
    @State private var readingPosition = LocalComicReadingPosition()
    @State private var actualReadingGate = ActualReadingSessionGate()
    @State private var displayedPageIDs: Set<LocalComicPages.Anchor> = []
    @State private var readingSession = ReadingSessionCoordinator(mediaType: .comic)

    init(book: LocalBook, library: LocalBookLibrary, initialChapter: Int? = nil) {
        self.book = book
        self.library = library
        self.initialChapter = initialChapter
    }
    @State private var isReaderVisible = false
    @State private var didRequestReaderExit = false
    @State private var swipeGestureFeedback = ReaderSwipeGestureFeedbackState()
    @State private var viewportSafeAreaInsets = EdgeInsets()
    @StateObject private var readerPreferences = ReaderPreferencesStore()
    @AppStorage(ReaderTimedKeepScreenOn.storageKey) private var keepScreenOnMinutes = 0
    @State private var panelState = ReaderPanelTransitionState<LocalComicPanel>()
    @State private var panelNavigation = ReaderPanelNavigation<LocalComicPanel>()

    /// 本地漫画底部面板：章节目录、阅读设置（常亮）。
    private enum LocalComicPanel: String, Identifiable, Equatable {
        case catalog
        case settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .catalog: return "目录"
            case .settings: return "阅读设置"
            }
        }
    }

    /// 有图片的章节分组（按页序中的 chapterIndex 连续分组）。
    private struct ChapterGroup: Identifiable, Equatable {
        let index: Int
        let title: String
        let firstPage: Int
        let pageCount: Int

        var id: Int { index }
    }

    private var activePanel: LocalComicPanel? { panelState.active }
    private var renderedPanel: LocalComicPanel? { panelState.rendered }
    private var isRenderedPanelVisible: Bool { panelState.isVisible }
    private var readerChromeAnimation: Animation { ReaderChromePolicy.animation(reduceMotion: reduceMotion) }
    private var capabilities: ReaderCapabilities { .localComic }

    private var allowsCustomSwipeGestures: Bool {
        !chromeVisible
            && activePanel == nil
            && renderedPanel == nil
            && !didRequestReaderExit
            && !isLoading
            && !pages.isEmpty
    }

    private var canHandleChromeExitSwipe: Bool {
        activePanel == nil
            && renderedPanel == nil
            && !didRequestReaderExit
    }

    /// 经典皮肤下保持深色 chrome；其余主题随 App 外观，App 跟随系统时按真实设备明暗切换。
    private var panelColorScheme: ColorScheme {
        if AppSkinBehavior.active.comicForcesDarkScheme { return .dark }
        return appRootColorScheme ?? readerSystemColorScheme ?? inheritedColorScheme
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            contentLayer
            if chromeVisible && activePanel == nil && renderedPanel == nil && !pages.isEmpty {
                TextReaderChromeSurface(
                    allowsRightSwipeExit: canHandleChromeExitSwipe,
                    onHideChrome: hideChrome,
                    onSwipeHintChange: { swipeGestureFeedback.updateHint($0) },
                    onExitReader: handleChromeRightSwipeExit
                )
                .transition(.opacity)
                .zIndex(1)
            }
            chromeBars
                .zIndex(20)
            let showsPanelBackdrop = renderedPanel != nil
            Group {
                if showsPanelBackdrop {
                    ReaderDimmedBackdrop(
                        isVisible: isRenderedPanelVisible,
                        opacity: 0.25,
                        onTap: closeActivePanel
                    )
                }
            }
            .animation(readerChromeAnimation, value: showsPanelBackdrop && isRenderedPanelVisible)
            .zIndex(7)
            if let renderedPanel {
                panelShell(for: renderedPanel)
                    .environment(\.colorScheme, panelColorScheme)
                    .zIndex(8)
            }
            ReaderSwipeGestureHintOverlay(
                hint: swipeGestureFeedback.hint,
                context: ReaderSwipeActionContext(
                    isDarkMode: panelColorScheme == .dark,
                    isMenuVisible: chromeVisible
                ),
                topInset: viewportSafeAreaInsets.top,
                isDarkTheme: panelColorScheme == .dark,
                onThresholdHaptic: {
                    swipeGestureFeedback.recordThresholdHaptic()
                }
            )
            .zIndex(45)
        }
        .modifier(ReaderSafeAreaObserver(insets: $viewportSafeAreaInsets, hasMeasured: .constant(true)))
        .readerSystemStatusBar(
            followsSystemAppearance: appRootColorScheme == nil,
            menuVisible: chromeVisible || activePanel != nil,
            backgroundColor: .black,
            resolvedColorScheme: panelColorScheme
        )
        .environment(\.colorScheme, panelColorScheme)
        .readerPersistentOverlaysHidden(readerPreferences.autoHideHomeIndicator && !chromeVisible && activePanel == nil)
        .readerKeepScreenOn(readerPreferences.keepScreenOn, minutes: keepScreenOnMinutes)
        .hidesNavigationBarCompat(allowsBackGesture: false)
        .onAppear {
            didRequestReaderExit = false
            isReaderVisible = true
            actualReadingGate.reset(active: true)
            LocalReaderPresentationState.shared.begin()
            syncReadingSession()
        }
        .onChangeCompat(of: scenePhase) { newPhase in
            syncReadingSession(phase: newPhase)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            readingSession.pause()
        }
        .task(id: book.id, priority: .utility) { await loadPages() }
        .task(id: isLoading) {
            guard !isLoading, !pages.isEmpty else { return }
            // 首次打开先给 1.5 秒看清返回入口，再自动隐藏。
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, activePanel == nil, renderedPanel == nil else { return }
            withAnimation(readerChromeAnimation) { chromeVisible = false }
        }
        .onDisappear {
            readingPosition.endOpenMeasurement(displayed: false)
            swipeGestureFeedback.updateHint(nil)
            isReaderVisible = false
            let updateSource = actualReadingGate.invalidateCapturingProgressSaveSource()
            LocalReaderPresentationState.shared.end()
            readingSession.end()
            save(readingUpdateSource: updateSource)
        }
    }

    // MARK: - 内容

    @MainActor private func loadPages() async {
        let root = library.rootURL.appendingPathComponent(book.id, isDirectory: true)
            .appendingPathComponent("contents", isDirectory: true)
        let book = self.book
        let requestedChapter = initialChapter ?? book.chapterIndex
        readingPosition.beginOpenMeasurement()
        if let cached = LocalComicPages.cachedPages(book, root: root) {
            installPages(cached, complete: true)
            return
        }
        let first = Task.detached(priority: .userInitiated) {
            LocalComicPages.openingIndex(book, root: root, chapter: requestedChapter)
        }
        let opening = await withTaskCancellationHandler {
            await first.value
        } onCancel: { first.cancel() }
        guard !Task.isCancelled else { return }
        let complete = opening.scannedChapters.count == book.chapters.count
        installPages(opening.firstPages, complete: complete)
        if complete {
            LocalComicPages.cachePages(opening.firstPages, book: book, root: root)
            return
        }

        let remaining = Task.detached(priority: .utility) {
            LocalComicPages.pages(book, root: root, opening: opening)
        }
        let indexed = await withTaskCancellationHandler {
            await remaining.value
        } onCancel: { remaining.cancel() }
        guard !Task.isCancelled, !indexed.isEmpty else { return }
        // Prepending pages during a drag can move the page under the user's finger.
        while !restored || pendingRestorePage != nil || programmaticJumpPage != nil || readingPosition.isScrolling {
            do { try await Task.sleep(nanoseconds: 80_000_000) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        if let anchor = currentPage,
           indexed.firstIndex(where: { $0.anchor == anchor }) != pageOffsets[anchor] {
            pendingRestorePage = anchor
            restoreAdjustment = nil
            readingPosition.frames.removeAll()
        }
        installPages(indexed, complete: true)
    }

    private func installPages(_ loaded: [LocalComicPages.Page], complete: Bool) {
        pageOffsets = Dictionary(uniqueKeysWithValues: loaded.enumerated().map { ($0.element.anchor, $0.offset) })
        let groups = makeChapterGroups(loaded)
        chapterGroups = groups
        chapterPageCounts = Dictionary(uniqueKeysWithValues: groups.map { ($0.index, $0.pageCount) })
        pages = loaded
        indexComplete = complete
        isLoading = false
        if loaded.isEmpty { readingPosition.endOpenMeasurement(displayed: false) }
        syncReadingSession()
    }

    @ViewBuilder
    private var contentLayer: some View {
        if isLoading {
            ProgressView("正在打开漫画…").tint(.white).foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if pages.isEmpty {
            VStack(spacing: AppSpacing.compact) {
                Text("这本 EPUB 里没有找到图片。").foregroundStyle(.white)
                Button("返回书架", action: finish).buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(pages, id: \.anchor) { page in
                                comicPage(page, width: viewport.size.width)
                            }
                        }
                        .background(LocalComicOffsetRestorer(
                            adjustment: restoreAdjustment,
                            allowsCustomSwipeGestures: allowsCustomSwipeGestures,
                            onSwipeHintChange: { swipeGestureFeedback.updateHint($0) },
                            onCustomSwipeGesture: handleCustomSwipeGesture,
                            onAttach: { readingPosition.scrollView = $0 }
                        ) { completeRestore() })
                    }
                    .coordinateSpace(name: "localComicViewport")
                    .ignoresSafeArea(edges: .bottom)
                    .onPreferenceChange(LocalComicPageFrames.self) { frames in
                        let widthChanged = readingPosition.viewportWidth > 0
                            && abs(readingPosition.viewportWidth - viewport.size.width) > 0.5
                        readingPosition.frames = frames
                        readingPosition.viewportWidth = viewport.size.width
                        readingPosition.viewportHeight = viewport.size.height
                        if widthChanged, restored, pendingRestorePage == nil, !readingPosition.isScrolling,
                           let anchor = currentPage {
                            pendingRestorePage = anchor
                            restoreAdjustment = nil
                            if frames[anchor].map({ $0.maxY > 0 && $0.minY < viewport.size.height }) != true {
                                proxy.scrollTo(anchor, anchor: .top)
                                return
                            }
                        }
                        updateVisiblePosition(frames, viewportHeight: viewport.size.height)
                    }
                    .onChangeCompat(of: restored) { ready in
                        if ready {
                            updateVisiblePosition(readingPosition.frames, viewportHeight: readingPosition.viewportHeight)
                            confirmActualComicReadingIfCurrentDisplayed()
                        }
                    }
                    .onChangeCompat(of: pendingRestorePage) { target in
                        if target != nil, readingPosition.fraction == 0 {
                            // A clamped jump can leave the target's visible frame unchanged.
                            updateVisiblePosition(readingPosition.frames, viewportHeight: readingPosition.viewportHeight)
                        } else {
                            confirmActualComicReadingIfCurrentDisplayed()
                        }
                    }
                    .onChangeCompat(of: currentPage) { _ in
                        confirmActualComicReadingIfCurrentDisplayed()
                    }
                    .onChangeCompat(of: programmaticJumpPage) { target in
                        guard let target, pageOffsets[target] != nil else { return }
                        programmaticJumpPage = nil
                        if target == currentPage, readingPosition.fraction == 0 { return }
                        pendingRestorePage = target
                        restoreAdjustment = nil
                        readingPosition.fraction = 0
                        proxy.scrollTo(target, anchor: .top)
                    }
                    .onChangeCompat(of: indexComplete) { complete in
                        guard complete, let target = pendingRestorePage else { return }
                        proxy.scrollTo(target, anchor: .top)
                    }
                    .simultaneousGesture(DragGesture().onChanged { _ in
                        pendingRestorePage = nil
                        restoreAdjustment = nil
                    })
                    .task {
                        guard !restored, !Task.isCancelled else { return }
                        let index = LocalComicPages.restoredPage(in: pages, chapter: initialChapter ?? book.chapterIndex,
                                                                 progression: initialChapter == nil ? book.progression : 0)
                        guard pages.indices.contains(index) else { return }
                        let target = pages[index].anchor
                        currentPage = target
                        readingPosition.fraction = initialChapter == nil ? (book.comicPageOffset ?? 0) : 0
                        pendingRestorePage = target
                        if index > 0 { proxy.scrollTo(target, anchor: .top) }
                        restored = true
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { toggleChrome() }
        }
    }

    private func comicPage(_ page: LocalComicPages.Page, width: CGFloat) -> some View {
        let pixels = LocalComicPages.displayPixelSize(width: width, scale: displayScale, aspectRatio: page.aspectRatio)
        return LocalComicPageView(url: page.url, aspectRatio: page.aspectRatio, pixels: pixels) {
            displayedPageIDs.insert(page.anchor)
            confirmActualComicReadingIfCurrentDisplayed()
        }
        .id(page.anchor)
        .onDisappear { displayedPageIDs.remove(page.anchor) }
        .background(GeometryReader { geometry in
            Color.clear.preference(key: LocalComicPageFrames.self,
                value: [page.anchor: geometry.frame(in: .named("localComicViewport"))])
        })
    }

    private func updateVisiblePosition(_ frames: [LocalComicPages.Anchor: CGRect], viewportHeight: CGFloat) {
        guard restored else { return }
        if let target = pendingRestorePage {
            guard let frame = frames[target], frame.maxY > 0,
                  frame.minY < viewportHeight else { return }
            let fraction = readingPosition.fraction.isFinite ? min(max(readingPosition.fraction, 0), 1) : 0
            if fraction > 0 {
                if restoreAdjustment == nil { restoreAdjustment = frame.minY + CGFloat(fraction) * frame.height }
            } else {
                completeRestore()
            }
            return
        }
        if let visible = LocalComicPages.visiblePage(frames: frames, viewportHeight: viewportHeight),
           let frame = frames[visible] {
            if visible != currentPage { currentPage = visible }
            readingPosition.fraction = pageFraction(frame)
            confirmActualComicReadingIfCurrentDisplayed()
        }
    }

    private func completeRestore() {
        if let target = pendingRestorePage {
            currentPage = target
            if let frame = readingPosition.frames[target] {
                readingPosition.fraction = pageFraction(frame)
            }
        }
        pendingRestorePage = nil
        restoreAdjustment = nil
        confirmActualComicReadingIfCurrentDisplayed()
    }

    private func pageFraction(_ frame: CGRect) -> Double {
        frame.height > 0 ? Double(min(max(-frame.minY / frame.height, 0), 1)) : 0
    }

    // MARK: - 统一壳子：顶栏 / 底栏 / 面板

    private var chromeBars: some View {
        let layout = ReaderBottomBarLayout()
        let topHeight = viewportSafeAreaInsets.top + ReadingChromeStyle.topBarHeight
        let bottomHeight = viewportSafeAreaInsets.bottom + layout.height
        return ZStack {
            topOverlay
                .readerChromeBarVisibility(chromeVisible, hiddenOffset: -topHeight, reduceMotion: reduceMotion, animation: readerChromeAnimation)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            bottomOverlay
                .readerChromeBarVisibility(chromeVisible, hiddenOffset: bottomHeight, reduceMotion: reduceMotion, animation: readerChromeAnimation)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .ignoresSafeArea()
    }

    private var pageCounterText: String {
        guard !pages.isEmpty else { return "" }
        if !indexComplete { return "第 \(currentChapterIndex + 1) 章" }
        return "\(currentPageIndex + 1)/\(pages.count)"
    }

    private var pageCounterAccessory: AnyView? {
        guard !pages.isEmpty else { return nil }
        let isInk = AppSkinLayout.active.readerBars.isInk
        return AnyView(
            Text(pageCounterText)
                .appChromeFont(size: 13, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(isInk ? InkReader.secondary : ReadingChromeStyle.iconTint)
                .padding(.horizontal, 6)
                .accessibilityIdentifier("localComic.pageCounter")
        )
    }

    @ViewBuilder
    private var topOverlay: some View {
        let isInk = AppSkinLayout.active.readerBars.isInk
        let bar = ReaderTopBar(
            style: isInk ? .ink : .classic,
            bookTitle: book.title,
            isBookmarked: false,
            showsBookmark: false,
            chapterAccessibilityValue: pageCounterText,
            horizontalInsets: viewportSafeAreaInsets,
            titleAccessibilityIdentifier: "localComic.title",
            backAccessibilityIdentifier: "localComic.back",
            moreAccessibilityIdentifier: "localComic.more",
            trailingAccessory: pageCounterAccessory,
            onBack: finish,
            onBookmark: {},
            onMore: { openPanel(.settings) }
        )
        .padding(.top, viewportSafeAreaInsets.top)
        .frame(height: viewportSafeAreaInsets.top + ReadingChromeStyle.topBarHeight, alignment: .bottom)
        .readerHeaderPullDown(isEnabled: chromeVisible && activePanel == nil) {
            finish()
        }
        if isInk {
            bar
                .background(InkChrome.paperBar.ignoresSafeArea(edges: .top))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(InkReader.hairline).frame(height: 0.5)
                }
        } else {
            bar
                .background(ReadingChromeStyle.background.ignoresSafeArea(edges: .top))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color.black.opacity(0.55)).frame(height: 1)
                }
        }
    }

    private var bottomOverlay: some View {
        let layout = ReaderBottomBarLayout()
        return ReaderBottomControls(
            layout: layout,
            stepper: readerChapterStepper,
            items: bottomBarItems,
            animation: readerChromeAnimation,
            showsProgress: !panelState.retractsProgressRow
        )
        .padding(.leading, viewportSafeAreaInsets.leading)
        .padding(.trailing, viewportSafeAreaInsets.trailing)
        .padding(.bottom, viewportSafeAreaInsets.bottom)
        .readerBottomBarBackground(layout, safeBottomInset: viewportSafeAreaInsets.bottom)
    }

    private var bottomBarItems: [ReaderBottomBar.Item] {
        ReaderBottomBar.makeItems(
            capabilities: capabilities,
            accessibilityIDPrefix: "localComic.tab",
            isSelected: { id in
                switch id {
                case "catalog": return activePanel == .catalog
                case "settings": return activePanel == .settings
                default: return false
                }
            },
            action: { id in
                switch id {
                case "catalog": togglePanel(.catalog)
                case "settings": togglePanel(.settings)
                default: break
                }
            }
        )
    }

    private func makeChapterGroups(_ pages: [LocalComicPages.Page]) -> [ChapterGroup] {
        var groups: [ChapterGroup] = []
        for (offset, page) in pages.enumerated() {
            if let last = groups.last, last.index == page.chapterIndex {
                groups[groups.count - 1] = ChapterGroup(
                    index: last.index,
                    title: last.title,
                    firstPage: last.firstPage,
                    pageCount: last.pageCount + 1
                )
            } else {
                let title = book.chapters.indices.contains(page.chapterIndex)
                    ? book.chapters[page.chapterIndex].title
                    : "第 \(page.chapterIndex + 1) 章"
                groups.append(ChapterGroup(index: page.chapterIndex, title: title, firstPage: offset, pageCount: 1))
            }
        }
        return groups
    }

    private var currentPageIndex: Int { currentPage.flatMap { pageOffsets[$0] } ?? 0 }
    private var currentChapterIndex: Int { currentPage?.chapter ?? pages.first?.chapterIndex ?? 0 }

    private var readerChapterStepper: ReaderBottomChapterStepper {
        let total = pages.count
        let current = currentPageIndex
        let groups = chapterGroups
        let currentGroupIndex = groups.firstIndex { $0.index == currentChapterIndex } ?? 0
        return ReaderBottomChapterStepper(
            canGoPrevious: currentGroupIndex > 0,
            canGoNext: currentGroupIndex + 1 < groups.count,
            progress: ReaderPaginationController.progress(currentPage: current, totalPages: total),
            currentPage: current,
            totalPages: total,
            onPrevious: {
                guard currentGroupIndex > 0 else { return }
                jump(toPage: groups[currentGroupIndex - 1].firstPage)
            },
            onNext: {
                guard currentGroupIndex + 1 < groups.count else { return }
                jump(toPage: groups[currentGroupIndex + 1].firstPage)
            },
            onScrub: { value in
                guard let page = ReaderPaginationController.pageIndex(forProgress: value, totalPages: total) else { return }
                jump(toPage: page)
            }
        )
    }

    private func jump(toPage page: Int) {
        guard pages.indices.contains(page) else { return }
        programmaticJumpPage = pages[page].anchor
    }

    private func panelShell(for panel: LocalComicPanel) -> some View {
        let layout = ReaderBottomBarLayout()
        return ReaderPanelShell(
            title: panel.title,
            onClose: { closeActivePanel() },
            idealContentHeight: panel == .catalog ? 420 : 320,
            fitsContentHeight: panel == .settings,
            isVisible: isRenderedPanelVisible,
            reduceMotion: reduceMotion,
            horizontalInsets: viewportSafeAreaInsets,
            safeBottomInset: viewportSafeAreaInsets.bottom,
            toolbarHeight: layout.panelAnchorHeight,
            bottomOffset: layout.panelAnchorHeight + viewportSafeAreaInsets.bottom,
            cardAccessibilityIdentifier: "localComic.panel.\(panel.rawValue)",
            contentAccessibilityIdentifier: "localComic.panel.content"
        ) {
            panelContent(panel)
                .id(panel.id)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private func panelContent(_ panel: LocalComicPanel) -> some View {
        switch panel {
        case .catalog:
            catalogPanelContent
        case .settings:
            VStack(alignment: .leading, spacing: 0) {
                ReaderSwipeGestureSettingsSection(
                    scope: .comic,
                    style: .readerChrome,
                    title: "四向手势",
                    availableActions: ComicReaderSettings.localSwipeActions,
                    conflictNotice: { config in
                        ReaderSwipeGesturePolicy.comicPagingConflictNotice(
                            configuration: config,
                            supportedActions: ReaderSwipeGestureConfiguration.comicLocalSupportedActions,
                            isScrollMode: true
                        )
                    }
                )
                ReaderSettingsDivider()
                ReaderToolbarTextButton(title: "常亮", isSelected: readerPreferences.keepScreenOn) {
                    readerPreferences.keepScreenOn.toggle()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ReaderSettingsStyle.panelBackground)
        }
    }

    private var catalogPanelContent: some View {
        let groups = chapterGroups
        let activeChapter = currentChapterIndex
        return VStack(spacing: 0) {
            ForEach(groups) { group in
                Button {
                    jump(toPage: group.firstPage)
                    closeActivePanel()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(group.index == activeChapter ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.56))
                            .frame(width: 22)
                        Text(group.title)
                            .appChromeFont(size: 15, weight: group.index == activeChapter ? .semibold : .regular)
                            .foregroundStyle(group.index == activeChapter ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.9))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(group.pageCount) 页")
                            .appChromeFont(size: 12)
                            .foregroundStyle(ReadingChromeStyle.onChrome(0.56))
                    }
                    .padding(.horizontal, AppSpacing.large)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("localComic.catalog.chapter.\(group.index)")
                if group.index != groups.last?.index {
                    ReaderSettingsDivider()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(ReaderSettingsStyle.panelBackground)
    }

    private func openPanel(_ panel: LocalComicPanel) {
        let animation = panelState.openingAnimation(reduceMotion: reduceMotion, isFullScreen: false)
        withAnimation(animation) {
            panelState.applyOpen(panel)
        }
    }

    private func togglePanel(_ panel: LocalComicPanel) {
        if activePanel == panel {
            closeActivePanel()
        } else {
            openPanel(panel)
        }
    }

    private func closeActivePanel() {
        let animation = panelState.closingAnimation(reduceMotion: reduceMotion, isFullScreen: false)
        var transition = 0
        withAnimation(animation) {
            transition = panelState.applyClose()
        }
        ReaderPanelTransitionState.scheduleRetirement(
            token: transition,
            reduceMotion: reduceMotion,
            isFullScreen: false,
            state: $panelState,
            navigation: $panelNavigation
        )
    }

    private func toggleChrome(emitHaptic: Bool = true) {
        guard activePanel == nil, renderedPanel == nil else { return }
        if emitHaptic { AppHaptics.light() }
        withAnimation(readerChromeAnimation) { chromeVisible.toggle() }
    }

    private func hideChrome() {
        guard activePanel == nil, renderedPanel == nil else { return }
        withAnimation(readerChromeAnimation) { chromeVisible = false }
    }

    private func handleChromeRightSwipeExit() {
        guard let decision = swipeGestureFeedback.resolveChromeRightSwipeExit(
            isAllowed: chromeVisible && canHandleChromeExitSwipe
        ) else { return }
        if decision.shouldEmitHaptic { AppHaptics.light() }
        finish()
    }

    private func handleCustomSwipeGesture(_ direction: ReaderSwipeDirection, action: ReaderSwipeGestureAction) {
        guard let decision = swipeGestureFeedback.resolveExecution(
            action: action,
            isAllowed: allowsCustomSwipeGestures,
            supportedActions: ReaderSwipeGestureConfiguration.comicLocalSupportedActions
        ) else { return }
        if decision.shouldEmitHaptic { AppHaptics.light() }
        switch decision.action {
        case .exitReader:
            finish()
        case .openCatalog:
            openPanel(.catalog)
        case .toggleMenu:
            toggleChrome(emitHaptic: false)
        case .none, .toggleBookmark, .openSourceSwitch, .toggleNightMode, .toggleReadAloud:
            break
        }
    }

    private func finish() {
        guard !didRequestReaderExit else { return }
        didRequestReaderExit = true
        isReaderVisible = false
        let updateSource = actualReadingGate.invalidateCapturingProgressSaveSource()
        readingSession.end()
        save(readingUpdateSource: updateSource)
        // 从书架翻书进来的先合上封面再收起。
        if bookCloseAction?() == true { return }
        dismiss()
    }

    private func syncReadingSession(phase: ScenePhase? = nil) {
        let effectivePhase = phase ?? scenePhase
        if !isLoading && pages.isEmpty {
            readingSession.end()
            return
        }
        let canTrack = ReadingSessionPolicy.canTrack(
            isSceneActive: effectivePhase == .active,
            isViewVisible: isReaderVisible,
            hasReadableContent: !isLoading && !pages.isEmpty
        )
        readingSession.sync(
            bookID: LocalBookReadAloudSource.bookID(for: book),
            bookTitle: book.title,
            canTrack: canTrack
        )
    }

    private func confirmActualComicReadingIfCurrentDisplayed() {
        guard isReaderVisible, restored, pendingRestorePage == nil,
              let anchor = currentPage, displayedPageIDs.contains(anchor),
              let frame = readingPosition.frames[anchor], frame.maxY > 0,
              frame.minY < readingPosition.viewportHeight else { return }
        let count = chapterPageCounts[anchor.chapter, default: 0]
        let progression = count > 1 ? Double(anchor.image) / Double(count - 1) : 0
        readingPosition.confirmed = .init(chapter: anchor.chapter, progression: progression, fraction: pageFraction(frame))
        readingPosition.endOpenMeasurement(displayed: true)
        guard let confirmedAt = actualReadingGate.confirmActualReading(eventTime: Date()) else {
            return
        }
        LastActualReadingStore.shared.record(
            bookID: book.id,
            sourceID: "",
            mediaKind: "comic",
            isLocal: true,
            lastReadAt: confirmedAt,
            source: .actualReading
        )
    }

    private func save(readingUpdateSource: LastActualReadingUpdateSource? = nil) {
        guard let confirmed = readingPosition.confirmed else { return }
        readingPosition.confirmed = nil
        let id = book.id
        let eventTime = Date()
        let updateSource = readingUpdateSource ?? actualReadingGate.progressSaveUpdateSource
        Task {
            await library.saveProgress(
                id: id,
                chapter: confirmed.chapter,
                progression: confirmed.progression,
                comicPageOffset: confirmed.fraction,
                refreshShelf: true,
                eventTime: eventTime,
                readingUpdateSource: updateSource
            )
        }
    }
}

/// 单页：后台降采样解码，按图片比例占满屏宽。
private struct LocalComicPageView: View {
    let url: URL
    let aspectRatio: CGFloat
    let pixels: CGSize
    let onImageDisplayed: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Color.black
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView().tint(.white)
                }
            }
        .task(id: pixels) {
            guard pixels.width > 0, pixels.height > 0 else { return }
            let measurement = ReaderPerformance.begin("LocalComicPageDecode")
            defer { ReaderPerformance.end("LocalComicPageDecode", id: measurement) }
            guard let decoded = await DisplayImageDecoder.shared.image(contentsOfFile: url.path,
                identity: "local-comic", size: pixels, scale: 1, sizing: .fit), !Task.isCancelled else { return }
            image = decoded
            onImageDisplayed()
        }
        .onDisappear { image = nil }
        .accessibilityLabel("漫画页")
    }
}

private struct LocalComicPageFrames: PreferenceKey {
    static let defaultValue: [LocalComicPages.Anchor: CGRect] = [:]
    static func reduce(value: inout [LocalComicPages.Anchor: CGRect], nextValue: () -> [LocalComicPages.Anchor: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// iOS 15-compatible one-shot correction after ScrollViewReader has materialized the saved page,
/// and shared UIKit 4-direction custom swipe gesture attachment on the enclosing scroll view.
/// Like BookshelfVerticalBounceProbe, only touches this view's enclosing scroll view.
private struct LocalComicOffsetRestorer: UIViewRepresentable {
    let adjustment: CGFloat?
    let allowsCustomSwipeGestures: Bool
    let onSwipeHintChange: (ReaderSwipeGestureHintState?) -> Void
    let onCustomSwipeGesture: (ReaderSwipeDirection, ReaderSwipeGestureAction) -> Void
    let onAttach: (UIScrollView) -> Void
    let completion: () -> Void
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {
        view.adjustment = adjustment
        view.onAttach = onAttach
        view.completion = completion
        view.updateCustomSwipe(
            isEnabled: allowsCustomSwipeGestures,
            onHintChange: onSwipeHintChange,
            onTrigger: onCustomSwipeGesture
        )
        view.applyWhenAttached()
    }
    final class Probe: UIView {
        var adjustment: CGFloat?
        var onAttach: ((UIScrollView) -> Void)?
        var completion: (() -> Void)?
        private var applied = false
        private var displayLink: CADisplayLink?
        private weak var scrollView: UIScrollView?
        private weak var gestureScrollView: UIScrollView?
        private let customSwipeController = ReaderCustomSwipeGestureController(scope: .comic)
        private var targetY: CGFloat = 0
        private var stableFrames = 0
        private var remainingFrames = 60

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                stop()
                customSwipeController.detach()
                gestureScrollView = nil
            } else {
                attachCustomSwipeIfNeeded()
                applyWhenAttached()
            }
        }

        func updateCustomSwipe(
            isEnabled: Bool,
            onHintChange: @escaping (ReaderSwipeGestureHintState?) -> Void,
            onTrigger: @escaping (ReaderSwipeDirection, ReaderSwipeGestureAction) -> Void
        ) {
            customSwipeController.supportedActions = ReaderSwipeGestureConfiguration.comicLocalSupportedActions
            customSwipeController.isEnabled = isEnabled
            customSwipeController.onHintChange = onHintChange
            customSwipeController.onTrigger = onTrigger
            attachCustomSwipeIfNeeded()
        }

        private func enclosingScrollView() -> UIScrollView? {
            var candidate = superview
            while let view = candidate {
                if let scroll = view as? UIScrollView { return scroll }
                candidate = view.superview
            }
            return nil
        }

        private func attachCustomSwipeIfNeeded() {
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, let scroll = self.enclosingScrollView() else { return }
                guard self.gestureScrollView !== scroll else { return }
                self.gestureScrollView = scroll
                self.onAttach?(scroll)
                self.customSwipeController.shouldReceiveTouch = { touch in
                    !ReaderCustomSwipeGestureController.isControlTouch(touch)
                }
                self.customSwipeController.shouldRequireFailureOfOther = { [weak scroll] other in
                    guard let scroll else { return false }
                    return other === scroll.panGestureRecognizer
                }
                self.customSwipeController.attach(to: scroll)
            }
        }

        private func stop() { displayLink?.invalidate(); displayLink = nil }
        private func finish() {
            applied = true
            stop()
            completion?()
        }

        func applyWhenAttached() {
            if adjustment == nil {
                applied = false
                stop()
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.applied, self.displayLink == nil,
                      let delta = self.adjustment, self.window != nil else { return }
                if let scroll = self.enclosingScrollView() {
                    guard !scroll.isDragging, !scroll.isTracking, !scroll.isDecelerating else { self.finish(); return }
                    self.scrollView = scroll
                    self.targetY = scroll.contentOffset.y + delta
                    self.stableFrames = 0
                    self.remainingFrames = 60
                    let link = CADisplayLink(target: self, selector: #selector(self.settlePosition))
                    self.displayLink = link
                    link.add(to: .main, forMode: .common)
                }
            }
        }

        @objc private func settlePosition() {
            guard let scroll = scrollView, window != nil, adjustment != nil else { stop(); return }
            guard !scroll.isDragging, !scroll.isTracking, !scroll.isDecelerating else { finish(); return }
            // ScrollViewReader may finish its page-top layout on a later frame. Keep the
            // final position until layout settles, then release control before user scrolling.
            let minimum = -scroll.adjustedContentInset.top
            let maximum = max(minimum, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            let target = min(max(targetY, minimum), maximum)
            if abs(scroll.contentOffset.y - target) < 0.5 {
                stableFrames += 1
            } else {
                stableFrames = 0
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
            }
            remainingFrames -= 1
            if stableFrames >= 3 || remainingFrames == 0 {
                finish()
            }
        }
    }
}

/// The fraction is persistence-only: updating it while dragging must not invalidate SwiftUI body.
private final class LocalComicReadingPosition {
    struct Confirmed {
        let chapter: Int
        let progression: Double
        let fraction: Double
    }

    var confirmed: Confirmed?
    var fraction: Double = 0
    var frames: [LocalComicPages.Anchor: CGRect] = [:]
    var viewportWidth: CGFloat = 0
    var viewportHeight: CGFloat = 0
    weak var scrollView: UIScrollView?
    private var openMeasurement: OSSignpostID?

    @MainActor var isScrolling: Bool {
        guard let scrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
    }

    func beginOpenMeasurement() {
        endOpenMeasurement(displayed: false)
        openMeasurement = ReaderPerformance.begin("LocalComicOpen")
    }

    func endOpenMeasurement(displayed: Bool) {
        guard let openMeasurement else { return }
        self.openMeasurement = nil
        if displayed { ReaderPerformance.event("LocalComicFirstVisibleImage") }
        ReaderPerformance.end("LocalComicOpen", id: openMeasurement)
    }
}
