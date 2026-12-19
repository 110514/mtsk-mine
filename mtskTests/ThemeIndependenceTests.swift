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

    func testSkinSwitchPreservesBookshelfAndDiscoverPreferences() throws {
        let suite = "ThemeUserPrefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = AppTheme.current
        defer {
            AppTheme.current = previous
            InkPaperAppearance.apply()
            defaults.removePersistentDomain(forName: suite)
        }
        let sortRaw = BookshelfSortMode.addedTime.rawValue
        let displayRaw = BookshelfDisplayMode.cover.rawValue
        defaults.set(true, forKey: "bs_tapCoverOpensDetail")
        defaults.set(sortRaw, forKey: "bs_sortType")
        defaults.set(displayRaw, forKey: "bookshelf.display.mode")
        defaults.set(DiscoverDisplayModePreference.curated.rawValue, forKey: DiscoverDisplayModePreference.discoverModeStorageKey)
        defaults.set(BookshelfResumeCardPreference.show.rawValue, forKey: BookshelfResumeCardPreference.resumeCardStorageKey)

        let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
        for theme in AppTheme.builtins {
            try store.apply(themeID: theme.id)
            XCTAssertEqual(store.theme.id, theme.id)
            XCTAssertTrue(defaults.bool(forKey: "bs_tapCoverOpensDetail"), theme.id)
            XCTAssertEqual(defaults.string(forKey: "bs_sortType"), sortRaw, theme.id)
            XCTAssertEqual(defaults.string(forKey: "bookshelf.display.mode"), displayRaw, theme.id)
            XCTAssertEqual(
                defaults.string(forKey: DiscoverDisplayModePreference.discoverModeStorageKey),
                DiscoverDisplayModePreference.curated.rawValue,
                theme.id
            )
            XCTAssertEqual(
                defaults.string(forKey: BookshelfResumeCardPreference.resumeCardStorageKey),
                BookshelfResumeCardPreference.show.rawValue,
                theme.id
            )
        }
    }

    func testThemePresentationDefaultsAndTriStateResolutionWithoutMutatingDefaults() throws {
        let suite = "ThemePresentationDefaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AppTheme.classic.presentationDefaults, .init(discoverDisplayMode: .list, showsBookshelfResumeCard: false, bookshelfSortPlacement: .settingsOnly))
        XCTAssertEqual(AppTheme.refined.presentationDefaults, .init(discoverDisplayMode: .list, showsBookshelfResumeCard: false, bookshelfSortPlacement: .settingsOnly))
        XCTAssertEqual(AppTheme.dengxia.presentationDefaults, .init(discoverDisplayMode: .curated, showsBookshelfResumeCard: true, bookshelfSortPlacement: .settingsOnly))
        XCTAssertEqual(AppTheme.yelan.presentationDefaults, .init(discoverDisplayMode: .curated, showsBookshelfResumeCard: false, bookshelfSortPlacement: .settingsOnly))

        // 跟随主题（defaults 为空）时逐主题解析默认值，且不写入 UserDefaults
        let expectedDiscover: [DiscoverDisplayMode] = [.list, .list, .curated, .curated]
        let expectedResume = [false, false, true, false]
        for (index, theme) in AppTheme.builtins.enumerated() {
            XCTAssertEqual(
                DiscoverDisplayModePreference.resolved(in: defaults, themeDefault: theme.presentationDefaults.discoverDisplayMode),
                expectedDiscover[index],
                theme.id
            )
            XCTAssertEqual(
                BookshelfResumeCardPreference.resolved(in: defaults, themeDefault: theme.presentationDefaults.showsBookshelfResumeCard),
                expectedResume[index],
                theme.id
            )
        }
        XCTAssertNil(defaults.object(forKey: DiscoverDisplayModePreference.discoverModeStorageKey))
        XCTAssertNil(defaults.object(forKey: BookshelfResumeCardPreference.resumeCardStorageKey))

        // 显式覆盖优先于主题默认，切回 followTheme 后恢复对应主题默认
        defaults.set(DiscoverDisplayModePreference.list.rawValue, forKey: DiscoverDisplayModePreference.discoverModeStorageKey)
        defaults.set(BookshelfResumeCardPreference.hide.rawValue, forKey: BookshelfResumeCardPreference.resumeCardStorageKey)
        XCTAssertEqual(DiscoverDisplayModePreference.resolved(in: defaults, themeDefault: AppTheme.dengxia.presentationDefaults.discoverDisplayMode), .list)
        XCTAssertFalse(BookshelfResumeCardPreference.resolved(in: defaults, themeDefault: AppTheme.dengxia.presentationDefaults.showsBookshelfResumeCard))

        defaults.set(DiscoverDisplayModePreference.followTheme.rawValue, forKey: DiscoverDisplayModePreference.discoverModeStorageKey)
        defaults.set(BookshelfResumeCardPreference.followTheme.rawValue, forKey: BookshelfResumeCardPreference.resumeCardStorageKey)
        XCTAssertEqual(DiscoverDisplayModePreference.resolved(in: defaults, themeDefault: AppTheme.dengxia.presentationDefaults.discoverDisplayMode), .curated)
        XCTAssertTrue(BookshelfResumeCardPreference.resolved(in: defaults, themeDefault: AppTheme.dengxia.presentationDefaults.showsBookshelfResumeCard))
        XCTAssertEqual(DiscoverDisplayModePreference.resolved(in: defaults, themeDefault: AppTheme.yelan.presentationDefaults.discoverDisplayMode), .curated)
        XCTAssertFalse(BookshelfResumeCardPreference.resolved(in: defaults, themeDefault: AppTheme.yelan.presentationDefaults.showsBookshelfResumeCard))

        // 精选页多标签判定（用于决定夜阑/精选内联操作栏）
        let categoryEntry = DiscoverFilterEntry(id: "cat.1", label: "玄幻", actionKey: "a", filterKey: nil, filterValue: nil, group: .category)
        let rankingEntry = DiscoverFilterEntry(id: "rank.1", label: "热榜", actionKey: "r", filterKey: nil, filterValue: nil, group: .ranking)
        let singleCategoryOnly = [DiscoverFilterEntry(id: "cat.0", label: "全部", actionKey: "a", filterKey: nil, filterValue: nil, group: .category)]
        XCTAssertFalse(DiscoverCollectionsLayout.hasMultipleTabs(categoryEntries: [], rankingEntries: []))
        XCTAssertTrue(DiscoverCollectionsLayout.hasMultipleTabs(categoryEntries: singleCategoryOnly, rankingEntries: []))
        XCTAssertTrue(DiscoverCollectionsLayout.hasMultipleTabs(categoryEntries: [categoryEntry], rankingEntries: [rankingEntry]))
        XCTAssertTrue(DiscoverCollectionsLayout.hasMultipleTabs(categoryEntries: [rankingEntry], rankingEntries: []))
    }

    func testLegacyDiscoverPrefersCuratedMigratesToTriState() throws {
        let suite = "LegacyDiscoverMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // 无旧键时不写入任何默认值
        XCTAssertFalse(DiscoverDisplayModePreference.migrateLegacyIfNeeded(in: defaults))
        XCTAssertNil(defaults.object(forKey: DiscoverDisplayModePreference.discoverModeStorageKey))

        // true -> curated，并移除旧键
        defaults.set(true, forKey: DiscoverDisplayModePreference.legacyBoolKey)
        XCTAssertEqual(DiscoverDisplayModePreference.stored(in: defaults), .curated)
        XCTAssertTrue(DiscoverDisplayModePreference.migrateLegacyIfNeeded(in: defaults))
        XCTAssertEqual(defaults.string(forKey: DiscoverDisplayModePreference.discoverModeStorageKey), DiscoverDisplayModePreference.curated.rawValue)
        XCTAssertNil(defaults.object(forKey: DiscoverDisplayModePreference.legacyBoolKey))

        // false -> list，并移除旧键；覆盖灯下默认，切回 followTheme 后恢复精选
        defaults.removeObject(forKey: DiscoverDisplayModePreference.discoverModeStorageKey)
        defaults.set(false, forKey: DiscoverDisplayModePreference.legacyBoolKey)
        XCTAssertEqual(DiscoverDisplayModePreference.stored(in: defaults), .list)
        XCTAssertTrue(DiscoverDisplayModePreference.migrateLegacyIfNeeded(in: defaults))
        XCTAssertEqual(defaults.string(forKey: DiscoverDisplayModePreference.discoverModeStorageKey), DiscoverDisplayModePreference.list.rawValue)
        XCTAssertNil(defaults.object(forKey: DiscoverDisplayModePreference.legacyBoolKey))
        XCTAssertEqual(
            DiscoverDisplayModePreference.resolved(in: defaults, themeDefault: AppTheme.dengxia.presentationDefaults.discoverDisplayMode),
            .list
        )
        defaults.set(DiscoverDisplayModePreference.followTheme.rawValue, forKey: DiscoverDisplayModePreference.discoverModeStorageKey)
        XCTAssertEqual(
            DiscoverDisplayModePreference.resolved(in: defaults, themeDefault: AppTheme.dengxia.presentationDefaults.discoverDisplayMode),
            .curated
        )

        // 新键已存在时保留新键，仅清理旧键
        defaults.set(DiscoverDisplayModePreference.list.rawValue, forKey: DiscoverDisplayModePreference.discoverModeStorageKey)
        defaults.set(true, forKey: DiscoverDisplayModePreference.legacyBoolKey)
        XCTAssertFalse(DiscoverDisplayModePreference.migrateLegacyIfNeeded(in: defaults))
        XCTAssertEqual(defaults.string(forKey: DiscoverDisplayModePreference.discoverModeStorageKey), DiscoverDisplayModePreference.list.rawValue)
        XCTAssertNil(defaults.object(forKey: DiscoverDisplayModePreference.legacyBoolKey))
    }

    func testBuiltinThemesResolveDistinctActionLayoutAppearances() {
        let previous = AppTheme.current
        defer { AppTheme.current = previous }

        AppTheme.current = AppTheme.classic
        XCTAssertEqual(BookDetailAppearanceKind.active, .classic)
        XCTAssertFalse(BookDetailAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(CatalogAppearanceKind.active, .classic)
        XCTAssertFalse(CatalogAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(ShelfCoverAppearanceKind.active.headerStyle, .standard)
        XCTAssertEqual(DiscoverAppearanceKind.active, .classic)
        XCTAssertEqual(DiscoverAppearanceKind.active.tabBarStyle, .classicUnderline)

        AppTheme.current = AppTheme.refined
        XCTAssertEqual(BookDetailAppearanceKind.active, .ink)
        XCTAssertTrue(BookDetailAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(CatalogAppearanceKind.active, .ink)
        XCTAssertTrue(CatalogAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(ShelfCoverAppearanceKind.active.headerStyle, .standard)
        XCTAssertEqual(DiscoverAppearanceKind.active, .ink)
        XCTAssertEqual(DiscoverAppearanceKind.active.tabBarStyle, .capsule)

        AppTheme.current = AppTheme.dengxia
        XCTAssertEqual(BookDetailAppearanceKind.active, .dengxia)
        XCTAssertTrue(BookDetailAppearanceKind.active.usesCenteredCoverHero)
        XCTAssertEqual(CatalogAppearanceKind.active, .dengxia)
        XCTAssertTrue(CatalogAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(ShelfCoverAppearanceKind.active.headerStyle, .masthead)
        XCTAssertEqual(DiscoverAppearanceKind.active, .dengxia)
        XCTAssertEqual(DiscoverAppearanceKind.active.tabBarStyle, .plainText)

        AppTheme.current = AppTheme.yelan
        XCTAssertEqual(BookDetailAppearanceKind.active, .yelan)
        XCTAssertTrue(BookDetailAppearanceKind.active.usesSpreadCoverHero)
        XCTAssertEqual(CatalogAppearanceKind.active, .ink)
        XCTAssertTrue(CatalogAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(ShelfCoverAppearanceKind.active.headerStyle, .standard)
        XCTAssertEqual(DiscoverAppearanceKind.active, .yelan)
        XCTAssertEqual(DiscoverAppearanceKind.active.tabBarStyle, .capsule)
    }

    func testMixedImportedLayoutResolvesComponentKindsIndependently() throws {
        let previous = AppTheme.current
        defer { AppTheme.current = previous }

        let dataA = Data(#"{"schemaVersion":1,"id":"test.mix.classic","name":"混搭经典","base":"classic","layout":{"bookDetail":"ink","catalog":"classic","shelfCover":"ink","discoverTabs":"classic","readerChrome":"ink"}}"#.utf8)
        AppTheme.current = try ThemeManifest.parse(dataA).theme
        XCTAssertEqual(BookDetailAppearanceKind.active, .ink)
        XCTAssertEqual(CatalogAppearanceKind.active, .classic)
        XCTAssertEqual(ShelfCoverAppearanceKind.active, .ink)
        XCTAssertEqual(ShelfCoverAppearanceKind.active.headerStyle, .standard)
        XCTAssertEqual(DiscoverAppearanceKind.active, .classic)
        XCTAssertEqual(ReaderChromeAppearanceKind.active, .ink)

        let dataB = Data(#"{"schemaVersion":1,"id":"test.mix.refined","name":"混搭纸墨","base":"refined","layout":{"bookDetail":"classic","catalog":"ink","shelfCover":"classic","discoverTabs":"classic","readerChrome":"classic"}}"#.utf8)
        AppTheme.current = try ThemeManifest.parse(dataB).theme
        XCTAssertEqual(BookDetailAppearanceKind.active, .classic)
        XCTAssertFalse(BookDetailAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(CatalogAppearanceKind.active, .ink)
        XCTAssertTrue(CatalogAppearanceKind.active.usesInkLayout)
        XCTAssertEqual(ShelfCoverAppearanceKind.active, .classic)
        XCTAssertEqual(ShelfCoverAppearanceKind.active.headerStyle, .standard)
        XCTAssertEqual(DiscoverAppearanceKind.active, .classic)
        XCTAssertEqual(ReaderChromeAppearanceKind.active, .classic)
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
