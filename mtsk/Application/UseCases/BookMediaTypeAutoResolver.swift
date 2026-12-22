//
//  BookMediaTypeAutoResolver.swift
//  mtsk
//
//  打开阅读器前的阅读类型自动识别：把「书源脚本按书声明 book.type」的探测
//  从详情页抽出来，详情页「开始阅读」与书架直接打开共用同一套判定。
//

import Foundation

/// 自动识别链路：`用户手动指定 > 已确认的实际正文类型 > 书源脚本动态声明 > 书源默认类型 > 文本兜底`。
/// 前两项与脚本声明都缓存在 `BookRuntimeKindStore`；这里只负责在缓存没有时，
/// 为会在目录脚本里写 `book.type` 的聚合源补跑一次目录开头，把类型记下来。
@MainActor
struct BookMediaTypeAutoResolver {
    let sourceRepository: SourceRepositoryProtocol
    let fetchChapterListUseCase: FetchChapterListUseCase
    var runtimeKindStore: BookRuntimeKindStore? = nil

    private var kinds: BookRuntimeKindStore { runtimeKindStore ?? BookRuntimeKindStore.shared }

    /// 书源目录规则里是否写了 `book.type`（聚合源按书声明类型的条件）。
    /// 只有这类书源才需要跑目录脚本探测，普通书源不额外发请求。
    func sourceDeclaresBookType(sourceID: String) async -> Bool {
        guard let stored = try? await sourceRepository.fetchSource(alias: sourceID),
              let rule = stored.normalized.legadoSource?.ruleToc?.chapterList else { return false }
        return rule.contains("book.type")
    }

    /// 仅当尚无类型、未检查过、且目录规则里写了 `book.type` 时，跑一次目录开头并等脚本把类型
    /// 记进 `BookRuntimeKindStore`（聚合源的漫画/听书分类靠它识别）。
    /// 与详情页「开始阅读」同一逻辑：
    /// - 类型在目录第 1 页解析时就记下了，命中的是同一在飞目录会话，不另发请求；
    /// - 只有目录直接命中缓存（脚本没跑）时才单独跑一次目录开头；
    /// - 脚本跑过却没设类型就是文字书，记为已检查；失败的不算确认过，下次打开再判定。
    func detectScriptDeclaredTypeIfNeeded(
        sourceID: String,
        bookID: String?,
        urls: [String?],
        chapterListURL: String,
        bookContext: [String: String]
    ) async {
        let store = kinds
        guard store.sourceType(sourceID: sourceID, bookID: bookID, urls: urls) == nil,
              !store.wasChecked(sourceID: sourceID, urls: urls) else { return }
        let tocURL = chapterListURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tocURL.isEmpty else { return }
        let stored = try? await sourceRepository.fetchSource(alias: sourceID)
        guard let rule = stored?.normalized.legadoSource?.ruleToc?.chapterList,
              rule.contains("book.type") else { return }
        let useCase = fetchChapterListUseCase
        let join = Task {
            try? await useCase.readerOpeningCatalogResult(
                sourceID: sourceID, chapterListURL: tocURL, bookContext: bookContext
            ).1
        }
        let recorded = await withTaskCancellationHandler {
            await store.waitForRecord(sourceID: sourceID, urls: urls, orCompletionOf: join)
        } onCancel: {
            join.cancel()
        }
        if !recorded, !Task.isCancelled, let report = await join.value {
            var checked = report.runtimeEngine != "cache"
            if !checked {
                checked = (try? await useCase.openingHead(
                    sourceID: sourceID, chapterListURL: tocURL, bookContext: bookContext, limit: 1
                )) != nil
            }
            if checked { store.markChecked(sourceID: sourceID, urls: urls) }
        }
        // 把识别结果同步挂到调用方给的查询地址上：脚本记录的键可能是目录地址/重定向后的详情地址，
        // 与书架条目的详情地址不完全一致；不补这一笔，书架下次打开仍可能查不到类型。
        if let resolved = store.sourceType(sourceID: sourceID, bookID: bookID, urls: urls) {
            store.record(sourceType: resolved, sourceID: sourceID, urls: urls)
        }
    }
}
