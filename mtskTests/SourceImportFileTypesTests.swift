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
}
