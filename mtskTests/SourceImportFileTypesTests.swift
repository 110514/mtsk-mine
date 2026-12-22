import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import mtsk

final class SourceImportFileTypesTests: XCTestCase {
    func testBookshelfImportPickerAcceptsBooksAndSources() {
        let types = SourceImportFileTypes.bookOrSourceContentTypes
        let identifiers = Set(types.map(\.identifier))

        // 书架右上角「导入书籍或书源」曾只放 LocalBook.importTypes，香色 .xbs 被置灰选不了。
        XCTAssertTrue(identifiers.contains("xsreader.config.xbs"), "缺少香色 xbs 类型")
        XCTAssertTrue(identifiers.contains(UTType.javaScript.identifier), "缺少 Legado 单文件 JS 书源类型")
        // 微信 / QQ / 网盘转存的文件可能拿不到声明类型，需要 .data 兜底，选中后由导入流程按扩展名校验。
        XCTAssertTrue(identifiers.contains(UTType.data.identifier), "缺少 .data 兜底类型")

        // 原有的本地书格式不能丢。
        for type in LocalBook.importTypes {
            XCTAssertTrue(identifiers.contains(type.identifier), "缺少本地书类型 \(type.identifier)")
        }
        XCTAssertEqual(identifiers.count, types.count, "类型列表不应重复")

        // 书源管理选择器也要保留 xbs。
        XCTAssertTrue(SourceImportFileTypes.contentTypes.contains { $0.identifier == "xsreader.config.xbs" })
    }

    func testBookshelfPickerTypesAreRoutedByExternalOpen() {
        // 选取器能选到的文件类型，打开后都必须能被外部文件分流接住，而不是只弹「不支持」。
        let accepted = [
            "book.pdf", "book.epub", "note.txt", "sources.json", "source.js", "香色书源.xbs"
        ]
        for name in accepted {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            XCTAssertTrue(ExternalFileImportKind.canAcceptFileURL(url), name)
            XCTAssertNotNil(ExternalFileImportKind(fileURL: url), name)
        }
        XCTAssertEqual(ExternalFileImportKind(fileURL: URL(fileURLWithPath: "/tmp/source.js")), .source)
        XCTAssertEqual(ExternalFileImportKind(fileURL: URL(fileURLWithPath: "/tmp/香色书源.xbs")), .source)
    }

    func testQueueBatchesSelectedXBSFilesAndDoesNotOverDequeue() async {
        // 书架多选两个 xbs：必须并成一批并一次出队；曾在清空队列后再 removeFirst 对空数组闪退。
        let first = URL(fileURLWithPath: "/tmp/甲.xbs")
        let second = URL(fileURLWithPath: "/tmp/乙.xbs")
        var queue = ExternalFileImportQueue()
        queue.append(url: first, didAccess: true)
        queue.append(url: second, didAccess: true)

        var classifiedURLs: [URL] = []
        let step = await queue.planNext { entry in
            classifiedURLs.append(entry.url)
            return .source
        }
        guard let step, case .sourceBatch(let batch) = step else {
            return XCTFail("两个 xbs 应并成一个书源批次")
        }
        XCTAssertEqual(batch.map(\.url), [first, second])
        XCTAssertEqual(classifiedURLs, [first, second], "每个文件只应分类一次")

        queue.commit(step)
        XCTAssertTrue(queue.isEmpty, "批次内文件应全部出队")
        let next = await queue.planNext { _ in .source }
        XCTAssertNil(next, "空队列不应再规划出步骤")
    }

    func testQueueKeepsNonSourceFilesAfterSourceBatchInOrder() async {
        let xbs1 = URL(fileURLWithPath: "/tmp/a.xbs")
        let pdf = URL(fileURLWithPath: "/tmp/book.pdf")
        let xbs2 = URL(fileURLWithPath: "/tmp/b.xbs")
        var queue = ExternalFileImportQueue()
        queue.append(url: xbs1, didAccess: false)
        queue.append(url: pdf, didAccess: false)
        queue.append(url: xbs2, didAccess: false)

        let batchStep = await queue.planNext { entry in
            entry.url.pathExtension == "xbs" ? ExternalFileImportKind.source : ExternalFileImportKind.publication
        }
        guard let batchStep, case .sourceBatch(let batch) = batchStep else {
            return XCTFail("应识别出书源批次")
        }
        XCTAssertEqual(batch.map(\.url), [xbs1, xbs2])
        queue.commit(batchStep)
        XCTAssertEqual(queue.entries.map(\.url), [pdf], "非书源文件应按原顺序留在队列里")

        let singleStep = await queue.planNext { _ in .publication }
        guard let singleStep, case .single(let file, let kind) = singleStep else {
            return XCTFail("剩余 PDF 应作为单个文件处理")
        }
        XCTAssertEqual(file.url, pdf)
        XCTAssertEqual(kind, .publication)
        queue.commit(singleStep)
        XCTAssertTrue(queue.isEmpty)
    }

