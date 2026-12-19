import SwiftUI

// 目录页操作区的纯外观布局与标签组件。
// 所有 Button、禁用条件、触感反馈、无障碍标签与测试标识由 CatalogPageView 的共享触发器维护。

// MARK: - 经典（classic）

struct CatalogClassicSearchActionBar<SearchField: View, Refresh: View, SwitchSource: View, Reverse: View>: View {
    let background: Color
    private let searchField: SearchField
    private let refresh: Refresh
    private let switchSource: SwitchSource
    private let reverse: Reverse

    init(
        background: Color,
        @ViewBuilder searchField: () -> SearchField,
        @ViewBuilder refresh: () -> Refresh,
        @ViewBuilder switchSource: () -> SwitchSource,
        @ViewBuilder reverse: () -> Reverse
    ) {
        self.background = background
        self.searchField = searchField()
        self.refresh = refresh()
        self.switchSource = switchSource()
        self.reverse = reverse()
    }

    var body: some View {
        HStack(spacing: AppSpacing.xSmall) {
            searchField
            refresh
            switchSource
            reverse
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, AppSpacing.small)
        .padding(.bottom, AppSpacing.small)
        .background(background)
    }
}

struct CatalogClassicHeaderTextLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .appFont(size: 17, weight: .regular)
            .foregroundStyle(AppPalette.navigationTint)
            .frame(minWidth: 40, minHeight: AppControlMetrics.minimumTouchTarget)
            .contentShape(Rectangle())
    }
}

struct CatalogClassicRefreshLabel: View {
    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 15, weight: .regular))
            .foregroundStyle(AppPalette.navigationTint)
            .frame(minWidth: AppControlMetrics.minimumTouchTarget, minHeight: AppControlMetrics.minimumTouchTarget)
            .contentShape(Rectangle())
    }
}

struct CatalogClassicReverseLabel: View {
    var body: some View {
        Image(systemName: "arrow.up.arrow.down")
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(AppPalette.navigationTint)
            .frame(minWidth: 36, minHeight: AppControlMetrics.minimumTouchTarget)
            .contentShape(Rectangle())
    }
}

// MARK: - 纸墨 / 灯下 / 夜阑（ink / dengxia）

struct CatalogInkFloatingControlsBar<ScrollEdge: View, Reverse: View, Refresh: View, SwitchSource: View>: View {
    private let scrollEdge: ScrollEdge
    private let reverse: Reverse
    private let refresh: Refresh
    private let switchSource: SwitchSource

    init(
        @ViewBuilder scrollEdge: () -> ScrollEdge,
        @ViewBuilder reverse: () -> Reverse,
        @ViewBuilder refresh: () -> Refresh,
        @ViewBuilder switchSource: () -> SwitchSource
    ) {
        self.scrollEdge = scrollEdge()
        self.reverse = reverse()
        self.refresh = refresh()
        self.switchSource = switchSource()
    }

    var body: some View {
        HStack(spacing: 10) {
            scrollEdge
            reverse
            refresh
            switchSource
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

struct CatalogFloatingPillLabel: View {
    let systemImage: String
    let title: String
    let outline: Color
    let shadowOpacity: Double

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage).font(.system(size: 12, weight: .bold))
            Text(title).appFont(size: 14, weight: .medium)
        }
        .foregroundStyle(InkPaper.ink)
        .padding(.horizontal, 16)
        .frame(height: 38)
        .background(Capsule(style: .continuous).fill(InkPaper.surface))
        .overlay(Capsule(style: .continuous).strokeBorder(outline, lineWidth: 0.5))
        .shadow(color: .black.opacity(shadowOpacity), radius: 10, x: 0, y: 3)
        .contentShape(Capsule())
    }
}
