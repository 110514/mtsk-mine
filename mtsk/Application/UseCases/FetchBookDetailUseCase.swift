//
//  FetchBookDetailUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct FetchBookDetailUseCase {
    private let sourceRepository: SourceRepositoryProtocol
    private let runner: SourceActionRunning

    init(sourceRepository: SourceRepositoryProtocol, runner: SourceActionRunning) {
        self.sourceRepository = sourceRepository
        self.runner = runner
    }

    @MainActor
    func execute(
        sourceID: String,
        detailURL: String,
        book: [String: String] = [:]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        guard let source = try await sourceRepository.resolveBookSource(alias: sourceID) else {
            throw ReaderError.sourceNotFound(sourceID)
        }
        var resolvedBook = book
        // 聚合源的 data 桥详情地址带请求选项（如 `data:detailsUrl;base64,…,{"type":"susan"}`）。
        // 书架、历史等入口只剩去掉选项的展示地址；补回记录过的完整请求地址，否则响应不按十六进制返回，
        // 详情脚本 `hexDecodeToString(result)` 得到空串并抛 JSON Parse error: Unexpected EOF。
        let requestURL = Self.effectiveRequestURL(sourceID: sourceID, detailURL: detailURL, book: book)
        if let requestURL {
            if Self.trimmedNonEmpty(resolvedBook["detailRequestUrl"]) == nil {
                resolvedBook["detailRequestUrl"] = requestURL
            }
            DetailRequestURLStore.shared.record(sourceID: sourceID, detailURL: detailURL, requestURL: requestURL)
        }
        let output = try await runner.runBookDetail(
            source: source.normalized,
            inputURL: detailURL,
            book: resolvedBook
        )
        if let requestURL {
            // 详情响应可能重定向到最终地址，最终地址同样可按同一请求地址补回选项。
            DetailRequestURLStore.shared.record(sourceID: sourceID, detailURL: output.0.url, requestURL: requestURL)
        }
        return output
    }

    @MainActor
    private static func effectiveRequestURL(
        sourceID: String,
        detailURL: String,
        book: [String: String]
    ) -> String? {
        if let explicit = trimmedNonEmpty(book["detailRequestUrl"]) {
            return explicit
        }
        let trimmedDetail = detailURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let (urlPart, options) = LegadoURLOptionSplitter.splitRawURLOptions(trimmedDetail)
        if options != nil {
            return trimmedDetail
        }
        let display = urlPart.trimmingCharacters(in: .whitespacesAndNewlines)
        return DetailRequestURLStore.shared.requestURL(
            sourceID: sourceID,
            detailURL: display.isEmpty ? trimmedDetail : display
        )
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
