import SwiftUI

/// 面板退出动画结束后才恢复进度行，避免面板和底栏在退场时互相挤压。
extension ReaderPanelTransitionState {
    var bottomBarLayout: ReaderBottomBarLayout {
        ReaderBottomBarLayout(showsProgress: usesCatalogZoom || (active == nil && rendered == nil))
    }
}

struct ReaderBottomBarLayout {
    let showsProgress: Bool
    var isInk: Bool { AppSkinLayout.active.readerBars.isInk }
    var background: Color { isInk ? InkChrome.paperBar : ReadingChromeStyle.background }
    var progressHeight: CGFloat { isInk ? 56 : ReadingChromeStyle.stepperHeight }
    var height: CGFloat { ReadingChromeStyle.toolbarHeight + (showsProgress ? progressHeight : 0) }
}

struct ReaderBottomControls: View {
    let layout: ReaderBottomBarLayout
    let stepper: ReaderBottomChapterStepper
    let items: [ReaderBottomBar.Item]
    let animation: Animation

    var body: some View {
        VStack(spacing: 0) {
            if layout.showsProgress {
                stepper
                    .frame(height: layout.progressHeight)
                    .padding(.horizontal, layout.isInk ? 8 : 0)
                    .background(layout.isInk ? Color.clear : ReadingChromeStyle.controlBackground)
                    .overlay(alignment: .top) {
                        if !layout.isInk { ReadingChromeStyle.subtleFill.frame(height: 1) }
                    }
                    .overlay(alignment: .bottom) {
                        if !layout.isInk { ReadingChromeStyle.wellFill.frame(height: 1) }
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ReaderBottomBar(items: items, accent: ReadingChromeStyle.accent, animation: animation)
                .padding(.horizontal, layout.isInk ? 0 : AppSpacing.xSmall)
                .frame(height: ReadingChromeStyle.toolbarHeight)
                .overlay(alignment: .top) {
                    if !layout.isInk { ReadingChromeStyle.hairline.frame(height: 1) }
                }
        }
        .padding(.horizontal, layout.isInk ? 6 : 0)
        .overlay(alignment: .top) {
            if layout.isInk {
                ReadingChromeStyle.onChrome(0.07).frame(height: 0.5).opacity(layout.showsProgress ? 1 : 0)
            } else {
                Color.black.opacity(0.50).frame(height: 1)
            }
        }
        .animation(animation, value: layout.showsProgress)
    }
}

/// 在线阅读器和本地阅读器共用的底栏条目行。
///
/// 只负责条目的视觉切换：纸墨皮肤用 `InkReaderBarIcon`，经典皮肤用位图 `ReaderBottomToolbar`。
/// 条目按 `ReaderCapabilities` 过滤。
struct ReaderBottomBar: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        /// 纸墨皮肤的 SF Symbol；为 nil 时用 `text`（如设置按钮的 “A”）。
        var systemImage: String? = nil
        var text: String? = nil
        let assetName: String
        let selectedAssetName: String
        let isSelected: Bool
        var accessibilityID: String? = nil
        let action: () -> Void
    }

    let items: [Item]
    let accent: Color
    let animation: Animation

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerBars.isInk {
            HStack(spacing: 0) {
                ForEach(items) { item in
                    InkReaderBarIcon(
                        systemImage: item.systemImage,
                        text: item.text,
                        accessibilityLabel: item.title,
                        isSelected: item.isSelected,
                        action: item.action
                    )
                    .catalogZoomSource(enabled: item.id == "catalog")
                }
            }
        } else {
            ReaderBottomToolbar(
                items: items.map { item in
                    ReaderBottomToolbar.Item(
                        id: item.id,
                        title: item.title,
                        assetName: item.assetName,
                        selectedAssetName: item.selectedAssetName,
                        isSelected: item.isSelected,
                        action: item.action,
                        accessibilityID: item.accessibilityID
                    )
                },
                accent: accent,
                animation: animation
            )
        }
    }
}

// MARK: - 条目构造

extension ReaderBottomBar {
    /// 目录、缓存、设置、换源是否显示由能力配置决定。
    static func makeItems(capabilities: ReaderCapabilities, isSelected: (String) -> Bool,
                            action: @escaping (String) -> Void) -> [Item] {
        var items: [Item] = []
        items.append(Item(
            id: "catalog", title: "目录", systemImage: "list.bullet",
            assetName: "target_mulu", selectedAssetName: "target_mulu_hl",
            isSelected: isSelected("catalog")
        ) { action("catalog") })
        if capabilities.showsChapterCache {
            // target_yudu 是「预读」图标，即香色底栏的「缓存」。
            items.append(Item(
                id: "cache", title: "缓存", systemImage: "arrow.down.circle",
                assetName: "target_yudu", selectedAssetName: "target_yudu_hl",
                isSelected: isSelected("cache")
            ) { action("cache") })
        }
        items.append(Item(
            id: "settings", title: "设置", text: "A",
            assetName: "target_zihao", selectedAssetName: "target_zihao_hl",
            isSelected: isSelected("settings")
        ) { action("settings") })
        if capabilities.showsSourceSwitch {
            items.append(Item(
                id: "sourceSwitch", title: "换源", systemImage: "arrow.triangle.2.circlepath",
                assetName: "target_shuaxin", selectedAssetName: "target_shuaxin_hl",
                isSelected: isSelected("sourceSwitch")
            ) { action("sourceSwitch") })
        }
        return items
    }
}
