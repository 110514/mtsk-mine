import Foundation
import XCTest
@testable import mtsk

@MainActor
final class ThemeIndependenceTests: XCTestCase {
    func testRetiredThemeMigratesWithoutResettingPaper() throws {
        let suite = "ThemeMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = AppTheme.current
        defer {
            AppTheme.current = previous
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set("builtin.blackhole", forKey: "app.theme")
        defaults.set("night", forKey: "blackHole.appearance")
        defaults.set(21, forKey: "reader.theme.index")
        let store = AppSkinStore(defaults: defaults)
        XCTAssertEqual(store.theme.id, AppTheme.refined.id)
        XCTAssertEqual(defaults.string(forKey: "app.theme"), AppTheme.refined.id)
        XCTAssertEqual(AppSkin.persisted(in: defaults), .refined)
        XCTAssertNil(defaults.object(forKey: "blackHole.appearance"))
        XCTAssertNil(store.theme.requiredFeature)
        XCTAssertFalse(AppTheme.builtins.contains { $0.id == "builtin.blackhole" })
        XCTAssertEqual(defaults.integer(forKey: "reader.theme.index"), 21)
        XCTAssertTrue(ReaderThemeOption.option(forStorageIndex: 21).isDark)
        XCTAssertFalse(ReaderThemeOption.option(forStorageIndex: 20).isDark)
    }

    func testSkinSwitchLeavesDayNightAndCustomPaperAlone() throws {
        let suite = "ThemeIndependence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = AppTheme.current
        defer {
            AppTheme.current = previous
            InkPaperAppearance.apply()
            defaults.removePersistentDomain(forName: suite)
        }
        let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
        for index in [0, 11, 20, 21, 22, -5] {
            defaults.set(index, forKey: "reader.theme.index")
            for theme in AppTheme.builtins {
                try store.apply(themeID: theme.id)
                XCTAssertEqual(store.theme.id, theme.id)
                XCTAssertEqual(defaults.integer(forKey: "reader.theme.index"), index, theme.id)
            }
        }
    }

    func testMixedImportedLayoutKeepsSameReadingShortcuts() throws {
        let data = Data(#"{"schemaVersion":1,"id":"test.mix","name":"混合","base":"classic","layout":{"readerChrome":"ink","catalog":"classic","discoverTabs":"ink"}}"#.utf8)
        let mixed = try ThemeManifest.parse(data).theme
        let previous = AppTheme.current
        defer { AppTheme.current = previous }
        let current = ReaderThemeOption.option(forStorageIndex: 12)
        let expected = ReaderQuickThemeChoice.shortcuts(current: current)
        XCTAssertTrue(expected.last?.opensThemePanel == true)
        for theme in AppTheme.builtins + [mixed] {
            AppTheme.current = theme
            XCTAssertEqual(ReaderQuickThemeChoice.shortcuts(current: current), expected)
        }
    }

    func testResumeIgnoresPinOrderAndUnreadImports() {
        func book(_ id: String, read: TimeInterval?) -> LocalBook {
            LocalBook(id: id, title: id, author: "", format: .txt, chapters: [], navigation: [],
                      coverPath: nil, importedAt: Date(timeIntervalSince1970: 100),
                      lastReadAt: read.map { Date(timeIntervalSince1970: $0) })
        }
        let pinned = book("pinned", read: 1)
        let latest = book("latest", read: 3)
        let unread = book("unread", read: nil)
        let online = BookshelfItemViewData(
            bookID: "online", sourceID: "source", detailURL: nil, title: "书", author: "",
            coverURL: nil, localCoverPath: nil, progressText: "", chapterURL: "chapter",
            chapterTitle: "第一章", chapterIndex: 0, cachedChapters: nil, isUpdatePaused: false,
            createdAt: .distantPast, updatedAt: Date(timeIntervalSince1970: 2)
        )
        XCTAssertNil(ShelfResumeBook.latest(online: [], local: [unread], lastReading: nil))
        XCTAssertEqual(ShelfResumeBook.latest(online: [online], local: [pinned, unread], lastReading: nil)?.id, .online("online"))
        XCTAssertEqual(ShelfResumeBook.latest(online: [online], local: [pinned, latest, unread], lastReading: nil)?.id, .local("latest"))
        let last = LastActualReadingRecord(bookID: pinned.id, sourceID: "", mediaKind: "text", isLocal: true)
        XCTAssertEqual(ShelfResumeBook.latest(online: [online], local: [latest, pinned], lastReading: last)?.id,
                       .local(pinned.id))
        XCTAssertNil(ShelfResumeBook.latest(online: [online], local: [latest], lastReading: last))
        let remote = LastActualReadingRecord(bookID: online.bookID, sourceID: online.sourceID,
                                             mediaKind: "text", isLocal: false)
        XCTAssertEqual(ShelfResumeBook.latest(online: [online], local: [latest], lastReading: remote)?.id,
                       .online(online.bookID))
    }

    func testManualNightToggleRestoresSavedPaperAcrossSkins() throws {
        let suite = "ThemeNight.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = AppTheme.current
        defer {
            AppTheme.current = previous
            defaults.removePersistentDomain(forName: suite)
        }
        let preferences = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        preferences.autoDarkMode = false
        preferences.themeIndex = 20
        preferences.preferredNightThemeIndex = 21
        let library = ReaderAppearanceLibrary.shared
        for theme in AppTheme.builtins {
            AppTheme.current = theme
            let day = library.readingTheme(for: preferences, systemScheme: .light)
            library.toggleNight(for: preferences, current: day, followsSystem: true)
            let night = library.readingTheme(for: preferences, systemScheme: .light)
            XCTAssertEqual(night.storageIndex, 21)
            library.toggleNight(for: preferences, current: night, followsSystem: true)
            XCTAssertEqual(preferences.themeIndex, 20)
        }
    }

    func testSkinSwitchPreservesReaderMotionPreferences() throws {
        let suite = "ThemeMotionPrefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = AppTheme.current
        defer {
            AppTheme.current = previous
            InkPaperAppearance.apply()
            defaults.removePersistentDomain(forName: suite)
        }
        defaults.set(false, forKey: "reader.page.turn.animation")
        defaults.set(false, forKey: ReaderPreferencesStore.followsSystemReduceMotionKey)

        let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
        for theme in AppTheme.builtins {
            try store.apply(themeID: theme.id)
            XCTAssertEqual(defaults.object(forKey: "reader.page.turn.animation") as? Bool, false, theme.id)
            XCTAssertEqual(defaults.object(forKey: ReaderPreferencesStore.followsSystemReduceMotionKey) as? Bool, false, theme.id)
        }
    }
}
