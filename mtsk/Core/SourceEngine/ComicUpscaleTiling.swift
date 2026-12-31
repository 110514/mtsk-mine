//
//  ComicUpscaleTiling.swift
//  mtsk
//
//  P5 超分的分块规划：把源图切成固定尺寸的整块推理，记录每块的取样范围、
//  补边宽度和 2× 回填位置。只做整数几何，不依赖 Core ML 或 UIKit，
//  由 ComicUpscaleTests 用合成平面校验覆盖与拼缝。
//

import Foundation

/// 一块固定尺寸推理在源图中的取样范围与回填位置（像素，左上原点）。
struct ComicUpscaleTile: Equatable, Sendable {
    /// 这一块真正负责的源区域；相邻块在源像素上互不重叠。
    let coreX: Int
    let coreY: Int
    let coreWidth: Int
    let coreHeight: Int
    /// 参与推理的源区域（核心加两侧 overlap），已裁到图内。
    let copyX: Int
    let copyY: Int
    let copyWidth: Int
    let copyHeight: Int
    /// 源内容在模型输入中的偏移，即左、上补边宽度。
    let padX: Int
    let padY: Int
}

/// 整页增强的分块计划。同一计划同时服务取样、推理和回填。
struct ComicUpscalePlan: Equatable, Sendable {
    /// 首发模型 ArtCNN C4F32/C4F16 是 2× 亮度模型。
    static let supportedScale = 2
    /// 固定输入边长；转换工作流按同一值生成 Core ML 模型。
    static let defaultTileSize = 256
    /// 7 层 3×3 卷积的感受野约 ±7 px；快速档按此留 8 px，精细档在档位里给 16 px。
    static let defaultMargin = ComicUpscaleTier.fast.tileMargin
    /// 超出后回退普通图：按默认参数约 59 MP，大于现有单页解码预算。
    static let maximumTiles = 1024

    let sourceWidth: Int
    let sourceHeight: Int
    let tileSize: Int
    let margin: Int
    let scale: Int
    let tiles: [ComicUpscaleTile]

    var outputWidth: Int { sourceWidth * scale }
    var outputHeight: Int { sourceHeight * scale }
    var tileOutputSize: Int { tileSize * scale }
    /// 模型输出中核心区域的起点：每块核心都从补边之后开始。
    var cropOrigin: Int { margin * scale }

    /// 快速档的默认计划：既有调用方与分块单测沿用这一入口。
    static func standard(sourceWidth: Int, sourceHeight: Int) -> ComicUpscalePlan? {
        plan(sourceWidth: sourceWidth, sourceHeight: sourceHeight, tier: .fast)
    }

    /// 按档位生成计划：档位只改相邻块的重叠，tile 边长与倍率由模型决定。
    static func plan(sourceWidth: Int, sourceHeight: Int, tier: ComicUpscaleTier) -> ComicUpscalePlan? {
        ComicUpscalePlan(sourceWidth: sourceWidth, sourceHeight: sourceHeight,
                         tileSize: defaultTileSize, margin: tier.tileMargin, scale: supportedScale)
    }

    init?(sourceWidth: Int, sourceHeight: Int, tileSize: Int, margin: Int, scale: Int) {
        guard sourceWidth > 0, sourceHeight > 0, scale > 0,
              tileSize > margin * 2, margin >= 0 else { return nil }
        let coreSize = tileSize - margin * 2
        let columns = (sourceWidth + coreSize - 1) / coreSize
        let rows = (sourceHeight + coreSize - 1) / coreSize
        guard columns * rows <= ComicUpscalePlan.maximumTiles else { return nil }

        var tiles: [ComicUpscaleTile] = []
        tiles.reserveCapacity(columns * rows)
        var y = 0
        while y < sourceHeight {
            let coreHeight = min(coreSize, sourceHeight - y)
            var x = 0
            while x < sourceWidth {
                let coreWidth = min(coreSize, sourceWidth - x)
                // 模型输入第 0 列对应源图 x - margin；越界部分补零。
                let wantedX = x - margin
                let wantedY = y - margin
                let copyX = max(0, wantedX)
                let copyY = max(0, wantedY)
                let copyMaxX = min(sourceWidth, wantedX + tileSize)
                let copyMaxY = min(sourceHeight, wantedY + tileSize)
                tiles.append(ComicUpscaleTile(
                    coreX: x, coreY: y, coreWidth: coreWidth, coreHeight: coreHeight,
                    copyX: copyX, copyY: copyY,
                    copyWidth: max(0, copyMaxX - copyX),
                    copyHeight: max(0, copyMaxY - copyY),
                    padX: copyX - wantedX, padY: copyY - wantedY
                ))
                x += coreWidth
            }
            y += coreHeight
        }

        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        self.tileSize = tileSize
        self.margin = margin
        self.scale = scale
        self.tiles = tiles
    }

    /// 把源亮度按补边规则拷进模型输入；未覆盖的格子应预先清零。
    func fillTileInput(_ tile: ComicUpscaleTile, luma: [Float], into input: inout [Float]) -> Bool {
        guard luma.count == sourceWidth * sourceHeight, input.count == tileSize * tileSize,
              tile.padX >= 0, tile.padY >= 0,
              tile.padX + tile.copyWidth <= tileSize,
              tile.padY + tile.copyHeight <= tileSize,
              tile.copyX + tile.copyWidth <= sourceWidth,
              tile.copyY + tile.copyHeight <= sourceHeight else { return false }
        for row in 0..<tile.copyHeight {
            let source = (tile.copyY + row) * sourceWidth + tile.copyX
            let destination = (tile.padY + row) * tileSize + tile.padX
            for column in 0..<tile.copyWidth {
                input[destination + column] = luma[source + column]
            }
        }
        return true
    }

    /// 从一块模型输出中裁出核心区域，写到 2× 画布对应位置。
    func place(_ tile: ComicUpscaleTile, modelOutput: [Float], into canvas: inout [Float]) -> Bool {
        guard modelOutput.count == tileOutputSize * tileOutputSize,
              canvas.count == outputWidth * outputHeight,
              cropOrigin + tile.coreWidth * scale <= tileOutputSize,
              cropOrigin + tile.coreHeight * scale <= tileOutputSize else { return false }
        for row in 0..<tile.coreHeight * scale {
            let source = (cropOrigin + row) * tileOutputSize + cropOrigin
            let destination = (tile.coreY * scale + row) * outputWidth + tile.coreX * scale
            for column in 0..<tile.coreWidth * scale {
                canvas[destination + column] = modelOutput[source + column]
            }
        }
        return true
    }
}
