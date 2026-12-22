import Foundation
import CoreGraphics

struct ShelfRowBlockFrame: Identifiable, Equatable, Sendable {
    let field: ShelfCustomField
    let style: ShelfFieldStyle
    let text: String
    let frame: CGRect
    var id: ShelfCustomField { field }
}

struct ShelfRowLayoutResult: Equatable, Sendable {
    static let baseInfoHeight: CGFloat = 84
    static let verticalInset: CGFloat = 12
    let infoWidth: CGFloat
    let infoHeight: CGFloat
    let blocks: [ShelfRowBlockFrame]
    let separators: [CGRect]
    /// 字段较多、可读宽度不足时整行拓宽；所有行共用拓宽后的 `infoWidth`。
    let isExpanded: Bool
    var rowHeight: CGFloat { infoHeight + 2 * Self.verticalInset }
}

/// 预览和两种书架共用。每行独立计算，长文本只能消耗本行的剩余宽度；
/// 当字段最多的行无法保证基本可读宽度时，按该行完整宽度拓宽整行。
enum ShelfRowLayoutEngine {
    private struct Item {
        let field: ShelfCustomField
        let style: ShelfFieldStyle
        let text: String
        let size: CGSize
        let trailing: Bool

        var fixedWidth: Bool {
            switch field {
            case .percentage, .unreadCount, .updateStatus, .bookType: return true
            default: return false
            }
        }
    }

    /// 文本块从封面顶部统一位置排起，行数变化（例如本地 PDF 缺少作者/最新章节）不会让书名上下跳动。
    static let topContentInset: CGFloat = 3

    static func layout(
        configuration: BookshelfRowCustomizationConfiguration,
        values: ShelfCustomRowValues,
        canvasWidth: CGFloat,
        measure: (ShelfCustomField, String, ShelfFieldStyle) -> CGSize
    ) -> ShelfRowLayoutResult {
        let baseWidth = canvasWidth.isFinite ? max(canvasWidth, 0) : 0
        guard baseWidth > 0 else {
            return ShelfRowLayoutResult(infoWidth: baseWidth, infoHeight: ShelfRowLayoutResult.baseInfoHeight,
                                        blocks: [], separators: [], isExpanded: false)
        }
        func item(_ field: ShelfCustomField, trailing: Bool) -> Item? {
            let style = configuration.style(for: field)
            let text = values.text(for: field, style: style)
            guard !text.isEmpty else { return nil }
            let size = measure(field, text, style)
            guard size.width.isFinite, size.height.isFinite else { return nil }
            return Item(field: field, style: style, text: text,
                        size: CGSize(width: max(1, ceil(size.width)), height: max(1, ceil(size.height))),
                        trailing: trailing)
        }
        var lines = configuration.lines.map { line in
            line.fields.compactMap { item($0, trailing: line.trailing == $0) }
        }.filter { !$0.isEmpty }
        // 例如仅显示未读数的样式遇到没有目录的书，仍需能识别书籍。
        if lines.isEmpty, let title = item(.title, trailing: false) { lines = [[title]] }

        let preferredGap = preferredGapWidth(configuration.separator)
        let width = resolvedInfoWidth(
            lines: lines, canvasWidth: baseWidth, preferredGap: preferredGap
        )

        // 整行所有可见字段共用同一个字段高度（本行最高的文本块），行距也按该高度推进，
        // 避免同一行内不同字号字段的选框高度、上下边缘不一致，例如本地 PDF 的书名 / 阅读进度 / 读到章节。
        let lineHeights = lines.map { $0.map(\.size.height).max() ?? 0 }
        let fieldHeight = lineHeights.max() ?? 0
        let gaps = CGFloat(max(0, lines.count - 1))
        let spacing = CGFloat(configuration.lineSpacing)
        let height = max(ShelfRowLayoutResult.baseInfoHeight,
                         topContentInset + fieldHeight * CGFloat(lines.count) + gaps * spacing)
        var y = topContentInset
        var blocks: [ShelfRowBlockFrame] = []
        var separators: [CGRect] = []
        for (line, lineHeight) in zip(lines, lineHeights) {
            let gap = gapWidth(configuration.separator, count: line.count, width: width)
            let available = width - CGFloat(line.count - 1) * gap
            let widths = distribute(line, available: available)
            var x: CGFloat = 0
            for (index, entry) in line.enumerated() {
                let w = widths[index]
                if entry.trailing {
                    // 靠右字段即使独占一行也贴住右边缘。
                    x = width - w
                } else if index > 0 {
                    if configuration.separator == .dot, gap >= 6 {
                        let h = min(lineHeight, 16)
                        separators.append(CGRect(x: x + (gap - 6) / 2, y: y + (fieldHeight - h) / 2,
                                                 width: 6, height: h))
                    }
                    x += gap
                }
                // 各字段文字仍在统一的字段框内垂直居中，同一行字段的框高度与上下边缘因此完全一致。
                let frame = CGRect(x: x, y: y, width: w, height: fieldHeight)
                blocks.append(ShelfRowBlockFrame(field: entry.field, style: entry.style, text: entry.text, frame: frame))
                x += w
            }
            y += fieldHeight + spacing
        }
        return ShelfRowLayoutResult(infoWidth: width, infoHeight: height, blocks: blocks, separators: separators,
                                    isExpanded: width > baseWidth + 0.5)
    }

