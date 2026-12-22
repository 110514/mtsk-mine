import SwiftUI

/// Independent page for customizing the bookshelf side menu.
///
/// Layout follows `ReaderSelectionMenuEditorView`: a native `List` with edit mode
/// active, system reorder controls on the trailing edge, native `Toggle`s, and a
/// destructive "恢复默认" row. Section captions are fixed rows inside one ForEach so
/// items can be dragged across sections via the native reorder gesture.
struct DrawerMenuEditorView: View {
    let customGroups: [BookshelfCustomGroup]

    @Environment(\.dismiss) private var dismiss
    @AppStorage(DrawerMenuConfiguration.storageKey) private var storedJSON = ""
    @State private var configuration: DrawerMenuConfiguration = .standard

    private var defaultValue: DrawerMenuConfiguration {
        DrawerMenuConfiguration.standard(customGroups: customGroups)
    }

    var body: some View {
        List {
            Section {
                Text("调整侧滑菜单的顺序与显示状态。关闭后只会从侧滑菜单隐藏，可随时重新开启；菜单项可在分组之间拖动，「设置」始终保留。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 4, trailing: 20))
            }

            Section {
                ForEach(configuration.flatRows, id: \.self) { row in
                    rowView(row)
                }
                .onMove { source, destination in
                    var next = configuration
                    guard next.applyFlattenedMove(fromOffsets: source, toOffset: destination) else { return }
                    apply(next)
                }
                .deleteDisabled(true)
            } header: {
                Text("功能开关与排序")
            } footer: {
                Text("长按拖动右侧手柄调整顺序，可拖到其他分组；菜单配置随设置一起备份与恢复，开关和排序会即时生效。")
            }

            Section {
                Button("恢复默认", role: .destructive) {
                    AppHaptics.light()
                    apply(defaultValue)
                }
                .disabled(configuration == defaultValue)
                .accessibilityIdentifier("drawer.menu.editor.reset")
            }
        }
        .environment(\.editMode, .constant(.active))
        .appReadableListWidth()
        .inkScrollBackground()
        .hidesNavigationBarCompat(false)
        .navigationTitle("编辑侧滑菜单")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button {
                    AppHaptics.light()
                    dismiss()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 15, weight: .semibold))
                        Text("书架")
                    }
                }
                .accessibilityLabel(Text("返回书架"))
                .accessibilityIdentifier("drawer.menu.editor.back")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
                    .accessibilityIdentifier("drawer.menu.editor.done")
            }
        }
        .onAppear {
            configuration = DrawerMenuConfiguration.current(customGroups: customGroups)
        }
        .onChangeCompat(of: storedJSON) { newValue in
            let decoded = DrawerMenuConfiguration.decoded(from: newValue, customGroups: customGroups)
            if decoded != configuration {
                configuration = decoded
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: DrawerMenuConfiguration.FlatRow) -> some View {
        switch row {
        case .section(let section):
            Text(section.title)
                .font(.system(size: 11, weight: .medium))
                .kerning(1.2)
                .foregroundStyle(InkPaper.inkTertiary)
                .padding(.top, 6)
                .listRowSeparator(.hidden)
                .moveDisabled(true)
                .deleteDisabled(true)
                .accessibilityAddTraits(.isHeader)
        case .entry(let entry):
            entryRow(entry)
        }
    }

    private func entryRow(_ entry: DrawerMenuEntry) -> some View {
        let title = DrawerMenuEntryMetadata.title(for: entry.id, customGroups: customGroups)
        let isRequired = entry.id == DrawerMenuEntryID.settings
        return HStack(spacing: 12) {
            Image(systemName: DrawerMenuEntryMetadata.symbolName(for: entry.id))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(entry.isEnabled ? InkPaper.accent : Color.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(entry.isEnabled ? Color.primary : Color.secondary)
                if isRequired {
                    Text("始终保留")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: Binding(
                get: { configuration.isEnabled(entry.id) },
                set: { newValue in
                    var next = configuration
                    guard next.setEnabled(newValue, forEntryID: entry.id) else { return }
                    apply(next)
                }
            ))
            .labelsHidden()
            .tint(InkPaper.accent)
            .disabled(isRequired)
            .accessibilityIdentifier("drawer.menu.editor.toggle.\(entry.id)")
        }
    }

    private func apply(_ next: DrawerMenuConfiguration) {
        configuration = next
        storedJSON = next.encodedJSONString() ?? ""
    }
}
