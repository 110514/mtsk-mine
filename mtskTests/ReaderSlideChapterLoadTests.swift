import UIKit
import XCTest
@testable import mtsk

/// 平移连点跨到未预排章节：余量绑定在该次章节请求上，加载成功且目标边界页
/// 真正落定后才继续；加载失败或手动跳页时丢弃。
@MainActor
final class ReaderSlideChapterLoadTests: XCTestCase {
    @MainActor
    private final class ChapterEdgeDelegate: NSObject, MTSKReadPageContainerDelegate {
        var onNext: (() -> Void)?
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

        func pageContainerDidRequestPreviousChapter(_ container: MTSKReadPageContainer) {}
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
