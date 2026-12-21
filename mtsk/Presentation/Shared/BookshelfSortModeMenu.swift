import SwiftUI

extension BookshelfSortMode {
    /// One menu definition for Settings and the shelf quick entry.
    /// Native menu toggles own the checkmark, so labels share its leading column and only one item is checked.
    @ViewBuilder
    static func menuItems(selected: BookshelfSortMode, onSelect: @escaping (BookshelfSortMode) -> Void) -> some View {
        ForEach(allCases) { mode in
            Toggle(isOn: Binding(
                get: { mode == selected },
                set: { isOn in
                    if isOn { onSelect(mode) }
                }
            )) {
                Text(mode.title)
            }
        }
    }
}

/// A menu row in Settings that opens the shared Bookshelf sort options.
struct BookshelfSortModeMenuRow: View {
    @Binding var selectionRaw: String
    var title = "书架排序方式"

    private var selectedMode: BookshelfSortMode {
        BookshelfSortMode.fromPersistedValue(selectionRaw)
    }

    var body: some View {
        Menu {
            BookshelfSortMode.menuItems(selected: selectedMode) { mode in
                selectionRaw = mode.rawValue
            }
        } label: {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 12)
                Text(selectedMode.title)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(selectedMode.title))
        .accessibilityIdentifier("settings.bookshelf.sort")
    }
}
