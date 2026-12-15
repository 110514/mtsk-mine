import Foundation

/// Finger-following page-turn decisions (pure, unit-tested).
///
/// The view owns the pixels (drag offset, animation); this policy owns the
/// release semantics: commit threshold, fling prediction, and what happens
/// when no neighbor page is rendered yet.
enum ReaderPageTurnPolicy {
    enum ReleaseOutcome: Equatable {
        /// A neighbor page is rendered: animate it in from the drag offset.
        case commitForward
        case commitBackward
        /// No neighbor rendered (chapter edge, pagination pending): fall back
        /// to the legacy turn path (sync-ensure, indicator, chapter load).
        /// Never silently swallows a chapter-crossing swipe.
        case legacyForward
        case legacyBackward
        /// Snap the dragged content back; touch nothing else.
        case cancel
    }

    /// Matches the tap detector: below this the gesture is still a tap.
    static let tapSlop: CGFloat = 10
    /// Above this ratio the gesture is vertical-dominant and must never
    /// become a page turn on release. The view locks this for the whole
    /// gesture; previews and release share the same verdict.
    static let directionLockRatio: CGFloat = 1.5
    /// Commit distance; enforces turning page only when dragged past halfway (50%).
    static func commitThreshold(containerWidth: CGFloat) -> CGFloat {
        max(24, max(containerWidth, 1) * 0.5)
    }
    /// Overscroll rubber-banding when nothing can turn that way.
    static let resistanceFactor: CGFloat = 0.25
    static let resistanceCap: CGFloat = 48

    /// Vertical-dominant drags are never page turns, even if the horizontal
    /// component alone would cross the commit threshold (e.g. dx=40, dy=200).
    static func isVerticalDominant(width: CGFloat, height: CGFloat) -> Bool {
        let ax = abs(width)
        let ay = abs(height)
        guard max(ax, ay) > tapSlop else { return false }
        return ay > ax * directionLockRatio
    }

    static func isVerticalDominant(translation: CGSize) -> Bool {
        isVerticalDominant(width: translation.width, height: translation.height)
    }

    static func decide(
        translation: CGFloat,
        predictedEndTranslation: CGFloat,
        containerWidth: CGFloat,
        hasForwardCandidate: Bool,
        hasBackwardCandidate: Bool
    ) -> ReleaseOutcome {
        let threshold = commitThreshold(containerWidth: containerWidth)
        if translation <= -threshold {
            return hasForwardCandidate ? .commitForward : .legacyForward
        }
        if translation >= threshold {
            return hasBackwardCandidate ? .commitBackward : .legacyBackward
        }
        return .cancel
    }

    /// Late-delivered page-appear callbacks must never move the visible
    /// selection. Appear closures capture their descriptor by value, so a
    /// transient view (e.g. page 0 rendered while selectedPageID was nil)
    /// can outlive the state that made it active (e.g. moveToLastPage after
    /// a backward chapter switch). Re-validate against live state at
    /// delivery time instead of trusting the captured flag.
    static func shouldDeliverPageAppear(
        appearingPageID: ReaderPageID,
        selectedPageID: ReaderPageID?,
        currentChapterID: String,
        currentPageIndex: Int
    ) -> Bool {
        if let selectedPageID {
            return appearingPageID == selectedPageID
        }
        return appearingPageID.chapterID == currentChapterID
            && appearingPageID.pageIndex == currentPageIndex
    }

    /// 相对最后一张已落定的页面计算目标，每次只渲染正在交接的两页。
    struct SlideTarget {
        private(set) var distance = 0
        private(set) var secondsPerPage: TimeInterval = 0.25
        private var lastTap: TimeInterval?

        mutating func tap(_ step: Int, at time: TimeInterval) {
            let interval = lastTap.map { time - $0 } ?? .infinity
            lastTap = time
            switch interval {
            case ..<0.11: secondsPerPage = 0.10
            case ..<0.16: secondsPerPage = 0.15
            case ..<0.24: secondsPerPage = 0.20
            default: secondsPerPage = 0.25
            }
            // 反向时先回到屏幕上的起始页，放弃尚未进入画面的目标。
            if distance * step < 0 {
                distance = 0
            } else {
                distance = ReaderPageTurnPolicy.accumulatedDelta(current: distance, step: step)
            }
        }

