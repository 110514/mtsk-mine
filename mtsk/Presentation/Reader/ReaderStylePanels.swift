import SwiftUI

/// 「导入与管理字体、背景」入口按钮。在线与本地阅读器共用同一份。
struct ReaderAppearanceManagementButton: View {
    let action: () -> Void

    var body: some View {
        Button("导入与管理字体、背景", systemImage: "square.and.arrow.down", action: action)
            .appChromeFont(size: 14)
            .foregroundStyle(ReaderSettingsStyle.accent)
            .padding(AppSpacing.compact)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("reader.appearance.manage")
    }
}

/// 排版面板：分区选择 + 排版方案预设 + 调节行。原在线 `readerPaibanDrawer` 抽出，
/// 分区状态收进组件内部，两边传各自的偏好存储与书本范围即可。
struct ReaderTypographyPanel: View {
    @ObservedObject var preferences: ReaderPreferencesStore
    let theme: ReaderThemeOption
    var bookID: String? = nil
    var viewportInsets = EdgeInsets()
    var allowsDialogueHighlight = true

    @State private var section: ReaderTypographySection = .body

    var body: some View {
        VStack(spacing: 0) {
            ReaderTypographySectionPicker(selection: $section)
                .padding(.horizontal, AppSpacing.large)
                .padding(.vertical, AppSpacing.compact)

            ReaderSettingsDivider()

            VStack(spacing: 0) {
                if section == .body {
                    // Section 1: 排版方案预设列表 (1:1 香色闺阁 TextReadPaibanList 样式)
                    ForEach(ReaderLayoutPreset.presets(for: ReaderPreferencesStore.defaultDeviceClass), id: \.id) { preset in
                        let isSelected = preferences.layoutPresetID == preset.id
                        Button {
                            preferences.applyLayoutPreset(preset)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(preset.title)
                                        .appChromeFont(size: 16, weight: isSelected ? .semibold : .regular)
                                        .foregroundStyle(isSelected ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.88))
                                    Text("行距 \(Int(preset.lineSpacing)) · 段距 \(Int(preset.paragraphSpacing)) · 边距 \(Int(preset.horizontalMargin))")
                                        .appChromeFont(size: 12)
                                        .foregroundStyle(ReadingChromeStyle.onChrome(0.44))
                                }
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .appChromeFont(size: 15, weight: .bold)
                                        .foregroundStyle(ReaderSettingsStyle.accent)
                                }
                            }
                            .padding(.horizontal, AppSpacing.large)
                            .padding(.vertical, AppSpacing.compact)
                            .contentShape(Rectangle())
                            .background(isSelected ? ReaderSettingsStyle.accent.opacity(0.08) : Color.clear)
                        }
                        .buttonStyle(.plain)

                        ReaderSettingsDivider()
                    }
                }

                ReaderTypographyAdjustmentRows(preferences: preferences, theme: theme,
                                               bookID: bookID, viewportInsets: viewportInsets,
                                               allowsDialogueHighlight: allowsDialogueHighlight,
                                               selectedSection: $section)
                    .padding(.horizontal, AppSpacing.large)
                    .padding(.vertical, 8)

                if section == .body {
                    Text("字距控制文字之间的留白；可按加减按钮微调。调整后保留阅读位置。")
                        .appChromeFont(size: 12)
                        .foregroundStyle(ReadingChromeStyle.onChrome(0.44))
                        .padding(.horizontal, AppSpacing.large)
                        .padding(.bottom, AppSpacing.compact)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(ReaderSettingsStyle.panelBackground)
    }
}

/// 字体面板：新版为带样张的字体卡片，经典为列表行。原在线 `readerFontDrawer` 抽出，
/// 选中判断与可用性校验留给调用方（`onSelectFont`），这里只负责呈现。
struct ReaderFontPanel: View {
    let fontOptions: [ReaderFontOption]
    /// 已规范化的当前字体名。
    let selectedFontName: String
    @Binding var fontWeight: Double
    let onSelectFont: (ReaderFontOption) -> Void
    let onOpenAppearanceManager: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerFontDrawer.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    private func isSelected(_ option: ReaderFontOption) -> Bool {
        option.fontName == selectedFontName || (option.fontName.isEmpty && selectedFontName.isEmpty)
    }

    /// 新版字体页：每种字体一张卡片，直接用该字体写一句样张；选中的卡片朱砂描边并带勾。
    private var inkBody: some View {
        VStack(spacing: 12) {
            ReaderAppearanceManagementButton(action: onOpenAppearanceManager)

            ReaderSettingsFontWeightStepper(fontWeight: $fontWeight)

            VStack(spacing: 8) {
                ForEach(fontOptions) { option in
                    let selected = isSelected(option)
                    Button {
                        AppHaptics.selection()
                        onSelectFont(option)
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("读书之乐乐何如 Aa")
                                    .font(option.fontName.isEmpty ? .system(size: 19) : .custom(option.fontName, size: 19))
                                    .foregroundStyle(InkReader.text)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                HStack(spacing: 6) {
                                    Text(option.title)
                                        .appChromeFont(size: 12, weight: .semibold)
                                        .foregroundStyle(selected ? InkReader.accent : InkReader.secondary)
                                    if !option.detail.isEmpty {
                                        Text(option.detail)
                                            .appChromeFont(size: 11.5)
                                            .foregroundStyle(InkReader.tertiary)
                                    }
                                }
                            }
                            Spacer(minLength: 8)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .appChromeFont(size: 20, weight: .medium)
                                .foregroundStyle(selected ? InkReader.accent : InkReader.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(selected ? InkReader.accentSoft.opacity(0.55) : InkReader.fill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(InkReader.accent.opacity(selected ? 0.8 : 0), lineWidth: 1.2)
                        )
                        .animation(reduceMotion ? nil : InkReader.selectSpring, value: selected)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(InkReaderPressStyle())
                    .accessibilityIdentifier("reader.font.\(option.id)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private var classicBody: some View {
        VStack(spacing: 0) {
            ReaderAppearanceManagementButton(action: onOpenAppearanceManager)

            ReaderSettingsFontWeightStepper(fontWeight: $fontWeight)
                .padding(.horizontal, AppSpacing.large)
                .padding(.vertical, AppSpacing.compact)

            ReaderSettingsDivider()

            VStack(spacing: 0) {
                ForEach(fontOptions) { option in
                    let selected = isSelected(option)
                    Button {
                        onSelectFont(option)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(option.title)
                                    .font(option.fontName.isEmpty ? .system(size: 16) : .custom(option.fontName, size: 16))
                                    .foregroundStyle(selected ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.88))
                                if !option.detail.isEmpty {
                                    Text(option.detail)
                                        .appChromeFont(size: 12)
                                        .foregroundStyle(ReadingChromeStyle.onChrome(0.44))
                                }
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .appChromeFont(size: 15, weight: .bold)
                                    .foregroundStyle(ReaderSettingsStyle.accent)
                            }
                        }
                        .padding(.horizontal, AppSpacing.large)
                        .padding(.vertical, AppSpacing.compact)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected ? ReaderSettingsStyle.accent.opacity(0.08) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("reader.font.\(option.id)")
                    .accessibilityAddTraits(selected ? .isSelected : [])

                    ReaderSettingsDivider()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .background(ReaderSettingsStyle.panelBackground)
    }
}
