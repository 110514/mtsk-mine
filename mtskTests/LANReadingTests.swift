import Foundation
import Testing
@testable import mtsk

@Suite("LAN reading protocol and text coordinates")
struct LANReadingTests {
    @Test func filteredDisplayOffsetMapsBackToNativeSourceOffset() throws {
        var rule = ReaderFilterRule()
        rule.pattern = "广告"
        rule.replacement = ""
        var config = ReaderFilterConfig()
        config.rules = [rule]
        let source = "前文广告正文😀后文"
        let filtered = ReaderContentFilter(config: config).forBook(nil).apply(to: source, mappingAnchors: [:])
        #expect(filtered.text == "前文正文😀后文")
        let content = LANReadingContent(projection: filtered, identity: "book|chapter")
        #expect(try content.nativeOffset(forDisplayOffset: 2) == 4)
        #expect(try content.displayOffset(forNativeOffset: 4) == 2)
        #expect(try content.nativeOffset(forDisplayOffset: filtered.text.utf16.count) == source.utf16.count)
    }

    @Test func rejectsSplitSurrogateAndOutOfBoundsOffsets() throws {
        let content = LANReadingContent(projection: .init(text: "甲😀乙", anchors: [:]), identity: "emoji")
        #expect(try content.nativeOffset(forDisplayOffset: 3) == 3)
        for invalid in [-1, 2, 5] {
            do {
                _ = try content.nativeOffset(forDisplayOffset: invalid)
                Issue.record("不应接受位置 \(invalid)")
            } catch is LANReadingError {}
        }
    }

    @Test func onlineCoordinatesAddressDisplayedTextDirectly() throws {
        let content = LANReadingContent(text: "过滤后的正文", identity: "online")
        #expect(try content.nativeOffset(forDisplayOffset: 3) == 3)
        #expect(try content.displayOffset(forNativeOffset: 3) == 3)
        #expect(content.revision != LANReadingContent(text: "过滤后的正文", identity: "另一本").revision)
    }

    @Test func permitRevocationIsSerializedWithCommit() throws {
        let permit = LANReadPermit()
        let committed = try permit.withActive { 42 }
        #expect(committed == 42)
        permit.revoke()
        do {
            _ = try permit.withActive { 0 }
            Issue.record("撤销后不应再允许提交")
        } catch is LANReadingError {}
    }

    @Test func networkBoundaryRejectsForeignHostsOriginsAndOversizeWrites() {
        let authority = "192.168.1.23:8080"
        let valid = ["host": authority, "origin": "http://" + authority, "content-type": "application/json; charset=utf-8", "content-length": "32"]
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: valid, authority: authority) == nil)
        #expect(LANHTTP.validate(method: "GET", path: "/reader.js", headers: ["host": authority], authority: authority) == nil)
        #expect(LANHTTP.validate(method: "GET", path: "/api/v1/session", headers: ["host": authority], authority: authority)?.status == 404)
        var foreignHost = valid; foreignHost["host"] = "192.168.1.99:8080"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: foreignHost, authority: authority)?.status == 403)
        var foreignOrigin = valid; foreignOrigin["origin"] = "http://192.168.1.99:8080"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: foreignOrigin, authority: authority)?.status == 403)
        var form = valid; form["content-type"] = "application/x-www-form-urlencoded"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/session", headers: form, authority: authority)?.status == 403)
        var large = valid; large["content-length"] = String(LANHTTP.maxBody + 1)
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/progress", headers: large, authority: authority)?.status == 413)
        var chunked = valid; chunked["transfer-encoding"] = "chunked"
        #expect(LANHTTP.validate(method: "POST", path: "/api/v1/progress", headers: chunked, authority: authority)?.status == 403)
    }

    @Test func embeddedReaderCarriesNoRemoteAssetsOrRawHTMLInjection() {
        let html = String(data: LANWebPage.html().body, encoding: .utf8) ?? ""
        #expect(html.contains("/reader.css") && html.contains("/reader.js"))
        #expect(!html.contains("http://") && !html.contains("https://"))
        #expect(!LANWebPage.page.text.contains("url(http"))
        #expect(LANWebPage.script.text.contains("textContent"))
        #expect(!LANWebPage.script.text.contains("innerHTML"))
        #expect(!LANWebPage.script.text.contains("eval("))
        #expect(LANWebPage.script.text.contains("side-rail") && LANWebPage.script.text.contains("settings-card"))
        #expect(LANWebPage.page.text.contains(".reader-paper") && LANWebPage.page.text.contains(".pref-row"))
    }
}
