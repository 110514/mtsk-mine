import Foundation
import Testing
@testable import mtsk

@Suite("Reader panel transition state")
struct ReaderPanelTransitionStateTests {
    @Test @MainActor func settingsReplacesProgressUntilExitCompletes() {
        var state = ReaderPanelTransitionState<String>()
        let initialHeight = state.bottomBarLayout.height
        #expect(state.bottomBarLayout.showsProgress)

        for panel in ["settings", "fonts", "settings"] {
            state.applyOpen(panel)
            #expect(!state.bottomBarLayout.showsProgress)
            #expect(state.bottomBarLayout.height == ReadingChromeStyle.toolbarHeight)
        }

        state.applyClose()
        #expect(!state.bottomBarLayout.showsProgress)
        state.retireRendered()
        #expect(state.bottomBarLayout.showsProgress)
        #expect(state.bottomBarLayout.height == initialHeight)
    }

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

    @Test func catalogZoomRequiresSystemSupportAndVisibleSource() {
        #expect(ReaderPanelPresentation.catalog(fromVisibleButton: true, zoomSupported: true) == .catalogZoom)
        #expect(ReaderPanelPresentation.catalog(fromVisibleButton: false, zoomSupported: true) == .overlay)
        #expect(ReaderPanelPresentation.catalog(fromVisibleButton: true, zoomSupported: false) == .overlay)
        #expect(ReaderPanelPresentation.catalog(fromVisibleButton: false, zoomSupported: false) == .overlay)
    }

    @Test @MainActor func zoomKeepsSourceUntilSystemDismisses() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("catalog", presentation: .catalogZoom)
        #expect(state.isZoomCatalogPresented)
        #expect(state.bottomBarLayout.showsProgress)
        // 交互取消时仍在展示，不能清掉目录。
        let cancelled = state.finishCatalogZoom()
        #expect(!cancelled)
        #expect(state.active == "catalog")

        state.isZoomCatalogPresented = false
        #expect(!state.isZoomCatalogPresented)
        #expect(state.usesCatalogZoom)
        #expect(state.rendered == "catalog")
        #expect(!state.shouldRetireRendered(token: state.transitionID))
        let finished = state.finishCatalogZoom()
        #expect(finished)
        #expect(!state.usesCatalogZoom)
        #expect(state.rendered == nil)
    }

    @Test func cancelledZoomRestoresCatalogWithoutAffectingOverlay() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("catalog", presentation: .catalogZoom)
        state.isZoomCatalogPresented = false
        state.isZoomCatalogPresented = true
        let finished = state.finishCatalogZoom()
        #expect(!finished)
        #expect(state.active == "catalog")
        #expect(state.isZoomCatalogPresented)

        state.applyOpen("catalog")
        state.isZoomCatalogPresented = false
        #expect(!state.usesCatalogZoom)
        #expect(state.isVisible)
        #expect(state.active == "catalog")
    }

    @Test func delayedZoomDismissalLeavesNextPanelIntact() {
        var state = ReaderPanelTransitionState<String>()
        state.applyOpen("catalog", presentation: .catalogZoom)
        state.applyClose()
        state.applyOpen("settings")
        state.isZoomCatalogPresented = false
        let finished = state.finishCatalogZoom()
        #expect(!finished)
        #expect(state.active == "settings")
        #expect(state.isVisible)
    }

    @Test func cleanupDelayShrinksWithReduceMotion() {
        #expect(ReaderPanelTransitionState<String>.cleanupDelayNanoseconds(reduceMotion: false) == 320_000_000)
        #expect(ReaderPanelTransitionState<String>.cleanupDelayNanoseconds(reduceMotion: true) == 120_000_000)
    }
}
