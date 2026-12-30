//
//  ComicUpscaleColor.swift
//  mtsk
//
//  P5 快速超分的色彩处理：BT.709 全范围亮度/色度拆分与合成，色度的 2×
//  双线性放大。模型只增强亮度，色度按上游 Inferencer 的做法先放大再合成。
//  纯数组运算，便于用合成数据做单测。
//

import Foundation

enum ComicUpscaleColor {
    // BT.709 全范围系数：Y = 0.2126R + 0.7152G + 0.0722B。
    private static let lumaR: Float = 0.2126
    private static let lumaG: Float = 0.7152
    private static let lumaB: Float = 0.0722
    private static let cbScale: Float = 1.8556
    private static let crScale: Float = 1.5748

    /// 8 位 RGBA（R、G、B、A 顺序，alpha 视为不透明）拆成三个亮度平面。
    static func planarYUV(rgba: [UInt8]) -> (y: [Float], cb: [Float], cr: [Float])? {
        guard !rgba.isEmpty, rgba.count % 4 == 0 else { return nil }
        let pixels = rgba.count / 4
        var y = [Float](repeating: 0, count: pixels)
        var cb = [Float](repeating: 0, count: pixels)
        var cr = [Float](repeating: 0, count: pixels)
        for index in 0..<pixels {
            let base = index * 4
            let red = Float(rgba[base]) / 255
            let green = Float(rgba[base + 1]) / 255
            let blue = Float(rgba[base + 2]) / 255
            let luma = lumaR * red + lumaG * green + lumaB * blue
            y[index] = luma
            cb[index] = (blue - luma) / cbScale
            cr[index] = (red - luma) / crScale
        }
        return (y, cb, cr)
    }

    /// 三个同尺寸平面合成 8 位 RGBA；色度按 BT.709 反算，alpha 固定 255。
    static func interleavedRGBA(y: [Float], cb: [Float], cr: [Float]) -> [UInt8]? {
        let pixels = y.count
        guard pixels > 0, cb.count == pixels, cr.count == pixels else { return nil }
        var rgba = [UInt8](repeating: 255, count: pixels * 4)
        for index in 0..<pixels {
            let luma = y[index]
            let red = luma + crScale * cr[index]
            let blue = luma + cbScale * cb[index]
            let green = (luma - lumaR * red - lumaB * blue) / lumaG
            let base = index * 4
            rgba[base] = byte(red)
            rgba[base + 1] = byte(green)
            rgba[base + 2] = byte(blue)
        }
        return rgba
    }

    /// 半像素中心的线性放大；单像素维退化为复制，边缘按重复取样。
    static func resampleLinear(_ plane: [Float], width: Int, height: Int, scale: Int) -> [Float]? {
        guard width > 0, height > 0, scale > 0, plane.count == width * height else { return nil }
        let outWidth = width * scale
        let outHeight = height * scale
        var horizontal = [Float](repeating: 0, count: outWidth * height)
        for row in 0..<height {
            let source = row * width
            for column in 0..<outWidth {
                let position = min(max((Float(column) + 0.5) / Float(scale) - 0.5, 0), Float(width - 1))
                let left = Int(position)
                let right = min(left + 1, width - 1)
                let weight = position - Float(left)
                horizontal[row * outWidth + column] =
                    plane[source + left] * (1 - weight) + plane[source + right] * weight
            }
        }
        var output = [Float](repeating: 0, count: outWidth * outHeight)
        for row in 0..<outHeight {
            let position = min(max((Float(row) + 0.5) / Float(scale) - 0.5, 0), Float(height - 1))
            let top = Int(position)
            let bottom = min(top + 1, height - 1)
            let weight = position - Float(top)
            let topRow = top * outWidth
            let bottomRow = bottom * outWidth
            let destination = row * outWidth
            for column in 0..<outWidth {
                output[destination + column] =
                    horizontal[topRow + column] * (1 - weight) + horizontal[bottomRow + column] * weight
            }
        }
        return output
    }

    private static func byte(_ value: Float) -> UInt8 {
        UInt8(min(max(value.isFinite ? value : 0, 0), 1) * 255 + 0.5)
    }
}
