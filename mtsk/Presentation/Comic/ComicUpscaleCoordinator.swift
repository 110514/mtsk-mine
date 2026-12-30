//
//  ComicUpscaleCoordinator.swift
//  mtsk
//
//  快速超分的显示侧调度：普通图先上屏，这里在后台补一张增强图，就绪后交给调用方
//  原位替换。模型只加载一次，结果按「模型版本 + 页身份 + 源像素尺寸」缓存。
//

import UIKit

enum ComicUpscaleImage {
    /// 把显示用图片画进 8 位 RGBA（sRGB）缓冲，供亮度/色度拆分。
    static func rgba8(from image: UIImage) -> (bytes: [UInt8], width: Int, height: Int)? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0,
              width * height <= ComicUpscalePolicy.maximumSourcePixels else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            // 已经是源尺寸，避免再次插值。
            context.interpolationQuality = .none
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (bytes, width, height) : nil
    }

    /// 增强结果转回显示图片；scale 沿用原图，排版尺寸不变。
    static func image(fromRGBA bytes: [UInt8], width: Int, height: Int, scale: CGFloat) -> UIImage? {
        guard width > 0, height > 0, bytes.count == width * height * 4,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false,
                                    intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }
}

/// 串行执行整页增强，按页缓存结果。模型缺失时 `isAvailable` 恒为 false。
@MainActor
final class ComicUpscaleCoordinator {
    static let shared = ComicUpscaleCoordinator()

    private var model: ComicUpscaleModel?
    private var didLoadModel = false
    private let cache = NSCache<NSString, UIImage>()
    private var tasks: [String: Task<Void, Never>] = [:]

    private init() {
        cache.countLimit = 8
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    var isAvailable: Bool { loadedModel() != nil }

    /// 已完成的增强图；命中时引擎直接替换，不必再等一轮推理。
    func cachedImage(forPageID pageID: String, image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        return cache.object(forKey: key(pageID: pageID, width: cgImage.width, height: cgImage.height) as NSString)
    }

    /// 后台增强同一张已显示的图；完成回调在主线程，调用方自行核对页身份与开关。
    func enhance(image: UIImage, pageID: String, completion: @escaping (UIImage) -> Void) {
        guard let cgImage = image.cgImage,
              let plan = ComicUpscalePlan.standard(sourceWidth: cgImage.width, sourceHeight: cgImage.height),
              let model = loadedModel() else { return }
        let key = key(pageID: pageID, width: cgImage.width, height: cgImage.height)
        if let cached = cache.object(forKey: key as NSString) {
            completion(cached)
            return
        }
        guard tasks[key] == nil else { return }
        let scale = image.scale
        tasks[key] = Task { [weak self] in
            defer { self?.tasks[key] = nil }
            // 像素转换和推理都不占主线程；模型 actor 保证同一时刻只跑一块。
            let bytes = await Task.detached(priority: .utility) {
                ComicUpscaleImage.rgba8(from: image)
            }.value
            guard let bytes, !Task.isCancelled,
                  let output = try? await model.upscale(plan: plan, rgba: bytes.bytes,
                                                        isCancelled: { Task.isCancelled }),
                  !Task.isCancelled,
                  let enhanced = ComicUpscaleImage.image(fromRGBA: output, width: plan.outputWidth,
                                                         height: plan.outputHeight, scale: scale) else {
                return
            }
            self?.store(enhanced, key: key)
            completion(enhanced)
        }
    }

    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
    }

    private func store(_ image: UIImage, key: String) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        cache.setObject(image, forKey: key as NSString, cost: Int(max(pixels, 1)) * 4)
    }

    private func loadedModel() -> ComicUpscaleModel? {
        if !didLoadModel {
            didLoadModel = true
            model = ComicUpscaleModel.make()
        }
        return model
    }

    private func key(pageID: String, width: Int, height: Int) -> String {
        ComicUpscalePolicy.cacheKey(pageID: pageID, width: width, height: height)
    }
}
