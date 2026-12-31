import Foundation
import Testing
@testable import mtsk

@Suite("Comic spread layout")
struct ComicSpreadLayoutTests {
    private func index(chapters: [Int], enabled: Bool = true, solo: Set<Int> = []) -> ComicSpreadIndex {
        ComicSpreadIndex(chapters: chapters, solo: { solo.contains($0) }, enabled: enabled)
    }

    @Test func disabledModeKeepsOneSourcePagePerScreen() {
        let layout = index(chapters: [0, 0, 0, 0], enabled: false)
        #expect(layout.groups == [0..<1, 1..<2, 2..<3, 3..<4])
        #expect(layout.screensBySource == [0, 1, 2, 3])
    }

    @Test func pairsStayInsideOneChapter() {
        let layout = index(chapters: [0, 0, 0, 1, 1])
        #expect(layout.groups == [0..<2, 2..<3, 3..<5])
        #expect(layout.screensBySource == [0, 0, 1, 2, 2])
    }

    @Test func soloCoverAndWidePagesBreakThePair() {
        let layout = index(chapters: [0, 0, 0, 0, 0], solo: [0, 2])
        #expect(layout.groups == [0..<1, 1..<2, 2..<3, 3..<5])
        #expect(layout.screensBySource == [0, 1, 2, 3, 3])
    }

    @Test func bothPagesOfAScreenPointAtTheSameScreen() {
        let layout = index(chapters: [0, 0, 0, 0])
        let screen = layout.screensBySource[3]
        #expect(layout.groups[screen] == 2..<4)
        // 锚点可以是同屏第二页：10、11 同屏时停在 11 仍属同一屏。
        #expect(layout.screensBySource[2] == screen)
    }

    @Test func emptyManifestHasNoScreens() {
        let layout = index(chapters: [])
        #expect(layout.groups.isEmpty)
        #expect(layout.screensBySource.isEmpty)
    }

    @Test func spreadModeNeedsLandscapeAndEnoughWidth() {
        let landscapePad = CGSize(width: 1024, height: 768)
        #expect(!ComicSpreadMode.single.usesSpreads(viewport: landscapePad))
        #expect(ComicSpreadMode.dual.usesSpreads(viewport: landscapePad))
        #expect(!ComicSpreadMode.dual.usesSpreads(viewport: CGSize(width: 768, height: 1024)))
        #expect(ComicSpreadMode.auto.usesSpreads(viewport: CGSize(width: 760, height: 500)))
        #expect(!ComicSpreadMode.auto.usesSpreads(viewport: CGSize(width: 759, height: 500)))
        // 竖屏再宽也单页：并排两页后每页反而更小。
        #expect(!ComicSpreadMode.dual.usesSpreads(viewport: CGSize(width: 600, height: 1000)))
    }

    /// 横屏并页不再要求 iPad：iPhone 横屏按窗口宽度进门槛。
    @Test func spreadModeWorksOnPhoneLandscape() {
        let phoneLandscape = CGSize(width: 844, height: 390)
        #expect(ComicSpreadMode.dual.usesSpreads(viewport: phoneLandscape))
        #expect(ComicSpreadMode.auto.usesSpreads(viewport: phoneLandscape))
        // 窄横屏（旧款小屏）仍不到双页门槛，显式选双页才并页。
        let compactLandscape = CGSize(width: 568, height: 320)
        #expect(!ComicSpreadMode.auto.usesSpreads(viewport: compactLandscape))
        #expect(!ComicSpreadMode.dual.usesSpreads(viewport: compactLandscape))
    }

    @Test func aspectFitUsesTheShorterConstraint() throws {
        let fitted = try #require(ComicReadingGeometry.aspectFit(
            CGSize(width: 200, height: 300), in: CGSize(width: 100, height: 50)
        ))
        #expect(abs(fitted.width - 100.0 / 3) < 0.001)
        #expect(abs(fitted.height - 50) < 0.001)
    }

    @Test func decodeDimensionRoundsUpTo64AndCapsTheLongestEdge() throws {
        let rounded = try #require(ComicReadingGeometry.decodeDimension(
            viewport: CGSize(width: 100, height: 50), scale: 2, source: CGSize(width: 200, height: 300)
        ))
        #expect(rounded == 128)
        let capped = try #require(ComicReadingGeometry.decodeDimension(
            viewport: CGSize(width: 2000, height: 2000), scale: 3, source: CGSize(width: 2000, height: 2000)
        ))
        #expect(capped == 4096)
    }

    @Test func longStripKeepsTheDecoderWidthSemantics() throws {
        let dimension = try #require(ComicReadingGeometry.decodeDimension(
            viewport: CGSize(width: 100, height: 50), scale: 2, source: CGSize(width: 100, height: 1000)
        ))
        #expect(dimension == 64)
    }

    @Test func unknownSourceFallsBackToViewportDemand() throws {
        let dimension = try #require(ComicReadingGeometry.decodeDimension(
            viewport: CGSize(width: 320, height: 480), scale: 2, source: nil
        ))
        #expect(dimension == 960)
        #expect(ComicReadingGeometry.decodeDimension(viewport: .zero, scale: 2, source: nil) == nil)
    }
}
