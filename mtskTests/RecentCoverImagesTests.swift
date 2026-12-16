import Foundation
import Testing
@testable import mtsk

#if canImport(UIKit)
@MainActor
struct RecentCoverImagesTests {
    private let first = LocalBookFiles.directory(String(repeating: "a", count: 64))
    private let second = LocalBookFiles.directory(String(repeating: "b", count: 64))
    private let filename = UUID().uuidString + ".jpg"

    private func retains(_ old: String?, _ new: String?, url: String? = nil) -> Bool {
        let key = RecentCoverImages.key(sourceID: "test", coverURL: url, localPath: old, width: 90, height: 120)
        return RecentCoverImages.keepsShownImage(previousKey: key, sourceID: "test", coverURL: url,
                                                 localPath: new, width: 90, height: 120)
    }

    @Test func recognizesOnlyGeneratedCustomCoverPaths() {
        let name = "custom-cover-" + filename
        #expect(RecentCoverImages.isCustomCover(BookCustomCoverFiles.root.appendingPathComponent(filename).path))
        #expect(RecentCoverImages.isCustomCover(first.appendingPathComponent(name).path))
        #expect(!RecentCoverImages.isCustomCover(first.appendingPathComponent("contents/" + name).path))
        #expect(!RecentCoverImages.isCustomCover(first.appendingPathComponent("custom-cover-invalid.jpg").path))
        #expect(!RecentCoverImages.isCustomCover("/cache/" + name))
    }

    @Test func retainsOnlyWithinSameLocalBook() {
        let original = first.appendingPathComponent("contents/cover.jpg").path
        let custom = first.appendingPathComponent("custom-cover-" + filename).path
        #expect(retains(original, custom))
        #expect(retains(custom, original))
        #expect(!retains(custom, second.appendingPathComponent("contents/cover.jpg").path))
        #expect(!retains(custom, nil))
    }

    @Test func sharedRemoteURLDoesNotRetainRemovedCustomCover() {
        let url = "https://example.org/shared.jpg"
        let custom = BookCustomCoverFiles.root.appendingPathComponent(filename).path
        #expect(!retains(custom, nil, url: url))
        #expect(!retains(custom, "/cache/shared.jpg", url: url))
        #expect(retains(nil, "/cache/shared.jpg", url: url))
    }
}
#endif
