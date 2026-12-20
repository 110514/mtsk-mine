import Foundation
import XCTest
@testable import mtsk

@MainActor
final class ThemeWorkshopTests: XCTestCase {
    func testBuiltinTemplatesRoundTripBothFileFormats() throws {
        for source in AppTheme.builtins {
            let manifest = try ThemeDraft.builtinManifest(source)
            for archive in [false, true] {
                let url = try ThemePackage.exportFile(manifest: manifest, archive: archive)
                defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                let restored = try ThemePackage.read(from: url)
                XCTAssertEqual(restored.manifestData, manifest)
                XCTAssertEqual(restored.theme.presetID, source.id)
                XCTAssertFalse(restored.theme.isBuiltin)
                XCTAssertEqual(restored.theme.layout, source.layout)
                XCTAssertEqual(restored.theme.tokens, source.tokens)
                XCTAssertEqual(restored.theme.behavior, source.behavior)
                XCTAssertEqual(restored.theme.presentationDefaults, source.presentationDefaults)
                XCTAssertEqual(restored.theme.requiredFeature, source.requiredFeature)
                XCTAssertEqual(restored.theme.detailActionOrder, source.detailActionOrder)
            }
        }
    }

    func testEditingAndCopyingPreserveV1AndUneditedFields() throws {
        let data = Data(#"{"schemaVersion":1,"id":"author.snow","name":"雪","base":"classic","tokens":{"hudRadius":17},"behavior":{"coverFadeIn":true},"layout":{"catalog":"ink"}}"#.utf8)
        var original = try ThemeDraft(data: data, copy: false)
        original.setMetadata("name", "雪夜")
        XCTAssertEqual(original.schema, 1)
        let edited = try original.candidate()
        XCTAssertEqual(edited.summary.id, "author.snow")
        XCTAssertEqual(edited.summary.name, "雪夜")
        let copy = try ThemeDraft(data: edited.manifestData, copy: true)
        XCTAssertEqual(copy.schema, 2)
        XCTAssertNotEqual(copy.id, original.id)
        let theme = try copy.candidate().theme
        XCTAssertEqual(theme.tokens.hudRadius, 17)
        XCTAssertTrue(theme.behavior.coverFadeIn)
        XCTAssertEqual(theme.layout.catalog, .ink)
        original.set("layout", "bookDetail", "yelan")
        XCTAssertThrowsError(try original.candidate())
    }

    func testMixedLayoutAndPreferencesSurviveReopeningLibrary() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = ThemeLibrary(directory: folder)
        var draft = try ThemeGallerySample.pine.makeDraft()
        draft.set("layout", "bookDetail", "yelan")
        draft.set("layout", "shelfCover", "dengxia")
        draft.set("presentationDefaults", "discoverDisplayMode", "curated")
        draft.set("presentationDefaults", "showsBookshelfResumeCard", true)
        draft.set("presentationDefaults", "bookshelfSortPlacement", "header")
        let order = try draft.preview().detailActionOrder
        draft.moveActionLeft(.catalog, in: order)
        try library.install(draft.candidate())
        let restored = try ThemeLibrary(directory: folder).load(id: draft.id).theme
        XCTAssertEqual(restored.requiredFeature, .premiumThemes)
        XCTAssertEqual(restored.layout.bookDetail, .yelan)
        XCTAssertEqual(restored.layout.catalog, .classic)
        XCTAssertTrue(restored.usesDengxiaTypography)
        XCTAssertEqual(restored.detailActionOrder, [.startReading, .catalog, .toggleBookshelf])
        XCTAssertEqual(restored.presentationDefaults.discoverDisplayMode, .curated)
        XCTAssertTrue(restored.presentationDefaults.showsBookshelfResumeCard)
        XCTAssertEqual(restored.presentationDefaults.bookshelfSortPlacement, .header)
        XCTAssertEqual(try library.manifestData(id: draft.id), try draft.data())
        draft.set("layout", "bookDetail", "classic")
        XCTAssertEqual(try draft.preview().detailActionOrder, [.toggleBookshelf, .startReading])
    }

    func testAuthorErrorsDoNotChangeLiveTheme() throws {
        let active = AppTheme.current
        for sample in ThemeGallerySample.allCases {
            var draft = try sample.makeDraft()
            XCTAssertEqual(try draft.candidate().summary.name, sample.title)
            draft.setMetadata("name", "")
            XCTAssertNoThrow(try draft.preview())
            XCTAssertThrowsError(try draft.candidate())
        }
        let invalid = [
            #""version":"v1""#,
            #""preset":"builtin.classic""#,
            #""layout":{"catalog":"yelan"}"#,
            #""presentationDefaults":{"discoverDisplayMode":"auto"}"#,
            #""presentationDefaults":{"showsBookshelfResumeCard":1}"#,
            #""components":{"detailActions":{"order":["startReading","startReading","catalog"]}}"#,
            #""components":{"detailActions":{"order":["startReading","toggleBookshelf"]}}"#,
            #""assets":{"shelfBackground":"shelf.png"}"#
        ]
        for field in invalid {
            let version = field.hasPrefix("\"version\"") ? "" : "\"version\":\"1.0.0\","
            let text = "{\"id\":\"test.demo\",\"name\":\"示例\",\"base\":\"refined\",\"schemaVersion\":2,\(version)\(field)}"
            XCTAssertThrowsError(try ThemeManifest.parse(Data(text.utf8)), field)
        }
        XCTAssertTrue(AppTheme.current === active)
    }

    func testThemeGalleryRowActionPartitionHasNoOverlapAndCoversAllActions() {
        let customSwipe = ThemeGalleryRowActionPartition.trailingSwipeActions(isCustomTheme: true)
        let customMenu = ThemeGalleryRowActionPartition.menuActions(isCustomTheme: true)
        XCTAssertEqual(customSwipe, [.delete, .edit, .toggleFavorite])
        XCTAssertEqual(customMenu, [.duplicateAndEdit, .sharePackage, .exportJSON])
        XCTAssertTrue(Set(customSwipe).isDisjoint(with: Set(customMenu)))
        XCTAssertEqual(Set(customSwipe).union(Set(customMenu)), Set(ThemeGalleryRowAction.allCases))

        let builtinSwipe = ThemeGalleryRowActionPartition.trailingSwipeActions(isCustomTheme: false)
        let builtinMenu = ThemeGalleryRowActionPartition.menuActions(isCustomTheme: false)
        XCTAssertTrue(builtinSwipe.isEmpty)
        XCTAssertEqual(builtinMenu, [.duplicateAndEdit, .toggleFavorite, .sharePackage, .exportJSON])
    }
}
