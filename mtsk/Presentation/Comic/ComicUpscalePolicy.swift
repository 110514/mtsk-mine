//
//  ComicUpscalePolicy.swift
//  mtsk
//
//  快速超分的开关与判定：源图分辨率明显不足时才整页增强，长条和超面积页保持普通图。
//  纯函数，供分页引擎和单测共用。
//

import CoreGraphics
import Foundation

/// 快速超分开关；默认关闭，独立于翻页方式。
enum ComicUpscaleMode: String, CaseIterable, Identifiable {
    case off
    case fast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关闭"
        case .fast: return "快速"
        }
    }
}

enum ComicUpscalePolicy {
    /// 源长边低于显示需求的 85% 才增强；源图够清晰时直接显示。
    static let minimumSourceRatio: CGFloat = 0.85
    /// 整页增强的源像素上限，超过就保持普通图。
    static let maximumSourcePixels = 8_000_000
    /// 与在线解码一致：高宽比超过 2.5 视为长条，首发不整页增强。
    static let maximumAspectRatio: CGFloat = 2.5
    /// 缓存键里的模型版本：换模型或换 tile 参数时必须让旧结果失效。
    static let modelVersion = "artcnn-c4f32-fp16-tile256"

    /// source 是方向修正后的源像素尺寸，demand 是这次显示请求的像素档。
    static func shouldEnhance(source: CGSize, demand: CGFloat, isNativeUnavailable: Bool) -> Bool {
        guard !isNativeUnavailable,
              demand.isFinite, demand > 0,
              source.width.isFinite, source.height.isFinite,
              source.width > 0, source.height > 0 else { return false }
        let longest = max(source.width, source.height)
        guard longest < demand * minimumSourceRatio else { return false }
        guard source.height / source.width <= maximumAspectRatio,
              source.width / source.height <= maximumAspectRatio else { return false }
        guard source.width * source.height <= CGFloat(maximumSourcePixels) else { return false }
        return true
    }

    static func cacheKey(pageID: String, width: Int, height: Int) -> String {
        "\(modelVersion)|\(pageID)|\(width)x\(height)"
    }
}
