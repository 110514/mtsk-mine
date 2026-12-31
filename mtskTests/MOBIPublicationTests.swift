import Foundation
import Testing
@testable import mtsk

@Suite("MOBI publication")
struct MOBIPublicationTests {
    @Test func readsImagesInRecordOrderAndSkipsTextRecords() throws {
        let jpeg = jpeg(width: 800, height: 1200, fill: 0x11)
        let png = png(width: 800, height: 1200, fill: 0x22)
        let url = try assemble(payloads: [Array("TEXT-RECORD".utf8), jpeg, png], title: "合成漫画")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(MOBIPublication.isMOBIFile(at: url))
        let info = try MOBIPublication.read(at: url)
        #expect(info.title == "合成漫画")
        #expect(info.pages.map(\.record) == [2, 3])
        #expect(info.pages.map(\.format) == [.jpeg, .png])
        #expect(try Array(MOBIPublication.imageData(at: url, page: info.pages[0])) == jpeg)
        #expect(try Array(MOBIPublication.imageData(at: url, page: info.pages[1])) == png)
    }

    /// Amazon 与 Calibre 产的漫画常在图片记录末尾附一张 168x240 的封面缩略图，不能被当成最后一页。
    @Test func dropsTrailingCoverThumbnail() throws {
        let pages = (0..<5).map { _ in png(width: 800, height: 1200, fill: 0x33) }
        let url = try assemble(payloads: pages + [png(width: 168, height: 240, fill: 0x44)], title: "缩略图")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let info = try MOBIPublication.read(at: url)
        #expect(info.pages.count == 5)
    }

    /// 页数太少时不猜：没有中位数可比，原样返回。
    @Test func keepsEveryPageWhenThereIsNoComparableMedian() throws {
        let url = try assemble(payloads: [jpeg(width: 800, height: 1200, fill: 0x55),
                                          png(width: 168, height: 240, fill: 0x66)], title: "两页")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(try MOBIPublication.read(at: url).pages.count == 2)
    }

    @Test func rejectsFilesWithoutPalmHeader() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobi-junk-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("junk.azw3")
        try Data("不是 PDB 的文本".utf8).write(to: url)

        #expect(!MOBIPublication.isMOBIFile(at: url))
        #expect(throws: MOBIPublicationError.self) { try MOBIPublication.read(at: url) }
    }

    // MARK: - 造样本

    /// 记录 0 是带 MOBI 头与标题的头记录，payloads 依次跟在后面。
    private func assemble(payloads: [[UInt8]], title: String) throws -> URL {
        let titleBytes = Array(title.utf8)
        var header = [UInt8](repeating: 0, count: 0xE8 + titleBytes.count)
        put16(1, at: 0, into: &header)
        put32(payloads.first?.count ?? 0, at: 4, into: &header)
        put16(1, at: 8, into: &header)
        putASCII("MOBI", at: 16, into: &header)
        put32(0xE8, at: 20, into: &header)
        put32(2, at: 24, into: &header)
        put32(65001, at: 28, into: &header)
        put32(0xE8, at: 0x54, into: &header)
        put32(titleBytes.count, at: 0x58, into: &header)
        for (index, byte) in titleBytes.enumerated() { header[0xE8 + index] = byte }

        let records = [header] + payloads
        var cursor = 78 + records.count * 8
        var file = [UInt8](repeating: 0, count: 78)
        putASCII("BOOK", at: 60, into: &file)
        putASCII("MOBI", at: 64, into: &file)
        put16(records.count, at: 76, into: &file)
        for record in records {
            var entry = [UInt8](repeating: 0, count: 8)
            put32(cursor, at: 0, into: &entry)
            file += entry
            cursor += record.count
        }
        for record in records { file += record }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mobi-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("fixture.mobi")
        try Data(file).write(to: url)
        return url
    }

    /// 带 SOF0 的 JPEG：解析器要能从里面读出宽度。
    private func jpeg(width: Int, height: Int, fill: UInt8) -> [UInt8] {
        var bytes: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]
        bytes += [UInt8](repeating: 0, count: 14)
        bytes += [0xFF, 0xC0, 0x00, 0x11, 0x08]
        bytes += [UInt8((height >> 8) & 0xFF), UInt8(height & 0xFF), UInt8((width >> 8) & 0xFF), UInt8(width & 0xFF)]
        bytes += [0x03, 0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00]
        bytes += [UInt8](repeating: fill, count: 200)
        bytes += [0xFF, 0xD9]
        return bytes
    }

    /// 带 IHDR 的 PNG：宽度写在 IHDR 里。
    private func png(width: Int, height: Int, fill: UInt8) -> [UInt8] {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        bytes += [0, 0, 0, 13]
        bytes += Array("IHDR".utf8)
        for shift in [24, 16, 8, 0] { bytes.append(UInt8((width >> shift) & 0xFF)) }
        for shift in [24, 16, 8, 0] { bytes.append(UInt8((height >> shift) & 0xFF)) }
        bytes += [8, 2, 0, 0, 0]
        bytes += [0, 0, 0, 0]
        bytes += [UInt8](repeating: fill, count: 120)
        return bytes
    }

    private func put16(_ value: Int, at offset: Int, into bytes: inout [UInt8]) {
        bytes[offset] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 1] = UInt8(value & 0xFF)
    }

    private func put32(_ value: Int, at offset: Int, into bytes: inout [UInt8]) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }

    private func putASCII(_ text: String, at offset: Int, into bytes: inout [UInt8]) {
        for (index, byte) in Array(text.utf8).enumerated() { bytes[offset + index] = byte }
    }
}