        mutating func landed(_ step: Int) { distance -= step }

        func duration(fractionRemaining: CGFloat) -> TimeInterval {
            max(1.0 / 120, secondsPerPage * Double(fractionRemaining))
        }
    }

    /// 由阅读会话持有，加载期间即使 SwiftUI 重建分页容器也不丢失请求。
    final class SlideChapterLoad {
        final class Request {
            let source: Int
            let step: Int
            var target: Int?
            var turns: SlideTarget
            fileprivate var succeeded = false
            fileprivate var resume: ((SlideTarget) -> Void)?

            init(source: Int, turns: SlideTarget) {
                self.source = source
                self.step = turns.distance.signum()
                self.turns = turns
            }
        }

        var pending: Request?

        func finish(_ request: Request, success: Bool) {
            guard pending === request else { return }
            guard success else { pending = nil; return }
            request.succeeded = true
            resumeIfReady(request)
        }

        func landed(_ request: Request, chapter: Int, page: Int, count: Int,
                    resume: @escaping (SlideTarget) -> Void) {
            guard pending === request else { return }
            guard chapter == request.target, count > 0,
                  page == (request.step > 0 ? 0 : count - 1) else { pending = nil; return }
            request.resume = resume
            resumeIfReady(request)
        }

        private func resumeIfReady(_ request: Request) {
            guard request.succeeded, let resume = request.resume else { return }
            pending = nil
            request.turns.landed(request.step)
            if request.turns.distance != 0 { resume(request.turns) }
        }
    }

    // MARK: - Rapid tap accumulation (动画未完成时的连点计数)

    /// 动画进行中相对翻页（点按下一页/上一页）的累计步数上限。足够大、
    /// 不会吞掉正常连点；足够小，避免手势卡住时排队无限跳页。
    static let maxPendingRelativeDelta = 4096

    enum RelativeDeltaLeg: Equatable {
        /// 章内整段步数一次跳完，队列清空。
        case goToPage(Int)
        /// 先落到章界页，剩余步数留待落地后继续（跨章续翻）。
        case goToPageKeepingRemainder(page: Int, remainder: Int)
        /// 已在章界页：跨入相邻章（或请求加载相邻章），剩余步数留待落地后继续。
        case crossChapter(remainder: Int)
        case none
    }

    /// 相对翻页步数累计：同向叠加、反向抵消，并封顶。
    static func accumulatedDelta(current: Int, step: Int) -> Int {
        let next = current + step
        return max(-maxPendingRelativeDelta, min(maxPendingRelativeDelta, next))
    }

    /// 把累计步数折算为本轮落地要走的一条腿。`currentPage` 是容器当前页
    /// （同章翻页时乐观值，见 MTSKReadPageContainer.gotoPageInternal）。
    static func relativeDeltaLeg(delta: Int, currentPage: Int, pageCount: Int) -> RelativeDeltaLeg {
        guard delta != 0, pageCount > 0 else { return .none }
        let current = max(0, min(currentPage, pageCount - 1))
        if delta > 0 {
            let remaining = pageCount - 1 - current
            if remaining <= 0 { return .crossChapter(remainder: delta - 1) }
            if delta <= remaining { return .goToPage(current + delta) }
            return .goToPageKeepingRemainder(page: pageCount - 1, remainder: delta - remaining)
        }
        if current <= 0 { return .crossChapter(remainder: delta + 1) }
        if -delta <= current { return .goToPage(current + delta) }
        return .goToPageKeepingRemainder(page: 0, remainder: delta + current)
    }

    /// Visual offset while dragging. Real candidates track the finger 1:1;
    /// missing neighbors get rubber-banded feedback instead of a dead stop.
    static func dragPreviewOffset(
        translation: CGFloat,
        hasCandidateInDragDirection: Bool
    ) -> CGFloat {
        guard !hasCandidateInDragDirection else { return translation }
        let capped = min(abs(translation), resistanceCap / resistanceFactor)
        return (translation >= 0 ? 1 : -1) * capped * resistanceFactor
    }
}
