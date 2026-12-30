import Foundation
import Testing
@testable import mtsk

@Suite("Comic upscale policy")
struct ComicUpscalePolicyTests {
    @Test func lowResolutionSourceIsEnhanced() {
        // 720 / 1284 ≈ 0.56，低于 0.85。
        #expect(ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 720, height: 1080), demand: 1284,
                                                 isNativeUnavailable: false))
    }

    @Test func sharpEnoughSourceIsLeftAlone() {
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 1092, height: 1600), demand: 1284,
                                                  isNativeUnavailable: false))
        #expect(ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 1090, height: 1600), demand: 1284,
                                                 isNativeUnavailable: false))
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 1600, height: 1092), demand: 1284,
                                                  isNativeUnavailable: false))
    }

    @Test func nativeUnavailablePagesAreSkipped() {
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 300, height: 400), demand: 1284,
                                                  isNativeUnavailable: true))
    }

    @Test func longStripsAreSkipped() {
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 400, height: 1200), demand: 2000,
                                                  isNativeUnavailable: false))
    }

    @Test func oversizedPagesAreSkipped() {
        // 4000×4000 是 16 MP，超过 8 MP 上限；其余条件都满足。
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 4000, height: 4000), demand: 8000,
                                                  isNativeUnavailable: false))
        #expect(ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 2000, height: 3000), demand: 5000,
                                                 isNativeUnavailable: false))
    }

    @Test func invalidInputsAreSkipped() {
        #expect(!ComicUpscalePolicy.shouldEnhance(source: .zero, demand: 1284, isNativeUnavailable: false))
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: 720, height: 1080), demand: 0,
                                                  isNativeUnavailable: false))
        #expect(!ComicUpscalePolicy.shouldEnhance(source: CGSize(width: .infinity, height: 10), demand: 1284,
                                                  isNativeUnavailable: false))
    }

    @Test func cacheKeyCarriesModelVersionAndPixelSize() {
        let key = ComicUpscalePolicy.cacheKey(pageID: "p12", width: 720, height: 1080)
        #expect(key.contains(ComicUpscalePolicy.modelVersion))
        #expect(key.contains("p12"))
        #expect(key.contains("720x1080"))
        #expect(key != ComicUpscalePolicy.cacheKey(pageID: "p12", width: 721, height: 1080))
        #expect(key != ComicUpscalePolicy.cacheKey(pageID: "p13", width: 720, height: 1080))
    }
}
