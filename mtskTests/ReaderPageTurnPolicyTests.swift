import XCTest
@testable import mtsk

/// ReaderPageTurnPolicy: release semantics for finger-following turns.
/// Thresholds mirror the legacy swipe behavior; only the decision table is new.
final class ReaderPageTurnPolicyTests: XCTestCase {
    func testSlideLandsEveryPageOfBurst() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<5 { target.tap(1, at: Double(tap) * 0.08) }
        for expected in [4, 3, 2, 1, 0] {
            target.landed(1)
            XCTAssertEqual(target.distance, expected)
        }
    }

    func testSlideReversesToVisibleOriginThenContinuesBackward() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        target.tap(1, at: 0)
        target.tap(1, at: 0.08)
        target.tap(-1, at: 0.14)
        XCTAssertEqual(target.distance, 0)
        target.tap(-1, at: 0.20)
        XCTAssertEqual(target.distance, -1)
        target.landed(-1)
        XCTAssertEqual(target.distance, 0)
    }

    func testSlideDurationScalesWithRemainingDistanceAndTapInterval() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        target.tap(1, at: 0)
        XCTAssertEqual(target.duration(fractionRemaining: 1), 0.25)
        target.tap(1, at: 0.2)
        XCTAssertEqual(target.duration(fractionRemaining: 0.6), 0.12, accuracy: 0.001)
        target.tap(1, at: 0.33)
        XCTAssertEqual(target.duration(fractionRemaining: 1), 0.15)
        target.tap(1, at: 0.4)
        XCTAssertEqual(target.duration(fractionRemaining: 0.4), 0.04, accuracy: 0.001)
        XCTAssertGreaterThan(target.duration(fractionRemaining: 0), 0)
    }

    func testDelayedChapterLoadKeepsRemainingBurstTurns() {
        // 本章倒数第二页连点三次：第一次到本章末页，另两次要在下一章逐页落定。
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)
        XCTAssertEqual(target.distance, 2)

        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let request = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        request.target = 1
        load.pending = request
        // 加载成功可能早于目标章边界页在容器里落定。
        load.finish(request, success: true)
        XCTAssertTrue(load.pending === request)

        var resumed: [Int] = []
        load.landed(request, chapter: 1, page: 0, count: 2) { turns in
            resumed.append(turns.distance)
        }
        XCTAssertNil(load.pending)
        XCTAssertEqual(resumed, [1])
    }

    func testChapterLoadCanLandBeforeSuccessIsReported() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)
        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let request = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        request.target = 1
        load.pending = request

        var resumed: [Int] = []
        load.landed(request, chapter: 1, page: 0, count: 2) { resumed.append($0.distance) }
        XCTAssertTrue(load.pending === request)
        XCTAssertTrue(resumed.isEmpty)
        load.finish(request, success: true)
        XCTAssertNil(load.pending)
        XCTAssertEqual(resumed, [1])
    }

    func testChapterLoadFailureOrWrongLandingDropsRemainingTurns() {
        var target = ReaderPageTurnPolicy.SlideTarget()
        for tap in 0..<3 { target.tap(1, at: Double(tap) * 0.08) }
        target.landed(1)
        let load = ReaderPageTurnPolicy.SlideChapterLoad()
        let failed = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        failed.target = 1
        load.pending = failed
        load.finish(failed, success: false)
        XCTAssertNil(load.pending)

        let wrongPage = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        wrongPage.target = 1
        load.pending = wrongPage
        var resumed = false
        load.landed(wrongPage, chapter: 1, page: 1, count: 2) { _ in resumed = true }
        XCTAssertNil(load.pending)
        XCTAssertFalse(resumed)

        let wrongChapter = ReaderPageTurnPolicy.SlideChapterLoad.Request(source: 0, turns: target)
        wrongChapter.target = 1
        load.pending = wrongChapter
        load.finish(wrongChapter, success: true)
        load.landed(wrongChapter, chapter: 2, page: 0, count: 2) { _ in resumed = true }
        XCTAssertNil(load.pending)
        XCTAssertFalse(resumed)
    }

    func testThresholdScalesWithWidth() {
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 375), 187.5, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 200), 100, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 0), 24, accuracy: 0.001)
    }

    func testPastThresholdCommitsWhenCandidateExists() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -200, predictedEndTranslation: -200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .commitForward
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 200, predictedEndTranslation: 200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .commitBackward
        )
    }

    func testPastThresholdFallsBackWithoutCandidate() {
        // Chapter edge: never swallow the swipe, the legacy path (chapter
        // load, indicator) still owns it.
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -200, predictedEndTranslation: -200, containerWidth: 375,
                hasForwardCandidate: false, hasBackwardCandidate: true
            ),
            .legacyForward
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 200, predictedEndTranslation: 200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: false
            ),
            .legacyBackward
        )
    }

    func testShortDragCancels() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -10, predictedEndTranslation: -12, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -100, predictedEndTranslation: -100, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
    }

    func testFlingDoesNotBypassThresholdWhenUnderHalfway() {
        // 用户需求：过一半才翻页，不到就弹回来。滑动不到一半时即使有甩动预测速度也必须弹回取消。
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -20, predictedEndTranslation: -250, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 20, predictedEndTranslation: 250, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
    }

    func testPreviewTracksFingerWithCandidate() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.dragPreviewOffset(translation: -150, hasCandidateInDragDirection: true),
            -150,
            accuracy: 0.001
        )
    }

    func testPreviewRubberBandsWithoutCandidate() {
        let small = ReaderPageTurnPolicy.dragPreviewOffset(translation: -40, hasCandidateInDragDirection: false)
        XCTAssertEqual(small, -10, accuracy: 0.001)
        let capped = ReaderPageTurnPolicy.dragPreviewOffset(translation: -1000, hasCandidateInDragDirection: false)
        XCTAssertEqual(capped, -48, accuracy: 0.001)
        let positive = ReaderPageTurnPolicy.dragPreviewOffset(translation: 40, hasCandidateInDragDirection: false)
        XCTAssertEqual(positive, 10, accuracy: 0.001)
    }

    func testVerticalDominantDragIsNeverATurn() {
        // PR1: dx=40 alone would cross the 375pt threshold (30), but dy=200
        // locks the whole gesture as vertical: preview and release agree.
        XCTAssertTrue(ReaderPageTurnPolicy.isVerticalDominant(width: 40, height: 200))
        XCTAssertTrue(ReaderPageTurnPolicy.isVerticalDominant(width: -40, height: 200))
        XCTAssertTrue(
            ReaderPageTurnPolicy.isVerticalDominant(
                translation: CGSize(width: 40, height: 200)
            )
        )
    }

    func testHorizontalDragIsNotVertical() {
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: -120, height: 20))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 120, height: -20))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 0, height: 0))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 5, height: 5))
    }

    func testStaleAppearAfterMoveToLastPageIsSuppressed() {
        // PR1 regression: backward chapter switch. The transient page-0 view
        // (rendered while selectedPageID was nil) outlives moveToLastPage;
        // its late appear must not yank the selection back to page 0.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 0),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                currentChapterID: "ch5",
                currentPageIndex: 14
            )
        )
    }

    func testAppearDeliversForCurrentlyActivePage() {
        // Initial appear before pagination settles: no selection yet, page 0
        // is current.
        XCTAssertTrue(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 0),
                selectedPageID: nil,
                currentChapterID: "ch5",
                currentPageIndex: 0
            )
        )
        // The selected page's own appear after a committed turn.
        XCTAssertTrue(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                currentChapterID: "ch5",
                currentPageIndex: 14
            )
        )
    }

    // MARK: - Rapid tap accumulation regression
    // 快速连续点按翻页：动画未完成时点按按净步数累计，落地一次合并；
    // 单槽覆盖会把连点吞掉（进度不动），累计封顶防止队列无限膨胀。

    func testRelativeDeltaAccumulatesAndCancels() {
        var delta = 0
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: 1)
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: 1)
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: 1)
        XCTAssertEqual(delta, 3)
        // 反向点按抵消，不额外动画化。
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: -1)
        XCTAssertEqual(delta, 2)
        delta = ReaderPageTurnPolicy.accumulatedDelta(current: delta, step: -2)
        XCTAssertEqual(delta, 0)
    }

    func testRelativeDeltaIsCapped() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.accumulatedDelta(
                current: ReaderPageTurnPolicy.maxPendingRelativeDelta, step: 1
            ),
            ReaderPageTurnPolicy.maxPendingRelativeDelta
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.accumulatedDelta(
                current: -ReaderPageTurnPolicy.maxPendingRelativeDelta, step: -1
            ),
            -ReaderPageTurnPolicy.maxPendingRelativeDelta
        )
    }

    func testRelativeDeltaLegJumpsWithinChapter() {
        // 一次动画内 4 连点：落地直接跳 4 页，不再逐页排队。
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 4, currentPage: 2, pageCount: 20),
            .goToPage(6)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: -3, currentPage: 9, pageCount: 20),
            .goToPage(6)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 0, currentPage: 2, pageCount: 20),
            .none
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 1, currentPage: 0, pageCount: 0),
            .none
        )
    }

    func testRelativeDeltaLegKeepsRemainderAtChapterEdge() {
        // Forward burst runs past the last page: land on it, keep remainder.
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 7, currentPage: 16, pageCount: 20),
            .goToPageKeepingRemainder(page: 19, remainder: 4)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: -7, currentPage: 3, pageCount: 20),
            .goToPageKeepingRemainder(page: 0, remainder: -4)
        )
    }

    func testRelativeDeltaLegCrossesChapterFromEdge() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 3, currentPage: 19, pageCount: 20),
            .crossChapter(remainder: 2)
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: -2, currentPage: 0, pageCount: 20),
            .crossChapter(remainder: -1)
        )
        // 恰好落到章界页也算整段跳完，不跨章。
        XCTAssertEqual(
            ReaderPageTurnPolicy.relativeDeltaLeg(delta: 3, currentPage: 16, pageCount: 20),
            .goToPage(19)
        )
    }

    func testAppearSuppressedForSupersededTurn() {
        // Two fast turns: the first target's late appear must not win over
        // the second committed selection.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 3),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 4),
                currentChapterID: "ch5",
                currentPageIndex: 4
            )
        )
        // Appear from another chapter's view while unselected.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch6", pageIndex: 0),
                selectedPageID: nil,
                currentChapterID: "ch5",
                currentPageIndex: 0
            )
        )
    }
}
