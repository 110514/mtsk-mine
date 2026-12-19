import UIKit
import UIKit.UIGestureRecognizerSubclass
import XCTest
@testable import mtsk

/// 平移连点跨到未预排章节：余量绑定在该次章节请求上，加载成功且目标边界页
/// 真正落定后才继续；加载失败或手动跳页时丢弃。
@MainActor
final class ReaderSlideChapterLoadTests: XCTestCase {
    private final class MockPageTurnPanGestureRecognizer: UIPanGestureRecognizer {
        private var mockState: UIGestureRecognizer.State = .possible
        var mockTranslation: CGPoint = .zero
        var mockVelocity: CGPoint = .zero

        override var state: UIGestureRecognizer.State {
            get { mockState }
            set { mockState = newValue }
        }

        override func translation(in view: UIView?) -> CGPoint { mockTranslation }
        override func velocity(in view: UIView?) -> CGPoint { mockVelocity }
    }
    @MainActor
    private final class ChapterEdgeDelegate: NSObject, MTSKReadPageContainerDelegate {
        var onNext: (() -> Void)?
        var onPrevious: (() -> Void)?
        var onReport: ((Int, Int) -> Void)?

        func pageContainer(
            _ container: MTSKReadPageContainer,
            didChangeToPageIndex pageIndex: Int,
            inChapter chapterIndex: Int
        ) {
            onReport?(chapterIndex, pageIndex)
        }

        func pageContainerDidRequestNextChapter(_ container: MTSKReadPageContainer) {
            onNext?()
        }

        func pageContainerDidRequestPreviousChapter(_ container: MTSKReadPageContainer) {
            onPrevious?()
        }
        func pageContainerDidTapCenter(_ container: MTSKReadPageContainer) {}
        func pageContainer(_ container: MTSKReadPageContainer, didSelectText text: String) {}
    }

    private var window: UIWindow!

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    func testBurstAcrossDelayedNextChapterResumesEveryTurn() {
        let (container, delegate) = makeSecondToLastPage()
        var remaining: Int?
        tripleTapAndWaitForChapter(container, delegate) { container, request in
            request.target = 1
            remaining = request.turns.distance
            container.slideLoad.finish(request, success: true)
        }
        // 三次点按：本章末页一步，下一章两页各一步。
        XCTAssertEqual(remaining, 2)
        XCTAssertNotNil(container.slideLoad.pending)
        XCTAssertEqual(container.currentChapterIndex, 0)
        XCTAssertEqual(container.currentPageIndex, 2)

        let finished = expectation(description: "remaining turns landed in chapter 2")
        delegate.onReport = { chapter, page in
            if chapter == 1, page == 1 { finished.fulfill() }
        }
        container.setChapterPages(
            models: models(chapter: 1, count: 3), chapterIndex: 1,
            initialPageIndex: 0, animated: false
        )
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(container.currentChapterIndex, 1)
        XCTAssertEqual(container.currentPageIndex, 1)
        XCTAssertNil(container.slideLoad.pending)
    }

    func testRemainingTurnsResumeWhenBoundaryLandsBeforeLoadSucceeds() {
        let (container, delegate) = makeSecondToLastPage()
        var requested: ReaderPageTurnPolicy.SlideChapterLoad.Request?
        tripleTapAndWaitForChapter(container, delegate) { _, request in
            request.target = 1
            requested = request
        }
        guard let request = requested else {
            XCTFail("missing next-chapter request")
            return
        }

        let boundaryLanded = expectation(description: "target chapter first page landed")
        delegate.onReport = { chapter, page in
            if chapter == 1, page == 0 { boundaryLanded.fulfill() }
        }
        container.setChapterPages(
            models: models(chapter: 1, count: 3), chapterIndex: 1,
            initialPageIndex: 0, animated: false
        )
        wait(for: [boundaryLanded], timeout: 5)
        // 尚未收到加载成功，不能提前扣掉余量，也不能继续翻页。
        XCTAssertTrue(container.slideLoad.pending === request)
        XCTAssertEqual(container.currentChapterIndex, 1)
        XCTAssertEqual(container.currentPageIndex, 0)

        let finished = expectation(description: "remaining turn resumed after success")
        delegate.onReport = { chapter, page in
            if chapter == 1, page == 1 { finished.fulfill() }
        }
        container.slideLoad.finish(request, success: true)
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(container.currentPageIndex, 1)
        XCTAssertNil(container.slideLoad.pending)
    }