    func testQueueRemovesUnsupportedFileAndContinues() async {
        let unsupported = URL(fileURLWithPath: "/tmp/data.unknown")
        let backup = URL(fileURLWithPath: "/tmp/backup.mtskbackup")
        var queue = ExternalFileImportQueue()
        queue.append(url: unsupported, didAccess: true)
        queue.append(url: backup, didAccess: true)

        let firstStep = await queue.planNext { entry in
            entry.url == backup ? .backup : nil
        }
        guard let firstStep, case .unsupported(let file) = firstStep else {
            return XCTFail("分类结果为空的文件应返回 unsupported")
        }
        XCTAssertEqual(file.url, unsupported)
        queue.commit(firstStep)
        XCTAssertEqual(queue.entries.map(\.url), [backup])

        let secondStep = await queue.planNext { _ in .backup }
        guard let secondStep, case .single(let backupFile, let kind) = secondStep else {
            return XCTFail("后续文件应继续被处理")
        }
        XCTAssertEqual(backupFile.url, backup)
        XCTAssertEqual(kind, .backup)
        queue.commit(secondStep)
        XCTAssertTrue(queue.isEmpty)
    }

    func testQueuePreservesFileAppendedDuringClassification() async {
        let xbs = URL(fileURLWithPath: "/tmp/a.xbs")
        let late = URL(fileURLWithPath: "/tmp/late.pdf")
        var queue = ExternalFileImportQueue()
        queue.append(url: xbs, didAccess: false)

        let snapshot = queue
        let step = await snapshot.planNext { entry in
            if entry.url == xbs {
                queue.append(url: late, didAccess: true)
            }
            return .source
        }
        guard let step else { return XCTFail("应规划出书源步骤") }
        queue.commit(step)
        XCTAssertEqual(queue.entries.map(\.url), [late], "分类期间新打开的文件不能被提交结果覆盖")
    }

    func testLateSourceFileSurvivesPreviewAndResumesAfterConfirmOrCancel() async {
        // 回归：A 正在书源预览时后追加 B，不能提前出队；A 确认完成或取消后仍应预览 B。
        let first = URL(fileURLWithPath: "/tmp/甲.xbs")
        let late = URL(fileURLWithPath: "/tmp/乙.xbs")
        for (ending, channelImporting, shouldResumeDuringEnding) in [
            ("确认写入中", true, false),
            ("取消或确认完成", false, true)
        ] {
            var queue = ExternalFileImportQueue()
            queue.append(url: first, didAccess: true)
            let snapshot = queue
            let firstStep = await snapshot.planNext { _ in ExternalFileImportKind.source }
            guard let firstStep, case .sourceBatch(let firstBatch) = firstStep else {
                return XCTFail("首份书源应进入预览批次")
            }
            XCTAssertEqual(firstBatch.map(\.url), [first])
            queue.commit(firstStep)

            // A 的预览已打开；预览期间 B 才打开并入队，不在 A 的批次快照里。
            let previewOpened = true
            XCTAssertTrue(ExternalSourceImportPreviewGate.shouldPauseQueue(afterPreviewOpened: previewOpened))
            queue.append(url: late, didAccess: true)
            XCTAssertEqual(queue.entries.map(\.url), [late], "A 预览期间 B 留在队列，不能提前出队")
            XCTAssertFalse(ExternalSourceImportPreviewGate.canDequeueNext(
                hasPendingFiles: !queue.isEmpty,
                hasPreview: previewOpened,
                isImporting: false,
                isExternalPreviewPending: true
            ), "书源预览未结束时不得继续出队、提交 B")
            XCTAssertFalse(ExternalSourceImportPreviewGate.shouldAttemptResume(
                hasPendingFiles: !queue.isEmpty,
                hasPreview: previewOpened,
                isImporting: false
            ))

            // A 进入收尾：确认写入期间 isImporting 仍为 true，取消或确认完成后才能续接。
            XCTAssertEqual(
                ExternalSourceImportPreviewGate.shouldAttemptResume(
                    hasPendingFiles: !queue.isEmpty,
                    hasPreview: false,
                    isImporting: channelImporting
                ),
                shouldResumeDuringEnding,
                ending
            )
            XCTAssertTrue(ExternalSourceImportPreviewGate.canDequeueNext(
                hasPendingFiles: !queue.isEmpty,
                hasPreview: false,
                isImporting: false,
                isExternalPreviewPending: false
            ))
            let resumedStep = await queue.planNext { entry in
                entry.url == late ? ExternalFileImportKind.source : nil
            }
            guard let resumedStep, case .sourceBatch(let resumedBatch) = resumedStep else {
                return XCTFail("A 确认 / 取消后 B 仍应能进入下一次预览")
            }
            XCTAssertEqual(resumedBatch.map(\.url), [late])
            queue.commit(resumedStep)
            XCTAssertTrue(queue.isEmpty)
        }
    }
}
