//
//  ComicUpscaleModel.swift
//  mtsk
//
//  P5 快速档的 Core ML 封装：按 ComicUpscalePlan 分块增强亮度，色度放大后合成。
//  模型缺失或输入边长与计划不符时 `make` 返回 nil，调用方保持普通图，
//  设置页也不显示快速档，避免出现一个打开没反应的开关。
//

import CoreML
import Foundation

enum ComicUpscaleError: Error {
    case invalidInput
    case predictionFailed
}

actor ComicUpscaleModel {
    /// 与转换工作流产物同名；Xcode 把 .mlpackage 编译成 .mlmodelc 放进包内。
    static let resourceName = "ArtCNN_C4F32_fp16_tile256"

    nonisolated let plan: ComicUpscalePlan

    private let model: MLModel
    private let inputName: String
    private let outputName: String
    private let inputCapacity: Int
    private let outputCapacity: Int
    private var inputBuffer: [Float]
    private var outputBuffer: [Float]

    /// 模型是否随包提供；用于可用性门控。
    static func isBundled(_ bundle: Bundle = .main) -> Bool {
        bundle.url(forResource: resourceName, withExtension: "mlmodelc") != nil
    }

    /// 读取包内模型并核对输入边长；不可用时返回 nil。
    static func make(plan: ComicUpscalePlan, bundle: Bundle = .main) -> ComicUpscaleModel? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "mlmodelc") else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        guard let model = try? MLModel(contentsOf: url, configuration: configuration) else { return nil }
        let description = model.modelDescription
        guard let input = description.inputDescriptionsByName.first,
              let output = description.outputDescriptionsByName.first else { return nil }
        // 输入边长必须与分块计划一致，否则核心区回填会错位。
        if let shape = input.value.multiArrayConstraint?.shape.map(\.intValue),
           let side = shape.last, side != plan.tileSize {
            return nil
        }
        return ComicUpscaleModel(plan: plan, model: model, inputName: input.key, outputName: output.key)
    }

    private init(plan: ComicUpscalePlan, model: MLModel, inputName: String, outputName: String) {
        self.plan = plan
        self.model = model
        self.inputName = inputName
        self.outputName = outputName
        inputCapacity = plan.tileSize * plan.tileSize
        outputCapacity = plan.tileOutputSize * plan.tileOutputSize
        inputBuffer = [Float](repeating: 0, count: plan.tileSize * plan.tileSize)
        outputBuffer = [Float](repeating: 0, count: plan.tileOutputSize * plan.tileOutputSize)
    }

    /// 整页增强：rgba 是源页 8 位像素，尺寸必须与计划一致。
    /// 取消或预测失败时抛错，调用方丢弃结果、保留普通图。
    func upscale(rgba: [UInt8], width: Int, height: Int,
                 isCancelled: @Sendable () -> Bool = { false }) throws -> [UInt8] {
        guard width == plan.sourceWidth, height == plan.sourceHeight,
              let planes = ComicUpscaleColor.planarYUV(rgba: rgba) else {
            throw ComicUpscaleError.invalidInput
        }
        var canvas = [Float](repeating: 0, count: plan.outputWidth * plan.outputHeight)
        for tile in plan.tiles {
            if isCancelled() { throw CancellationError() }
            // 每块都要先清零：补边区域必须是 0，不能带上上一块的残留。
            for index in 0..<inputCapacity { inputBuffer[index] = 0 }
            guard plan.fillTileInput(tile, luma: planes.y, into: &inputBuffer) else {
                throw ComicUpscaleError.invalidInput
            }
            let input = try makeInput()
            let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: input])
            guard let value = try model.prediction(from: provider)
                .featureValue(for: outputName)?.multiArrayValue else {
                throw ComicUpscaleError.predictionFailed
            }
            try copy(value, into: &outputBuffer)
            guard plan.place(tile, modelOutput: outputBuffer, into: &canvas) else {
                throw ComicUpscaleError.invalidInput
            }
        }
        guard let cb = ComicUpscaleColor.resampleLinear(planes.cb, width: width, height: height, scale: plan.scale),
              let cr = ComicUpscaleColor.resampleLinear(planes.cr, width: width, height: height, scale: plan.scale),
              let result = ComicUpscaleColor.interleavedRGBA(y: canvas, cb: cb, cr: cr) else {
            throw ComicUpscaleError.invalidInput
        }
        return result
    }

    private func makeInput() throws -> MLMultiArray {
        let shape: [NSNumber] = [1, 1, NSNumber(value: plan.tileSize), NSNumber(value: plan.tileSize)]
        let array = try MLMultiArray(shape: shape, dataType: .float32)
        // dataPointer 从 iOS 11 起可用；带类型的缓冲指针接口要 iOS 15.4，最低系统是 15.0。
        let destination = array.dataPointer.bindMemory(to: Float32.self, capacity: inputCapacity)
        inputBuffer.withUnsafeBufferPointer { source in
            if let base = source.baseAddress {
                destination.update(from: base, count: inputCapacity)
            }
        }
        return array
    }

    private func copy(_ array: MLMultiArray, into destination: inout [Float]) throws {
        guard array.dataType == .float32, array.count == outputCapacity else {
            throw ComicUpscaleError.predictionFailed
        }
        let source = array.dataPointer.bindMemory(to: Float32.self, capacity: outputCapacity)
        destination.withUnsafeMutableBufferPointer { target in
            if let base = target.baseAddress {
                base.update(from: source, count: outputCapacity)
            }
        }
    }
}
