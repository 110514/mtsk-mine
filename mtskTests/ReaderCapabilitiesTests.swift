import Foundation
import Testing
@testable import mtsk

@Suite("Reader capabilities")
struct ReaderCapabilitiesTests {
    @Test func onlineShowsNetworkEntries() {
        let capabilities = ReaderCapabilities.online

        #expect(capabilities.showsBookmarks)
        #expect(capabilities.showsAnnotations)
        #expect(capabilities.showsCatalogRefresh)
        #expect(capabilities.showsSourceSwitch)
        #expect(capabilities.showsChapterCache)
        #expect(capabilities.showsReadAloud)
        #expect(!capabilities.showsOriginalLayout)
    }

    @Test func localTextBooksHideNetworkEntries() {
        let txt = ReaderCapabilities.local(format: .txt, usesOriginalEPUB: false)
        let epub = ReaderCapabilities.local(format: .epub, usesOriginalEPUB: false)

        for capabilities in [txt, epub] {
            #expect(capabilities.showsBookmarks)
            #expect(capabilities.showsAnnotations)
            #expect(capabilities.showsReadAloud)
            #expect(!capabilities.showsCatalogRefresh)
            #expect(!capabilities.showsSourceSwitch)
            #expect(!capabilities.showsChapterCache)
        }
        #expect(!txt.showsOriginalLayout)
        #expect(epub.showsOriginalLayout)
    }

    @Test func pdfAndOriginalLayoutHideBookmarks() {
        let pdf = ReaderCapabilities.local(format: .pdf, usesOriginalEPUB: false)
        let original = ReaderCapabilities.local(format: .epub, usesOriginalEPUB: true)

        #expect(!pdf.showsBookmarks)
        #expect(!pdf.showsAnnotations)
        #expect(!original.showsBookmarks)
        #expect(!original.showsAnnotations)
        #expect(original.showsOriginalLayout)
        #expect(pdf.showsCatalogSearch)
    }
}
