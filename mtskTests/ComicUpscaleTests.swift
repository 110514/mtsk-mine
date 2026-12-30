import Foundation
import Testing
@testable import mtsk

@Suite("Comic upscale tiling and color")
struct ComicUpscaleTests {
    @Test func planCoversEverySourcePixelExactlyOnce() throws {
        for (width, height) in [(1, 1), (7, 5), (240, 240), (481, 239), (1000, 1)] {
            let plan = try #require(ComicUpscalePlan.standard(sourceWidth: width, sourceHeight: height))
            var covered = Set<Int>()
            for tile in plan.tiles {
                #expect(tile.coreWidth > 0 && tile.coreHeight > 0)
                for y in tile.coreY..<(tile.coreY + tile.coreHeight) {
                    for x in tile.coreX..<(tile.coreX + tile.coreWidth) {
                        #expect(covered.insert(y * width + x).inserted)
                    }
                }
            }
            #expect(covered.count == width * height)
            #expect(plan.outputWidth == width * 2)
            #expect(plan.outputHeight == height * 2)
        }
    }

    @Test func interiorTilesCarryOverlapAndEdgesPad() throws {
        let plan = try #require(ComicUpscalePlan(sourceWidth: 700, sourceHeight: 700,
                                                 tileSize: 256, margin: 8, scale: 2))
        let first = try #require(plan.tiles.first)
        #expect(first.copyX == 0 && first.padX == 8)
        #expect(first.copyWidth == 248)
        let second = plan.tiles[1]
        #expect(second.padX == 0)
        #expect(second.copyX == 232)
        #expect(second.copyWidth == 256)
        for tile in plan.tiles {
            #expect(tile.padX + tile.copyWidth <= plan.tileSize)
            #expect(tile.padY + tile.copyHeight <= plan.tileSize)
        }
    }

    @Test func planRejectsInvalidOrOversizedInput() {
        #expect(ComicUpscalePlan.standard(sourceWidth: 0, sourceHeight: 10) == nil)
        #expect(ComicUpscalePlan(sourceWidth: 10, sourceHeight: 10, tileSize: 16, margin: 8, scale: 2) == nil)
        #expect(ComicUpscalePlan.standard(sourceWidth: 100_000, sourceHeight: 100_000) == nil)
        #expect(ComicUpscalePlan.standard(sourceWidth: 1, sourceHeight: 1) != nil)
    }

    @Test func fillTileInputZeroPadsBeyondTheImage() throws {
        let plan = try #require(ComicUpscalePlan(sourceWidth: 4, sourceHeight: 4,
                                                 tileSize: 32, margin: 8, scale: 2))
        let tile = try #require(plan.tiles.first)
        let luma = (0..<16).map { Float($0) }
        var input = [Float](repeating: -1, count: plan.tileSize * plan.tileSize)
        for index in input.indices { input[index] = 0 }
        #expect(plan.fillTileInput(tile, luma: luma, into: &input))
        #expect(input[8 * 32 + 8] == 0)
        #expect(input[11 * 32 + 11] == 15)
        #expect(input[0] == 0)
        #expect(input[7 * 32 + 7] == 0)
    }

    /// 用 2× 最近邻代替模型输出：整页画布应等于整图最近邻放大，验证裁切与回填对齐。
    @Test func placementAlignsAcrossSeams() throws {
        let width = 500
        let height = 320
        let plan = try #require(ComicUpscalePlan.standard(sourceWidth: width, sourceHeight: height))
        var luma = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                luma[y * width + x] = Float((x * 7 + y * 13) % 97) / 96
            }
        }
        var canvas = [Float](repeating: -1, count: plan.outputWidth * plan.outputHeight)
        var input = [Float](repeating: 0, count: plan.tileSize * plan.tileSize)
        for tile in plan.tiles {
            for index in input.indices { input[index] = 0 }
            #expect(plan.fillTileInput(tile, luma: luma, into: &input))
            let side = plan.tileOutputSize
            var output = [Float](repeating: 0, count: side * side)
            for y in 0..<side {
                for x in 0..<side {
                    output[y * side + x] = input[(y / 2) * plan.tileSize + (x / 2)]
                }
            }
            #expect(plan.place(tile, modelOutput: output, into: &canvas))
        }
        for y in 0..<plan.outputHeight {
            for x in 0..<plan.outputWidth {
                #expect(canvas[y * plan.outputWidth + x] == luma[(y / 2) * width + (x / 2)])
            }
        }
    }

    @Test func bt709RoundTripStaysWithinOneStep() throws {
        var rgba = [UInt8](repeating: 255, count: 64 * 4)
        var seed: UInt32 = 12345
        for index in 0..<64 {
            for channel in 0..<3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                rgba[index * 4 + channel] = UInt8(truncatingIfNeeded: seed >> 16)
            }
        }
        let planes = try #require(ComicUpscaleColor.planarYUV(rgba: rgba))
        let round = try #require(ComicUpscaleColor.interleavedRGBA(y: planes.y, cb: planes.cb, cr: planes.cr))
        #expect(round.count == rgba.count)
        for index in 0..<64 {
            for channel in 0..<3 {
                #expect(abs(Int(round[index * 4 + channel]) - Int(rgba[index * 4 + channel])) <= 1)
            }
            #expect(round[index * 4 + 3] == 255)
        }
    }

    @Test func lumaOfGrayMatchesValue() throws {
        let planes = try #require(ComicUpscaleColor.planarYUV(rgba: [128, 128, 128, 255, 0, 0, 0, 255]))
        #expect(abs(planes.y[0] - 128.0 / 255) < 0.001)
        #expect(abs(planes.cb[0]) < 0.001)
        #expect(abs(planes.cr[0]) < 0.001)
        #expect(abs(planes.y[1]) < 0.001)
        #expect(planes.cb.count == 2 && planes.cr.count == 2)
    }

    @Test func linearResampleDoublesWithHalfPixelCenters() throws {
        let doubled = try #require(ComicUpscaleColor.resampleLinear([0, 1], width: 2, height: 1, scale: 2))
        // 宽 2 高 1 放大 2× 得到 4×2：两行相同。
        #expect(doubled.count == 8)
        for row in 0..<2 {
            let base = row * 4
            #expect(abs(doubled[base] - 0) < 1e-6)
            #expect(abs(doubled[base + 1] - 0.25) < 1e-6)
            #expect(abs(doubled[base + 2] - 0.75) < 1e-6)
            #expect(abs(doubled[base + 3] - 1) < 1e-6)
        }
    }

    @Test func linearResampleKeepsConstantPlanesAndSinglePixels() throws {
        let constant = try #require(ComicUpscaleColor.resampleLinear([0.4, 0.4, 0.4, 0.4], width: 2, height: 2, scale: 2))
        #expect(constant.allSatisfy { abs($0 - 0.4) < 1e-6 })
        let single = try #require(ComicUpscaleColor.resampleLinear([0.7], width: 1, height: 1, scale: 2))
        #expect(single == [0.7, 0.7, 0.7, 0.7])
        #expect(ComicUpscaleColor.resampleLinear([0.7], width: 2, height: 1, scale: 2) == nil)
        #expect(ComicUpscaleColor.planarYUV(rgba: [1, 2, 3]) == nil)
    }
}
