import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import mtsk

/// 壁纸与日 / 夜模式分离后的切换规则、迁移与可读性测试。
@MainActor
final class ReaderAppearanceSeparationTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var libraryDir: URL!
    private var library: ReaderAppearanceLibrary!
    private var previousGate: PremiumGate?

    override func setUp() {
        super.setUp()
        suiteName = "ReaderAppearanceSeparationTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        libraryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderAppearanceSeparationTests-\(UUID().uuidString)", isDirectory: true)
        previousGate = PremiumGate.current
        PremiumGate.current = nil
        library = ReaderAppearanceLibrary(directory: libraryDir, defaults: defaults)
    }

    override func tearDown() {
        defaults?.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: libraryDir)
        library = nil
        libraryDir = nil
        defaults = nil
        suiteName = nil
        PremiumGate.current = previousGate
        previousGate = nil
        super.tearDown()
    }

    private func palette(_ index: Int, isDark: Bool) throws -> ReaderColorTheme {
        try XCTUnwrap(library.colorTheme(for: index, isDark: isDark), "缺少配色主题 \(index)")
    }

    private func wallpaper(_ index: Int) throws -> ReaderWallpaper {
        try XCTUnwrap(library.wallpapers.first(where: { $0.storageIndex == index }), "缺少壁纸 \(index)")
    }

    // MARK: - 切换规则

    func testSelectingLightPaperInNightModeKeepsNightModeAndDimsWallpaper() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.setAppearanceMode(.night)
        let nightPalette = try palette(21, isDark: true)
        let appliedPalette = try await library.selectColorTheme(nightPalette, for: store, systemScheme: .light)
        XCTAssertTrue(appliedPalette)
        let appliedWallpaper = try await library.selectWallpaper(try wallpaper(22), for: store)
        XCTAssertTrue(appliedWallpaper)

        let selection = store.activeAppearanceSelection
        XCTAssertEqual(selection.mode, .night)
        XCTAssertEqual(selection.nightThemeIndex, 21)
        XCTAssertEqual(selection.dayThemeIndex, 0)
        XCTAssertEqual(selection.wallpaperIndex, 22)

        let resolved = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertTrue(resolved.isDark)
        XCTAssertEqual(resolved.palette.storageIndex, 21)
        XCTAssertEqual(resolved.wallpaper?.storageIndex, 22)
        XCTAssertEqual(resolved.wallpaperOpacity, ReaderWallpaper.lightNightOpacity)
        XCTAssertEqual(resolved.option.customBundledImageName, "ReaderPaperYelanDay")
        XCTAssertEqual(resolved.option.textColor, nightPalette.textColor)
    }

    func testSelectingDarkPaperInDayModeKeepsDayModeAndWashesWallpaper() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.setAppearanceMode(.day)
        let dayPalette = try palette(3, isDark: false)
        let appliedPalette = try await library.selectColorTheme(dayPalette, for: store, systemScheme: .light)
        XCTAssertTrue(appliedPalette)
        let appliedWallpaper = try await library.selectWallpaper(try wallpaper(24), for: store)
        XCTAssertTrue(appliedWallpaper)

        let selection = store.activeAppearanceSelection
        XCTAssertEqual(selection.mode, .day)
        XCTAssertEqual(selection.dayThemeIndex, 3)
        XCTAssertEqual(selection.nightThemeIndex, 11)
        XCTAssertEqual(selection.wallpaperIndex, 24)

        let resolved = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertFalse(resolved.isDark)
        XCTAssertEqual(resolved.palette.storageIndex, 3)
        XCTAssertEqual(resolved.wallpaper?.storageIndex, 24)
        XCTAssertEqual(resolved.wallpaperOpacity, ReaderWallpaper.darkDayOpacity)
        XCTAssertEqual(resolved.option.customBundledImageName, "ReaderPaperYelanNight")
        XCTAssertEqual(resolved.option.textColor, dayPalette.textColor)
    }

    func testDayNightToggleKeepsSharedWallpaperAndRemembersEachPalette() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.setAppearanceMode(.day)
        _ = try await library.selectColorTheme(try palette(3, isDark: false), for: store, systemScheme: .light)
        XCTAssertTrue(store.applyColorThemeSelection(index: 2, isDark: true, customID: nil, clearsWallpaper: false))
        _ = try await library.selectWallpaper(try wallpaper(22), for: store)

        let dayTheme = library.readingTheme(for: store, systemScheme: .light)
        library.toggleNight(for: store, current: dayTheme, followsSystem: true)
        let night = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(store.activeAppearanceMode, .night)
        XCTAssertEqual(night.palette.storageIndex, 2)
        XCTAssertEqual(night.wallpaper?.storageIndex, 22)
        XCTAssertEqual(night.wallpaperOpacity, ReaderWallpaper.lightNightOpacity)

        library.toggleNight(for: store, current: night.option, followsSystem: true)
        let day = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(store.activeAppearanceMode, .day)
        XCTAssertEqual(day.palette.storageIndex, 3)
        XCTAssertEqual(day.wallpaper?.storageIndex, 22)
        XCTAssertEqual(day.wallpaperOpacity, 1.0)
    }

    func testFollowSystemKeepsWallpaperAndSessionOverrideDoesNotPersist() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        XCTAssertEqual(store.activeAppearanceMode, .system)
        XCTAssertTrue(store.autoDarkMode)
        XCTAssertTrue(store.applyColorThemeSelection(index: 3, isDark: false, customID: nil, clearsWallpaper: false))
        XCTAssertTrue(store.applyColorThemeSelection(index: 21, isDark: true, customID: nil, clearsWallpaper: false))
        _ = try await library.selectWallpaper(try wallpaper(24), for: store)

        let light = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertFalse(light.isDark)
        XCTAssertEqual(light.palette.storageIndex, 3)
        XCTAssertEqual(light.wallpaper?.storageIndex, 24)
        XCTAssertEqual(light.wallpaperOpacity, ReaderWallpaper.darkDayOpacity)

        let dark = library.readingAppearance(for: store, systemScheme: .dark)
        XCTAssertTrue(dark.isDark)
        XCTAssertEqual(dark.palette.storageIndex, 21)
        XCTAssertEqual(dark.wallpaper?.storageIndex, 24)
        XCTAssertEqual(dark.wallpaperOpacity, 1.0)

        // 跟随系统时手动切夜：只写会话覆盖，不落盘，重开阅读器恢复跟随系统。
        library.toggleNight(for: store, current: light.option, followsSystem: true)
        let overriddenScheme = try XCTUnwrap(store.sessionAppearanceOverride)
        let overridden = library.readingAppearance(for: store, systemScheme: overriddenScheme)
        XCTAssertTrue(overridden.isDark)
        XCTAssertEqual(overridden.palette.storageIndex, 21)
        XCTAssertEqual(overridden.wallpaper?.storageIndex, 24)

        let reloaded = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        XCTAssertEqual(reloaded.activeAppearanceMode, .system)
        XCTAssertNil(reloaded.sessionAppearanceOverride)
        let reloadedLight = library.readingAppearance(for: reloaded, systemScheme: .light)
        XCTAssertEqual(reloadedLight.palette.storageIndex, 3)
        XCTAssertEqual(reloadedLight.wallpaper?.storageIndex, 24)
    }

    func testSelectingPureColorThemeOnlyUpdatesCurrentModeAndClearsWallpaper() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.setAppearanceMode(.night)
        XCTAssertTrue(store.applyColorThemeSelection(index: 3, isDark: false, customID: nil, clearsWallpaper: false))
        _ = try await library.selectWallpaper(try wallpaper(22), for: store)

        let applied = try await library.selectColorTheme(try palette(2, isDark: true), for: store, systemScheme: .light)
        XCTAssertTrue(applied)
        let selection = store.activeAppearanceSelection
        XCTAssertEqual(selection.mode, .night)
        XCTAssertEqual(selection.nightThemeIndex, 2)
        XCTAssertEqual(selection.dayThemeIndex, 3)
        XCTAssertNil(selection.wallpaperIndex)
        let resolved = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(resolved.palette.storageIndex, 2)
        XCTAssertNil(resolved.wallpaper)

        // 夜间模式下选择日间主题不生效，也不会把明暗模式切回日间。
        let rejected = try await library.selectColorTheme(try palette(3, isDark: false), for: store, systemScheme: .light)
        XCTAssertFalse(rejected)
        let afterRejected = store.activeAppearanceSelection
        XCTAssertEqual(afterRejected.mode, .night)
        XCTAssertEqual(afterRejected.nightThemeIndex, 2)
        XCTAssertEqual(afterRejected.dayThemeIndex, 3)
    }

    // MARK: - 旧数据迁移

    func testLegacyStandardThemeMigratesToSeparateSlots() throws {
        defaults.set(24, forKey: "reader.theme.index")
        defaults.set(3, forKey: "reader.theme.previousIndex")
        defaults.set(21, forKey: "reader.theme.preferredNightIndex")
        defaults.set(false, forKey: "tr_autoDarkModel")
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        let selection = store.activeAppearanceSelection
        XCTAssertEqual(selection.mode, .night)
        XCTAssertEqual(selection.dayThemeIndex, 3)
        XCTAssertEqual(selection.nightThemeIndex, 21)
        XCTAssertEqual(selection.wallpaperIndex, 24)
        XCTAssertTrue(selection.hasExplicitWallpaper)

        let resolved = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertTrue(resolved.isDark)
        XCTAssertEqual(resolved.palette.storageIndex, 21)
        XCTAssertEqual(resolved.wallpaper?.storageIndex, 24)
        // 迁移只读旧键，不改写它们。
        XCTAssertEqual(defaults.integer(forKey: "reader.theme.index"), 24)

        // 切回日间：只换配色主题，深宵壁纸保留并按日间浓度淡化。
        library.toggleNight(for: store, current: resolved.option, followsSystem: true)
        let day = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertFalse(day.isDark)
        XCTAssertEqual(day.palette.storageIndex, 3)
        XCTAssertEqual(day.wallpaper?.storageIndex, 24)
        XCTAssertEqual(day.wallpaperOpacity, ReaderWallpaper.darkDayOpacity)
    }

    func testLegacyPureColorThemeDoesNotCreateWallpaper() throws {
        let legacySuite = "\(suiteName!).pure"
        let legacyDefaults = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(21, forKey: "reader.theme.index")
        legacyDefaults.set(20, forKey: "reader.theme.previousIndex")

        let store = ReaderPreferencesStore(defaults: legacyDefaults, premiumGate: nil)
        let selection = store.activeAppearanceSelection
        XCTAssertEqual(selection.mode, .system)
        XCTAssertEqual(selection.dayThemeIndex, 20)
        XCTAssertEqual(selection.nightThemeIndex, 21)
        XCTAssertNil(selection.wallpaperIndex)
    }

    func testLegacyPaperThemeMigratesDayAndNightFallbackPalettes() throws {
        let legacySuite = "\(suiteName!).paper"
        let legacyDefaults = try XCTUnwrap(UserDefaults(suiteName: legacySuite))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(22, forKey: "reader.theme.index")

        let store = ReaderPreferencesStore(defaults: legacyDefaults, premiumGate: nil)
        let selection = store.activeAppearanceSelection
        XCTAssertEqual(selection.mode, .system)
        XCTAssertEqual(selection.dayThemeIndex, 12)
        XCTAssertEqual(selection.nightThemeIndex, 11)
        XCTAssertEqual(selection.wallpaperIndex, 22)

        let day = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(day.palette.storageIndex, 12)
        XCTAssertEqual(day.wallpaper?.storageIndex, 22)
        XCTAssertEqual(day.wallpaperOpacity, 1.0)
        let night = library.readingAppearance(for: store, systemScheme: .dark)
        XCTAssertEqual(night.palette.storageIndex, 11)
        XCTAssertEqual(night.wallpaper?.storageIndex, 22)
        XCTAssertEqual(night.wallpaperOpacity, ReaderWallpaper.lightNightOpacity)
    }

    func testLegacyProfileDerivesStableSharedWallpaperAcrossSystemScheme() throws {
        var layout = ReaderLayoutPreferences(snapshot: ReaderLayoutSnapshot(), fontName: "", layoutPresetID: "default1")
        layout.fontSize = 21
        let legacy = ReaderBookAppearanceProfile(
            enabled: true,
            mode: .system,
            day: .init(themeIndex: 22, layout: layout),
            night: .init(themeIndex: 11, layout: layout)
        )
        XCTAssertNil(legacy.wallpaperVersion)
        defaults.set(try JSONEncoder().encode(legacy), forKey: ReaderPreferencesStore.bookAppearanceStoragePrefix + "book-legacy")

        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.bindBookAppearance(to: ReaderBookAppearanceScope(bookID: "book-legacy", systemIsDark: false))
        XCTAssertTrue(store.isPerBookAppearanceEnabled)
        let light = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertFalse(light.isDark)
        XCTAssertEqual(light.palette.storageIndex, 12)
        XCTAssertEqual(light.wallpaper?.storageIndex, 22)
        XCTAssertEqual(light.wallpaperOpacity, 1.0)

        // 跟随系统变暗后仍是同一张共用壁纸（来自白天变体的素纸），不会消失或换成另一张。
        store.bindBookAppearance(to: ReaderBookAppearanceScope(bookID: "book-legacy", systemIsDark: true))
        let dark = library.readingAppearance(for: store, systemScheme: .dark)
        XCTAssertTrue(dark.isDark)
        XCTAssertEqual(dark.palette.storageIndex, 11)
        XCTAssertEqual(dark.wallpaper?.storageIndex, 22)
        XCTAssertEqual(dark.wallpaperOpacity, ReaderWallpaper.lightNightOpacity)
    }

    // MARK: - 单书 / 全局方案

    func testProfileSharesSingleWallpaperAcrossDayAndNight() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.bindBookAppearance(to: ReaderBookAppearanceScope(bookID: "book-a", systemIsDark: false))
        var draft = try await store.editGlobalAppearance(using: library, systemIsDark: false)
        draft.globalProfile.enabled = true
        draft.globalProfile.mode = .system
        draft.globalProfile.day.themeIndex = 3
        draft.globalProfile.night.themeIndex = 2
        draft.globalProfile.wallpaperIndex = 22
        draft.globalProfile.wallpaperCustomID = nil
        try await store.saveBookAppearance(draft, using: library)

        let light = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(light.palette.storageIndex, 3)
        XCTAssertEqual(light.wallpaper?.storageIndex, 22)
        XCTAssertEqual(light.wallpaperOpacity, 1.0)

        store.bindBookAppearance(to: ReaderBookAppearanceScope(bookID: "book-a", systemIsDark: true))
        let dark = library.readingAppearance(for: store, systemScheme: .dark)
        XCTAssertEqual(dark.palette.storageIndex, 2)
        XCTAssertEqual(dark.wallpaper?.storageIndex, 22)
        XCTAssertEqual(dark.wallpaperOpacity, ReaderWallpaper.lightNightOpacity)
    }

    func testDisablingGlobalSchemeRestoresDefaultWallpaperAndTheme() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        XCTAssertTrue(store.applyColorThemeSelection(index: 3, isDark: false, customID: nil, clearsWallpaper: false))
        _ = try await library.selectWallpaper(try wallpaper(24), for: store)
        store.bindBookAppearance(to: ReaderBookAppearanceScope(bookID: "book-b", systemIsDark: false))

        var draft = try await store.editGlobalAppearance(using: library, systemIsDark: false)
        draft.globalProfile.enabled = true
        draft.globalProfile.mode = .day
        draft.globalProfile.day.themeIndex = 5
        draft.globalProfile.wallpaperIndex = nil
        try await store.saveBookAppearance(draft, using: library)
        let withScheme = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(withScheme.palette.storageIndex, 5)
        XCTAssertNil(withScheme.wallpaper)

        var disableDraft = try await store.editGlobalAppearance(using: library, systemIsDark: false)
        disableDraft.globalProfile.enabled = false
        try await store.saveBookAppearance(disableDraft, using: library)
        let restored = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(restored.palette.storageIndex, 3)
        XCTAssertEqual(restored.wallpaper?.storageIndex, 24)
    }

    // MARK: - 自定义壁纸与删除引用

    func testCustomImageWallpaperSelectsWithoutChangingModeOrPalette() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.setAppearanceMode(.night)
        _ = try await library.selectColorTheme(try palette(11, isDark: true), for: store, systemScheme: .light)

        let imported = try await library.addTheme(title: "浅色测试图", imageData: Self.solidImageData(white: 0.93))
        let customWallpaper = try XCTUnwrap(library.wallpapers.first(where: { $0.storageIndex == imported.storageIndex }))
        XCTAssertTrue(customWallpaper.isCustom)
        XCTAssertTrue(customWallpaper.isLightTone)

        let applied = try await library.selectWallpaper(customWallpaper, for: store)
        XCTAssertTrue(applied)
        let resolved = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(store.activeAppearanceMode, .night)
        XCTAssertEqual(resolved.palette.storageIndex, 11)
        XCTAssertEqual(resolved.wallpaper?.storageIndex, imported.storageIndex)
        XCTAssertEqual(resolved.wallpaperOpacity, ReaderWallpaper.lightNightOpacity)
        XCTAssertEqual(defaults.string(forKey: ReaderPreferencesStore.wallpaperCustomIDStorageKey), imported.id.uuidString)
        XCTAssertEqual(defaults.integer(forKey: ReaderPreferencesStore.wallpaperIndexStorageKey), imported.storageIndex)
    }

    func testDeletingCustomWallpaperClearsWallpaperSlotWithoutChangingModeOrPalette() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        store.setAppearanceMode(.night)
        _ = try await library.selectColorTheme(try palette(21, isDark: true), for: store, systemScheme: .light)
        let imported = try await library.addTheme(title: "待删除壁纸", imageData: Self.solidImageData(white: 0.93))
        let customWallpaper = try XCTUnwrap(library.wallpapers.first(where: { $0.storageIndex == imported.storageIndex }))
        _ = try await library.selectWallpaper(customWallpaper, for: store)

        let report = library.themeReferences(for: imported, selectedIndex: store.themeIndex)
        XCTAssertTrue(report.usesDefaultWallpaper)
        XCTAssertTrue(report.isReferenced)

        try library.deleteThemeClearingReferences(imported)
        let resolved = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertEqual(store.activeAppearanceMode, .night)
        XCTAssertEqual(resolved.palette.storageIndex, 21)
        XCTAssertNil(resolved.wallpaper)
        XCTAssertNil(store.activeAppearanceSelection.wallpaperIndex)
    }

    // MARK: - 关闭自动深色保持当前外观

    func testDisablingAutoDarkKeepsCurrentBrightnessPaletteAndSharedWallpaper() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        XCTAssertEqual(store.activeAppearanceMode, .system)
        XCTAssertTrue(store.applyColorThemeSelection(index: 3, isDark: false, customID: nil, clearsWallpaper: false))
        XCTAssertTrue(store.applyColorThemeSelection(index: 2, isDark: true, customID: nil, clearsWallpaper: false))
        _ = try await library.selectWallpaper(try wallpaper(24), for: store)

        // 系统深色时关闭自动深色：锁定为夜间，配色主题与壁纸保持关闭前的解析结果。
        let darkBefore = library.readingAppearance(for: store, systemScheme: .dark)
        XCTAssertTrue(darkBefore.isDark)
        store.setGlobalOrStandardAutoDarkMode(false, systemIsDark: true)
        XCTAssertEqual(store.activeAppearanceMode, .night)
        let darkAfter = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertTrue(darkAfter.isDark)
        XCTAssertEqual(darkAfter.palette.storageIndex, darkBefore.palette.storageIndex)
        XCTAssertEqual(darkAfter.wallpaper?.storageIndex, darkBefore.wallpaper?.storageIndex)
        XCTAssertEqual(darkAfter.wallpaperOpacity, darkBefore.wallpaperOpacity)

        // 重新跟随系统后，在系统浅色时关闭：锁定为日间，同样不改变配色主题与壁纸。
        store.setGlobalOrStandardAutoDarkMode(true, systemIsDark: true)
        XCTAssertEqual(store.activeAppearanceMode, .system)
        let lightBefore = library.readingAppearance(for: store, systemScheme: .light)
        XCTAssertFalse(lightBefore.isDark)
        store.setGlobalOrStandardAutoDarkMode(false, systemIsDark: false)
        XCTAssertEqual(store.activeAppearanceMode, .day)
        let lightAfter = library.readingAppearance(for: store, systemScheme: .dark)
        XCTAssertFalse(lightAfter.isDark)
        XCTAssertEqual(lightAfter.palette.storageIndex, lightBefore.palette.storageIndex)
        XCTAssertEqual(lightAfter.wallpaper?.storageIndex, lightBefore.wallpaper?.storageIndex)
        XCTAssertEqual(lightAfter.wallpaperOpacity, lightBefore.wallpaperOpacity)
    }

    func testPDFImageLayoutDayNightToggleFromFollowSystemTurnsNightFirst() {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        XCTAssertEqual(store.activeAppearanceMode, .system)
        let initial = library.readingAppearance(for: store, systemScheme: nil)
        XCTAssertFalse(initial.isDark)

        library.toggleNight(for: store, current: initial.option, followsSystem: false)
        XCTAssertEqual(store.activeAppearanceMode, .night)
        let night = library.readingAppearance(for: store, systemScheme: nil)
        XCTAssertTrue(night.isDark)
        XCTAssertEqual(night.palette.storageIndex, ReaderColorTheme.nightFallbackIndex)

        library.toggleNight(for: store, current: night.option, followsSystem: false)
        XCTAssertEqual(store.activeAppearanceMode, .day)
        XCTAssertFalse(library.readingAppearance(for: store, systemScheme: nil).isDark)
    }

    func testExplicitAutoDarkModeSetterLocksCurrentDisplayedBrightness() {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        XCTAssertTrue(store.applyColorThemeSelection(index: 3, isDark: false, customID: nil, clearsWallpaper: false))
        XCTAssertTrue(store.applyColorThemeSelection(index: 2, isDark: true, customID: nil, clearsWallpaper: false))

        store.setAutoDarkMode(false, systemIsDark: true)
        XCTAssertEqual(store.activeAppearanceMode, .night)
        XCTAssertFalse(store.autoDarkMode)
        XCTAssertTrue(library.readingAppearance(for: store, systemScheme: .light).isDark)
        XCTAssertEqual(library.readingAppearance(for: store, systemScheme: .light).palette.storageIndex, 2)

        store.setAutoDarkMode(true, systemIsDark: false)
        XCTAssertEqual(store.activeAppearanceMode, .system)
        XCTAssertTrue(store.autoDarkMode)
        XCTAssertFalse(library.readingAppearance(for: store, systemScheme: .light).isDark)

        store.setAutoDarkMode(false, systemIsDark: false)
        XCTAssertEqual(store.activeAppearanceMode, .day)
        XCTAssertFalse(store.autoDarkMode)
        XCTAssertFalse(library.readingAppearance(for: store, systemScheme: .dark).isDark)
        XCTAssertEqual(library.readingAppearance(for: store, systemScheme: .dark).palette.storageIndex, 3)
    }

    // MARK: - 默认层自定义配色主题的 ID 持久化与跨设备恢复

    func testCustomColorThemeCustomIDPersistsAndClearsForStandardSlot() async throws {
        let store = ReaderPreferencesStore(defaults: defaults, premiumGate: nil)
        let imported = try await library.addTheme(
            title: "自定义日间纯色",
            imageData: nil,
            background: "F4EFE4",
            text: "222222",
            secondary: "666666"
        )
        let customPalette = try XCTUnwrap(library.colorThemes.first(where: { $0.storageIndex == imported.storageIndex }))
        let applied = try await library.selectColorTheme(customPalette, for: store, systemScheme: .light)
        XCTAssertTrue(applied)
        XCTAssertEqual(defaults.integer(forKey: ReaderPreferencesStore.dayThemeIndexStorageKey), imported.storageIndex)
        XCTAssertEqual(defaults.string(forKey: ReaderPreferencesStore.dayThemeCustomIDStorageKey), imported.id.uuidString)

        // 改回内置纯色主题时移除自定义 ID。
        XCTAssertTrue(store.applyColorThemeSelection(index: 3, isDark: false, customID: nil, clearsWallpaper: false))
        XCTAssertEqual(defaults.integer(forKey: ReaderPreferencesStore.dayThemeIndexStorageKey), 3)
        XCTAssertNil(defaults.object(forKey: ReaderPreferencesStore.dayThemeCustomIDStorageKey))

        // 删除被引用的自定义纯色主题：主题槽回退默认日间主题，同时清理自定义 ID。
        _ = try await library.selectColorTheme(customPalette, for: store, systemScheme: .light)
        try library.deleteThemeClearingReferences(imported)
        XCTAssertEqual(defaults.integer(forKey: ReaderPreferencesStore.dayThemeIndexStorageKey), ReaderColorTheme.dayFallbackIndex)
        XCTAssertNil(defaults.object(forKey: ReaderPreferencesStore.dayThemeCustomIDStorageKey))
        XCTAssertEqual(store.activeAppearanceSelection.dayThemeIndex, ReaderColorTheme.dayFallbackIndex)
    }

    func testBackupRestoreReconcilesStandardCustomThemeByIDAcrossDevices() async throws {
        // 设备 A：导入一个自定义日间纯色主题并选为默认日间主题（本机索引 -1）。
        let suiteA = "\(suiteName!).restoreA"
        let defaultsA = try XCTUnwrap(UserDefaults(suiteName: suiteA))
        let dirA = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderAppearanceSeparationTests-restoreA-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            try? FileManager.default.removeItem(at: dirA)
        }
        let libraryA = ReaderAppearanceLibrary(directory: dirA, defaults: defaultsA)
        let storeA = ReaderPreferencesStore(defaults: defaultsA, premiumGate: nil)
        let imported = try await libraryA.addTheme(
            title: "自定义日间纯色",
            imageData: nil,
            background: "F4EFE4",
            text: "222222",
            secondary: "666666"
        )
        let paletteA = try XCTUnwrap(libraryA.colorThemes.first(where: { $0.storageIndex == imported.storageIndex }))
        XCTAssertTrue(try await libraryA.selectColorTheme(paletteA, for: storeA, systemScheme: .light))
        let records = try MeViewModel.collectBackupSettings(userDefaults: defaultsA, appearanceLibrary: libraryA)
        let validated = try BackupPackage.validatedSettings(records)

        // 设备 B：同一 UUID 的自定义主题落在另一个负索引 -2（本机 -1 是另一款主题），恢复后应按 ID 重映射。
        let suiteB = "\(suiteName!).restoreB"
        let defaultsB = try XCTUnwrap(UserDefaults(suiteName: suiteB))
        let dirB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderAppearanceSeparationTests-restoreB-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaultsB.removePersistentDomain(forName: suiteB)
            try? FileManager.default.removeItem(at: dirB)
        }
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        let unrelated = ReaderImportedTheme(
            id: UUID(), storageIndex: -1, title: "本机其他自定义", imageFileName: nil, bundledImageName: nil,
            style: .fill, backgroundHex: "EEF2F5", textHex: "222222", secondaryHex: "666666", imageOpacity: nil
        )
        let matching = ReaderImportedTheme(
            id: imported.id, storageIndex: -2, title: imported.title, imageFileName: nil, bundledImageName: nil,
            style: .fill, backgroundHex: "F4EFE4", textHex: "222222", secondaryHex: "666666", imageOpacity: nil
        )
        let manifest = try JSONEncoder().encode(
            RestoreTestManifest(fonts: [], themes: [unrelated, matching], nextThemeIndex: -3)
        )
        try manifest.write(to: dirB.appendingPathComponent("manifest.json"), options: .atomic)
        let libraryB = ReaderAppearanceLibrary(directory: dirB, defaults: defaultsB)
        XCTAssertNil(libraryB.loadError)

        let fallbackB = try MeViewModel.applyBackupSettings(validated, userDefaults: defaultsB, appearanceLibrary: libraryB)
        XCTAssertFalse(fallbackB.hasFallback)
        XCTAssertEqual(defaultsB.object(forKey: ReaderPreferencesStore.dayThemeIndexStorageKey) as? Int, -2)
        XCTAssertEqual(defaultsB.string(forKey: ReaderPreferencesStore.dayThemeCustomIDStorageKey), imported.id.uuidString)
        let storeB = ReaderPreferencesStore(defaults: defaultsB, premiumGate: nil)
        let resolvedB = libraryB.readingAppearance(for: storeB, systemScheme: .light)
        XCTAssertEqual(resolvedB.palette.id, imported.id.uuidString)
        XCTAssertEqual(resolvedB.palette.storageIndex, -2)

        // 设备 C：没有该 UUID 的自定义主题，恢复时回退默认日间主题并上报。
        let suiteC = "\(suiteName!).restoreC"
        let defaultsC = try XCTUnwrap(UserDefaults(suiteName: suiteC))
        let dirC = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderAppearanceSeparationTests-restoreC-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaultsC.removePersistentDomain(forName: suiteC)
            try? FileManager.default.removeItem(at: dirC)
        }
        let libraryC = ReaderAppearanceLibrary(directory: dirC, defaults: defaultsC)
        let fallbackC = try MeViewModel.applyBackupSettings(validated, userDefaults: defaultsC, appearanceLibrary: libraryC)
        XCTAssertTrue(fallbackC.standardDayFellBack)
        XCTAssertFalse(fallbackC.standardNightFellBack)
        XCTAssertTrue(fallbackC.hasFallback)
        XCTAssertEqual(defaultsC.object(forKey: ReaderPreferencesStore.dayThemeIndexStorageKey) as? Int, ReaderColorTheme.dayFallbackIndex)
        XCTAssertNil(defaultsC.object(forKey: ReaderPreferencesStore.dayThemeCustomIDStorageKey))
        XCTAssertTrue(fallbackC.noticeMessage?.contains("默认日间") == true)
    }

    private struct RestoreTestManifest: Encodable {
        let fonts: [ReaderImportedFont]
        let themes: [ReaderImportedTheme]
        let nextThemeIndex: Int
    }

    // MARK: - 可读性

    func testAllBuiltInPaletteWallpaperModeCombinationsMeetBodyContrast() throws {
        let papers = library.wallpapers.filter { !$0.isCustom }
        XCTAssertFalse(papers.isEmpty)
        for isDark in [false, true] {
            let palettes = library.colorThemes(for: isDark)
            XCTAssertFalse(palettes.isEmpty)
            for palette in palettes {
                for wallpaper in papers {
                    let resolved = ReaderResolvedAppearance(isDark: isDark, palette: palette, wallpaper: wallpaper)
                    let background = Self.compositedBackground(option: resolved.option, wallpaper: wallpaper, isDark: isDark)
                    let text = Self.effectiveText(resolved.option.textColor, over: background)
                    let ratio = Self.contrastRatio(text, background)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        4.5,
                        "\(palette.title) × \(wallpaper.title) × \(isDark ? "夜间" : "日间") 对比度 \(ratio)"
                    )
                }
            }
        }
    }

    // MARK: - 辅助

    private static func solidImageData(white: CGFloat) -> Data {
        let size = CGSize(width: 32, height: 32)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: white, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return image.pngData()!
    }

    private static func rgba(_ color: Color) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) { return (r, g, b, a) }
        var white: CGFloat = 0
        if ui.getWhite(&white, alpha: &a) { return (white, white, white, a) }
        return (0, 0, 0, 1)
    }

    /// 以内置纸张的实测平均亮度近似壁纸色调，按解析后的浓度叠到配色主题底色上。
    private static func compositedBackground(
        option: ReaderThemeOption,
        wallpaper: ReaderWallpaper,
        isDark: Bool
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let base = rgba(option.fallbackBackgroundColor)
        let tone: CGFloat = wallpaper.isLightTone ? (237.8 / 255) : (25.2 / 255)
        let opacity = CGFloat(wallpaper.opacity(isDark: isDark))
        return (
            base.r + opacity * (tone - base.r),
            base.g + opacity * (tone - base.g),
            base.b + opacity * (tone - base.b)
        )
    }

    private static func effectiveText(
        _ color: Color,
        over background: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let text = rgba(color)
        return (
            text.r * text.a + background.r * (1 - text.a),
            text.g * text.a + background.g * (1 - text.a),
            text.b * text.a + background.b * (1 - text.a)
        )
    }

    private static func linear(_ channel: CGFloat) -> CGFloat {
        channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }

    private static func luminance(_ rgb: (r: CGFloat, g: CGFloat, b: CGFloat)) -> CGFloat {
        0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
    }

    private static func contrastRatio(
        _ foreground: (r: CGFloat, g: CGFloat, b: CGFloat),
        _ background: (r: CGFloat, g: CGFloat, b: CGFloat)
    ) -> CGFloat {
        let first = luminance(foreground)
        let second = luminance(background)
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