    /// 先找到字段最多的可见行；如果其中一行连基本可读宽度都放不下，就按该行完整理想宽度拓宽。
    /// 所有行随后共用同一 `infoWidth`，让各行左右边界保持一致。
    private static func resolvedInfoWidth(
        lines: [[Item]], canvasWidth: CGFloat, preferredGap: CGFloat
    ) -> CGFloat {
        guard let maxCount = lines.map(\.count).max(), maxCount >= 4 else { return canvasWidth }
        let candidates = lines.filter { $0.count == maxCount }
        let readable: (([Item]) -> CGFloat) = { line in
            line.reduce(0) { $0 + readableMinimumWidth(for: $1) }
                + CGFloat(max(0, line.count - 1)) * preferredGap
        }
        let full: (([Item]) -> CGFloat) = { line in
            line.reduce(0) { $0 + $1.size.width }
                + CGFloat(max(0, line.count - 1)) * preferredGap
        }
        // 字段很多时（6 个及以上）只要理想宽度放不下就拓宽到全部完整显示；
        // 字段较少时仅在连基本可读宽度都放不下时才拓宽，避免普通长书名行横滚。
        let overcrowded = candidates.contains { readable($0) > canvasWidth + 0.5 }
        let manyFieldsNeedFullWidth = maxCount >= 6 && candidates.contains { full($0) > canvasWidth + 0.5 }
        guard overcrowded || manyFieldsNeedFullWidth else { return canvasWidth }
        return max(canvasWidth, ceil(candidates.map(full).max() ?? canvasWidth))
    }

    /// 文本字段至少预留若干个字宽；短字段（百分比、未读数、状态、类型）始终完整显示。
    private static func readableMinimumWidth(for item: Item) -> CGFloat {
        let characters: CGFloat
        switch item.field {
        case .percentage, .unreadCount, .updateStatus, .bookType:
            return item.size.width
        case .title:
            characters = 4
        case .author:
            characters = 3
        case .readingPosition, .latestChapter:
            characters = 5
        }
        let floor = item.size.height * max(1.8, characters * 0.85)
        return min(item.size.width, floor)
    }

    private static func preferredGapWidth(_ separator: ShelfFieldSeparator) -> CGFloat {
        switch separator {
        case .none: return 2
        case .space: return 7
        case .dot: return 12
        }
    }

    private static func gapWidth(_ separator: ShelfFieldSeparator, count: Int, width: CGFloat) -> CGFloat {
        // 极窄窗口也给文本留出至少四分之三的空间。
        min(preferredGapWidth(separator), width / (4 * CGFloat(max(1, count - 1))))
    }

    private static func distribute(_ line: [Item], available: CGFloat) -> [CGFloat] {
        let ideal = line.map(\.size.width)
        guard ideal.reduce(0, +) > available else { return ideal }
        // 先给每段文字留出基本可见空间，再优先补足百分比等短字段。
        var widths = line.map { min($0.size.width, $0.size.height * 1.8) }
        let minimum = widths.reduce(0, +)
        if minimum > available { return widths.map { $0 * available / minimum } }
        var remaining = available - minimum
        for fixed in [true, false] {
            let indices = line.indices.filter { line[$0].fixedWidth == fixed }.sorted {
                ideal[$0] - widths[$0] < ideal[$1] - widths[$1]
            }
            for (offset, index) in indices.enumerated() {
                let extra = min(ideal[index] - widths[index], remaining / CGFloat(indices.count - offset))
                widths[index] += extra
                remaining -= extra
            }
        }
        return widths
    }
}