    func testFailedChapterLoadDropsRemainingTurns() {
        let (container, delegate) = makeSecondToLastPage()
        tripleTapAndWaitForChapter(container, delegate) { container, request in
            request.target = 1
            container.slideLoad.finish(request, success: false)
        }
        XCTAssertNil(container.slideLoad.pending)
        XCTAssertEqual(container.currentChapterIndex, 0)
        XCTAssertEqual(container.currentPageIndex, 2)
        let settle = expectation(description: "no further turns after failure")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertEqual(container.currentChapterIndex, 0)
        XCTAssertEqual(container.currentPageIndex, 2)
    }

    func testManualJumpDropsPendingChapterTurns() {
        let (container, delegate) = makeSecondToLastPage()
        tripleTapAndWaitForChapter(container, delegate) { _, request in
            request.target = 1
        }
        XCTAssertNotNil(container.slideLoad.pending)

        let jumped = expectation(description: "manual jump landed")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 0 { jumped.fulfill() }
        }
        container.gotoPage(at: 0, animated: false)
        wait(for: [jumped], timeout: 5)
        XCTAssertNil(container.slideLoad.pending)

        // 即使旧章节请求稍后把下一章呈上来，也不能恢复已经丢弃的余量。
        let landed = expectation(description: "late chapter landed")
        delegate.onReport = { chapter, page in
            if chapter == 1, page == 0 { landed.fulfill() }
        }
        container.setChapterPages(
            models: models(chapter: 1, count: 3), chapterIndex: 1,
            initialPageIndex: 0, animated: false
        )
        wait(for: [landed], timeout: 5)
        let settle = expectation(description: "discarded turns stay discarded")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { settle.fulfill() }
        wait(for: [settle], timeout: 2)
        XCTAssertEqual(container.currentChapterIndex, 1)
        XCTAssertEqual(container.currentPageIndex, 0)
        XCTAssertNil(container.slideLoad.pending)
    }

    // MARK: - Reduce motion & chapter boundary integration

    func testPageCurlFollowSystemReduceMotionTogglesFallbackAndNativePans() {
        let container = MTSKReadPageContainer.create(turnPageType: 1)
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window = UIWindow(frame: frame)
        window.rootViewController = container
        window.makeKeyAndVisible()
        container.view.layoutIfNeeded()
        self.window = window

        container.systemReduceMotionOverride = true
        XCTAssertTrue(container.followsSystemReduceMotion)
        XCTAssertTrue(container.motionPolicy.effectiveReduceMotion)
        XCTAssertNotNil(container.pageTurnPanGesture)
        XCTAssertEqual(container.pageTurnPanGesture?.isEnabled, true)
        let builtInPans = container.gestureRecognizers.compactMap { $0 as? UIPanGestureRecognizer }
        XCTAssertTrue(builtInPans.allSatisfy { !$0.isEnabled })

        container.followsSystemReduceMotion = false
        XCTAssertFalse(container.motionPolicy.effectiveReduceMotion)
        XCTAssertNil(container.pageTurnPanGesture)
        XCTAssertTrue(builtInPans.allSatisfy(\.isEnabled))
        XCTAssertTrue(container.motionPolicy.animatesTapAndProgrammatic)

        container.pageTurnAnimationEnabled = false
        XCTAssertTrue(container.motionPolicy.animatesSwipes)
        XCTAssertFalse(container.motionPolicy.animatesTapAndProgrammatic)
        XCTAssertNil(container.pageTurnPanGesture)
    }

    func testLightWipeReduceMotionNeverAppliesTranslucentCrossfade() {
        let width: CGFloat = 390
        let height: CGFloat = 844
        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        scrollView.contentSize = CGSize(width: width * 3, height: height)
        scrollView.contentOffset = CGPoint(x: 200, y: 0)

        let leftPage = UIView(frame: CGRect(x: 50, y: 0, width: width, height: height))
        leftPage.addSubview(UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10)))
        let rightPage = UIView(frame: CGRect(x: 440, y: 0, width: width, height: height))
        rightPage.addSubview(UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 10)))
        scrollView.addSubview(leftPage)
        scrollView.addSubview(rightPage)

        let coordinator = MTSKLightWipeLayerCoordinator()
        // 正常模式下应为迁入页建立羽化遮罩
        coordinator.apply(
            in: scrollView,
            backgroundLuminance: 0.85,
            currentVisibleVCView: leftPage,
            reduceMotion: false
        )
        XCTAssertNotNil(rightPage.layer.mask)

        // 减弱动态效果下必须清除遮罩并保持双页不透明、无偏移，禁止整页半透明叠字
        coordinator.apply(
            in: scrollView,
            backgroundLuminance: 0.85,
            currentVisibleVCView: leftPage,
            reduceMotion: true
        )
        XCTAssertNil(leftPage.layer.mask)
        XCTAssertNil(rightPage.layer.mask)
        XCTAssertEqual(leftPage.layer.opacity, 1)
        XCTAssertEqual(rightPage.layer.opacity, 1)
        XCTAssertEqual(leftPage.transform, .identity)
        XCTAssertEqual(rightPage.transform, .identity)
        XCTAssertEqual(leftPage.layer.zPosition, 0)
        XCTAssertEqual(rightPage.layer.zPosition, 0)
    }

    func testEnablingReduceMotionCleansResidualPaperAndLightWipeEffects() {
        for mode in [MTSKReadPageContainer.paperTurnPageType, MTSKReadPageContainer.lightWipeTurnPageType] {
            let container = MTSKReadPageContainer.create(turnPageType: mode)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.rootViewController = container
            window.makeKeyAndVisible()
            container.view.layoutIfNeeded()
            self.window = window

            container.systemReduceMotionOverride = true
            container.followsSystemReduceMotion = false

            let scrollView = container.view.subviews.compactMap { $0 as? UIScrollView }.first
            let syntheticPage = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            syntheticPage.transform = CGAffineTransform(translationX: -120, y: 0)
            syntheticPage.layer.zPosition = 2
            syntheticPage.layer.shadowOpacity = 0.3
            syntheticPage.layer.opacity = 0.5
            scrollView?.addSubview(syntheticPage)

            container.followsSystemReduceMotion = true
            XCTAssertEqual(syntheticPage.transform, .identity)
            XCTAssertEqual(syntheticPage.layer.zPosition, 0)
            if mode == MTSKReadPageContainer.paperTurnPageType {
                XCTAssertEqual(syntheticPage.layer.shadowOpacity, 0)
                XCTAssertNil(syntheticPage.layer.shadowPath)
            } else {
                XCTAssertEqual(syntheticPage.layer.opacity, 1)
                XCTAssertNil(syntheticPage.layer.mask)
            }
        }
    }

    func testReducedMotionChapterBoundaryRequestsAndCachedAdvance() {
        let container = MTSKReadPageContainer.create(turnPageType: 1)
        container.systemReduceMotionOverride = true
        let delegate = ChapterEdgeDelegate()
        container.pageDelegate = delegate
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = container
        window.makeKeyAndVisible()
        container.view.layoutIfNeeded()
        self.window = window

        let landed = expectation(description: "single-page chapter landed")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 0 { landed.fulfill() }
        }
        container.setChapterPages(models: models(chapter: 0, count: 1), chapterIndex: 0, initialPageIndex: 0, animated: false)
        wait(for: [landed], timeout: 5)
        delegate.onReport = nil

        let prevRequested = expectation(description: "previous chapter requested when uncached")
        delegate.onPrevious = { prevRequested.fulfill() }
        container.gotoPreviousPage(animated: false)
        wait(for: [prevRequested], timeout: 2)

        let nextRequested = expectation(description: "next chapter requested when uncached")
        delegate.onNext = { nextRequested.fulfill() }
        container.gotoNextPage(animated: false)
        wait(for: [nextRequested], timeout: 2)

        container.setAdjacentPages([1: models(chapter: 1, count: 2)])
        let advanced = expectation(description: "advanced into cached next chapter page 0")
        delegate.onReport = { chapter, page in
            if chapter == 1, page == 0 { advanced.fulfill() }
        }
        container.gotoNextPage(animated: false)
        wait(for: [advanced], timeout: 5)
        XCTAssertEqual(container.currentChapterIndex, 1)
        XCTAssertEqual(container.currentPageIndex, 0)
    }

    func testLightWipeLayoutDuringProgrammaticTurnPreservesProgrammaticState() {
        let container = MTSKReadPageContainer.create(turnPageType: MTSKReadPageContainer.lightWipeTurnPageType)
        container.systemReduceMotionOverride = false
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = container
        window.makeKeyAndVisible()
        container.view.layoutIfNeeded()
        self.window = window

        let dummyTarget = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        container.lightWipeCoordinator.programmaticDirection = .forward
        container.lightWipeCoordinator.programmaticTargetVCView = dummyTarget

        // 正常动画期间重新布局不应清除程序化翻页方向与目标视图
        container.viewDidLayoutSubviews()
        container.updatePageTurnInteraction()
        XCTAssertEqual(container.lightWipeCoordinator.programmaticDirection, .forward)
        XCTAssertTrue(container.lightWipeCoordinator.programmaticTargetVCView === dummyTarget)

        // 切换进入减弱动态效果时必须清理
        container.systemReduceMotionOverride = true
        XCTAssertNil(container.lightWipeCoordinator.programmaticDirection)
        XCTAssertNil(container.lightWipeCoordinator.programmaticTargetVCView)
    }

    func testReducedMotionPanGestureDispatchesInChapterAndBoundaryPageTurns() {
        let container = MTSKReadPageContainer.create(turnPageType: 1)
        container.systemReduceMotionOverride = true
        let delegate = ChapterEdgeDelegate()
        container.pageDelegate = delegate
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = container
        window.makeKeyAndVisible()
        container.view.layoutIfNeeded()
        self.window = window

        guard let fallbackPan = container.pageTurnPanGesture else {
            return XCTFail("Expected fallback pageTurnPanGesture in reduced-motion pageCurl mode")
        }
        XCTAssertTrue(fallbackPan.isEnabled)
        XCTAssertTrue(fallbackPan.delegate === container)
        XCTAssertEqual(fallbackPan.maximumNumberOfTouches, 1)

        let initialLanded = expectation(description: "chapter 0 page 0 landed")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 0 { initialLanded.fulfill() }
        }
        container.setChapterPages(models: models(chapter: 0, count: 3), chapterIndex: 0, initialPageIndex: 0, animated: false)
        wait(for: [initialLanded], timeout: 5)
        delegate.onReport = nil

        let pan = MockPageTurnPanGestureRecognizer()
        func sendSwipe(points: [(CGPoint, CGPoint)], endState: UIGestureRecognizer.State = .ended) {
            guard let first = points.first else { return }
            pan.mockTranslation = first.0
            pan.mockVelocity = first.1
            pan.state = .began
            container.handlePageTurnPan(pan)
            for point in points.dropFirst().dropLast() {
                pan.mockTranslation = point.0
                pan.mockVelocity = point.1
                pan.state = .changed
                container.handlePageTurnPan(pan)
            }
            let last = points.last ?? first
            pan.mockTranslation = last.0
            pan.mockVelocity = last.1
            pan.state = endState
            container.handlePageTurnPan(pan)
        }

        // 1. 首页未缓存上一章时向后滑应请求上一章
        let prevRequested = expectation(description: "previous chapter requested via pan")
        delegate.onPrevious = { prevRequested.fulfill() }
        sendSwipe(points: [(CGPoint(x: 10, y: 0), .zero), (CGPoint(x: 70, y: 0), .zero)])
        wait(for: [prevRequested], timeout: 2)
        delegate.onPrevious = nil

        // 2. 短距离快速滑动（-40pt @ -520pt/s）应翻到第 1 页
        let fastLanded = expectation(description: "fast short swipe turned 0 -> 1")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 1 { fastLanded.fulfill() }
        }
        sendSwipe(points: [(CGPoint(x: -10, y: 0), CGPoint(x: -400, y: 0)), (CGPoint(x: -40, y: 0), CGPoint(x: -520, y: 0))])
        wait(for: [fastLanded], timeout: 5)
        delegate.onReport = nil

        // 3. 慢滑（-70pt @ 0pt/s）应翻到第 2 页
        let slowLanded = expectation(description: "slow swipe turned 1 -> 2")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 2 { slowLanded.fulfill() }
        }
        sendSwipe(points: [(CGPoint(x: -10, y: 0), .zero), (CGPoint(x: -70, y: 0), .zero)])
        wait(for: [slowLanded], timeout: 5)
        delegate.onReport = nil

        // 4. 未达阈值、反向回拖、取消手势都不得翻页
        sendSwipe(points: [(CGPoint(x: -5, y: 0), .zero), (CGPoint(x: -10, y: 0), .zero)])
        sendSwipe(points: [
            (CGPoint(x: -20, y: 0), .zero),
            (CGPoint(x: -120, y: 0), .zero),
            (CGPoint(x: -65, y: 0), CGPoint(x: 300, y: 0))
        ])
        sendSwipe(points: [(CGPoint(x: -20, y: 0), .zero), (CGPoint(x: -100, y: 0), .zero)], endState: .cancelled)
        XCTAssertEqual(container.currentChapterIndex, 0)
        XCTAssertEqual(container.currentPageIndex, 2)

        // 5. 末页未缓存下一章时向前滑应请求下一章
        let nextRequested = expectation(description: "next chapter requested via pan")
        delegate.onNext = { nextRequested.fulfill() }
        sendSwipe(points: [(CGPoint(x: -10, y: 0), .zero), (CGPoint(x: -70, y: 0), .zero)])
        wait(for: [nextRequested], timeout: 2)
        delegate.onNext = nil

        // 6. 注入下一章缓存后滑动应无缝跨到下一章第 0 页，再回滑回到本章末页
        container.setAdjacentPages([1: models(chapter: 1, count: 2)])
        let nextChapterLanded = expectation(description: "pan crossed into cached chapter 1 page 0")
        delegate.onReport = { chapter, page in
            if chapter == 1, page == 0 { nextChapterLanded.fulfill() }
        }
        sendSwipe(points: [(CGPoint(x: -10, y: 0), .zero), (CGPoint(x: -70, y: 0), .zero)])
        wait(for: [nextChapterLanded], timeout: 5)
        delegate.onReport = nil

        let backChapterLanded = expectation(description: "pan crossed back into chapter 0 page 2")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 2 { backChapterLanded.fulfill() }
        }
        sendSwipe(points: [(CGPoint(x: 10, y: 0), .zero), (CGPoint(x: 70, y: 0), .zero)])
        wait(for: [backChapterLanded], timeout: 5)
        XCTAssertEqual(container.currentChapterIndex, 0)
        XCTAssertEqual(container.currentPageIndex, 2)
    }

    func testReducedMotionPanCancelAndSubThresholdEndFlushDeferredBoundaryRefresh() {
        func makeSinglePageReducedMotionContainer() -> MTSKReadPageContainer {
            let container = MTSKReadPageContainer.create(turnPageType: 1)
            container.systemReduceMotionOverride = true
            let delegate = ChapterEdgeDelegate()
            container.pageDelegate = delegate
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
            window.rootViewController = container
            window.makeKeyAndVisible()
            container.view.layoutIfNeeded()
            self.window = window

            let landed = expectation(description: "single-page chapter landed")
            delegate.onReport = { chapter, page in
                if chapter == 0, page == 0 { landed.fulfill() }
            }
            container.setChapterPages(models: models(chapter: 0, count: 1), chapterIndex: 0, initialPageIndex: 0, animated: false)
            wait(for: [landed], timeout: 5)
            delegate.onReport = nil
            return container
        }

        // 取消手势时应冲刷延迟的下一章边界刷新
        let cancelContainer = makeSinglePageReducedMotionContainer()
        let cancelPan = MockPageTurnPanGestureRecognizer()
        cancelPan.mockTranslation = CGPoint(x: -10, y: 0)
        cancelPan.mockVelocity = .zero
        cancelPan.state = .began
        cancelContainer.handlePageTurnPan(cancelPan)
        cancelPan.mockTranslation = CGPoint(x: -30, y: 0)
        cancelPan.state = .changed
        cancelContainer.handlePageTurnPan(cancelPan)
        cancelContainer.setAdjacentPages([1: models(chapter: 1, count: 2)])
        XCTAssertTrue(cancelContainer.needsAdjacentBoundaryRefresh)

        cancelPan.state = .cancelled
        cancelContainer.handlePageTurnPan(cancelPan)
        let flushedCancel = expectation(description: "deferred boundary refresh flushed on cancel")
        DispatchQueue.main.async { flushedCancel.fulfill() }
        wait(for: [flushedCancel], timeout: 2)
        XCTAssertFalse(cancelContainer.needsAdjacentBoundaryRefresh)
        XCTAssertEqual(cancelContainer.currentChapterIndex, 0)
        XCTAssertEqual(cancelContainer.currentPageIndex, 0)

        // 未达阈值松手时应冲刷延迟的上一章边界刷新且不翻页
        let shortContainer = makeSinglePageReducedMotionContainer()
        let shortPan = MockPageTurnPanGestureRecognizer()
        shortPan.mockTranslation = CGPoint(x: -5, y: 0)
        shortPan.mockVelocity = .zero
        shortPan.state = .began
        shortContainer.handlePageTurnPan(shortPan)
        shortContainer.setAdjacentPages([-1: models(chapter: -1, count: 2)])
        XCTAssertTrue(shortContainer.needsAdjacentBoundaryRefresh)

        shortPan.mockTranslation = CGPoint(x: -10, y: 0)
        shortPan.state = .ended
        shortContainer.handlePageTurnPan(shortPan)
        let flushedSubThreshold = expectation(description: "deferred boundary refresh flushed on sub-threshold end")
        DispatchQueue.main.async { flushedSubThreshold.fulfill() }
        wait(for: [flushedSubThreshold], timeout: 2)
        XCTAssertFalse(shortContainer.needsAdjacentBoundaryRefresh)
        XCTAssertEqual(shortContainer.currentChapterIndex, 0)
        XCTAssertEqual(shortContainer.currentPageIndex, 0)
    }

    // MARK: - Helpers

    private func makeContainer() -> MTSKReadPageContainer {
        let container = MTSKReadPageContainer.create(turnPageType: 0)
        container.pageTurnAnimationEnabled = true
        let frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
            window.frame = frame
        } else {
            window = UIWindow(frame: frame)
        }
        window.rootViewController = container
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        container.view.layoutIfNeeded()
        self.window = window
        return container
    }

    private func makeSecondToLastPage() -> (MTSKReadPageContainer, ChapterEdgeDelegate) {
        let container = makeContainer()
        let delegate = ChapterEdgeDelegate()
        container.pageDelegate = delegate
        let landed = expectation(description: "initial second-to-last page landed")
        delegate.onReport = { chapter, page in
            if chapter == 0, page == 1 { landed.fulfill() }
        }
        container.setChapterPages(
            models: models(chapter: 0, count: 3), chapterIndex: 0,
            initialPageIndex: 1, animated: false
        )
        wait(for: [landed], timeout: 5)
        delegate.onReport = nil
        return (container, delegate)
    }

    private func tripleTapAndWaitForChapter(
        _ container: MTSKReadPageContainer,
        _ delegate: ChapterEdgeDelegate,
        _ onRequest: @escaping (MTSKReadPageContainer, ReaderPageTurnPolicy.SlideChapterLoad.Request) -> Void
    ) {
        let requested = expectation(description: "next chapter requested")
        delegate.onNext = { [weak container] in
            guard let container, let request = container.slideLoad.pending else { return }
            onRequest(container, request)
            requested.fulfill()
        }
        // 同一轮 RunLoop 连续触发，全部发生在首段动画结束之前。
        container.turnByTap(1)
        container.turnByTap(1)
        container.turnByTap(1)
        wait(for: [requested], timeout: 5)
    }

    private func models(chapter: Int, count: Int) -> [MTSKPageViewModel] {
        (0..<count).map { page in
            MTSKPageViewModel(
                chapterIndex: chapter,
                chapterTitle: "第\(chapter + 1)章",
                pageIndex: page,
                totalPages: count,
                attributedString: NSAttributedString(string: "chapter \(chapter) page \(page)")
            )
        }
    }
}
