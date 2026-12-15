import Foundation
import Testing
@testable import mtsk

@Suite("Reader panel transition state")
struct ReaderPanelTransitionStateTests {
    @Test func openSetsAllThreeStates() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("catalog")

        #expect(state.active == "catalog")
        #expect(state.rendered == "catalog")
        #expect(state.isVisible)
    }

    @Test func closeKeepsRenderedUntilTokenRetires() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("catalog")
        let token = state.applyClose()

        // 退场动画期间 rendered 必须还在（退出过渡要有对象可演）。
        #expect(state.active == nil)
        #expect(!state.isVisible)
        #expect(state.rendered == "catalog")
        #expect(state.shouldRetireRendered(token: token))

        state.retireRendered()
        #expect(state.rendered == nil)
    }

    @Test func reopenInvalidatesPendingRetire() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("settings")
        let token = state.applyClose()
        state.applyOpen("catalog")

        // 退场清理晚到时不能把刚重开的面板卸掉。
        #expect(!state.shouldRetireRendered(token: token))
        #expect(state.rendered == "catalog")
        #expect(state.isVisible)
    }

    @Test func closeAfterReopenRetiresWithNewToken() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("settings")
        _ = state.applyClose()
        state.applyOpen("catalog")
        let token = state.applyClose()

        #expect(state.shouldRetireRendered(token: token))
    }

    @Test func finishImmediatelyClearsEverything() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("catalog")
        let token = state.applyClose()
        state.finishImmediately()

        #expect(state.active == nil)
        #expect(state.rendered == nil)
        #expect(!state.isVisible)
        #expect(!state.shouldRetireRendered(token: token))
    }

    @Test func cleanupDelayShrinksWithReduceMotion() {
        #expect(ReaderPanelTransitionState<String>.cleanupDelayNanoseconds(reduceMotion: false) == 320_000_000)
        #expect(ReaderPanelTransitionState<String>.cleanupDelayNanoseconds(reduceMotion: true) == 120_000_000)
    }
}
