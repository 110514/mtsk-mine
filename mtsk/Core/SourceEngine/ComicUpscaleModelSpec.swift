//
//  ComicUpscaleModelSpec.swift
//  mtsk
//
//  超分可选模型的目录。三个 Real-ESRGAN 权重同属 SRVGGNetCompact：三通道、原生 4×，
//  差别只在卷积层数与训练数据（animevideov3 16 组，general-x4v3 与 general-wdn-x4v3
//  32 组），所以规格只描述这几处差异：包内资源名、tile 边长与相邻块重叠。
//  设置里存的是 id，可用性与缓存指纹都按规格走。
//

import Foundation

struct ComicUpscaleModelSpec: Equatable, Sendable, Identifiable {
    /// 设置值与缓存指纹里的稳定标识；改名会让旧结果全部失效。
    let id: String
    /// 设置面板里的名字。
    let title: String
    /// 面板里的一行说明：讲清取向，别让人以为「动画」限制了用途。
    let summary: String
    /// 包内资源名：转换工作流的产物同名，编译好的 .mlmodelc 与 .mlpackage 都可。
    let resourceName: String
    /// 固定输入边长；转换时按同一值生成，模型自己的输入约束必须与它一致。
    let tileSize: Int
    /// 快速档的相邻块重叠像素。
    let fastMargin: Int
    /// 精细档的相邻块重叠像素。
    let fineMargin: Int

    /// 分块重叠按模型深度取：卷积层越多，边界影响越远，重叠加倍才不露接缝。
    func margin(for tier: ComicUpscaleTier) -> Int {
        switch tier {
        case .fast: return fastMargin
        case .fine: return fineMargin
        }
    }

    /// 模型是否随包提供。未编译的 .mlpackage 也算——首次加载在设备上编译一次。
    func isBundled(in bundle: Bundle = .main) -> Bool {
        bundle.url(forResource: resourceName, withExtension: "mlmodelc") != nil
            || bundle.url(forResource: resourceName, withExtension: "mlpackage") != nil
    }

    /// 随包提供的模型，按目录顺序；设置面板只列这些。
    static func bundled(in bundle: Bundle = .main) -> [ComicUpscaleModelSpec] {
        all.filter { $0.isBundled(in: bundle) }
    }

    static func spec(id: String) -> ComicUpscaleModelSpec? {
        all.first { $0.id == id }
    }
}

extension ComicUpscaleModelSpec {
    /// 动画线稿：16 组卷积、621,424 参数，三者里最省。
    static let anime = ComicUpscaleModelSpec(
        id: "animevideov3",
        title: "动画",
        summary: "针对动画线稿与平涂上色训练，参数最少、单页耗时最低。",
        resourceName: "RealESRGAN_animevideov3_fp16_tile256",
        tileSize: 256,
        fastMargin: 16,
        fineMargin: 24
    )

    /// 通用（弱降噪）：32 组卷积、1,213,296 参数，网点与写实线条更稳。
    static let general = ComicUpscaleModelSpec(
        id: "general-x4v3",
        title: "通用",
        summary: "通用素材训练，网点与写实线条更稳；降噪较轻，保留纸张纹理。",
        resourceName: "RealESRGAN_general_x4v3_fp16_tile256",
        tileSize: 256,
        fastMargin: 24,
        fineMargin: 32
    )

    /// 通用（带降噪）：参数与通用相同，训练时加了降噪，扫描件的噪点更平。
    static let generalDenoise = ComicUpscaleModelSpec(
        id: "general-wdn-x4v3",
        title: "通用降噪",
        summary: "在通用素材上加强降噪，适合扫描件与压缩痕迹明显的图；细节会被抹平一些。",
        resourceName: "RealESRGAN_general_wdn_x4v3_fp16_tile256",
        tileSize: 256,
        fastMargin: 24,
        fineMargin: 32
    )

    /// 目录顺序：设置面板按此排列。
    static let all: [ComicUpscaleModelSpec] = [.anime, .general, .generalDenoise]
    /// 没有指定、或指定的模型不在包内时的回落项。
    static let fallback = ComicUpscaleModelSpec.anime
    /// 设置键允许的取值。
    static let identifiers: Set<String> = Set(all.map(\.id))
}
