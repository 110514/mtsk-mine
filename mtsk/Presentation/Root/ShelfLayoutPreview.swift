import SwiftUI

enum ShelfPreviewSample: String, CaseIterable, Identifiable {
    case regular, longTitle, pdf, missing
    var id: String { rawValue }

    var title: String {
        switch self {
        case .regular: return String(localized: "普通书籍")
        case .longTitle: return String(localized: "长书名与长章节")
        case .pdf: return String(localized: "本地 PDF")
        case .missing: return String(localized: "信息不全")
        }
    }

    var values: ShelfCustomRowValues {
        switch self {
        case .regular:
            return ShelfCustomRowValues(title: "长宁夜雨", author: "沈知微", readingPosition: "第 18 章 旧伞",
                                        percentage: 0.3642, latestChapter: "第 48 章 渡口", unreadCount: 30,
                                        updateStatus: String(localized: "更新开启"), bookType: String(localized: "文本"))
        case .longTitle:
            return ShelfCustomRowValues(title: "长宁夜雨之南城旧事与一封漂洋过海的家书", author: "檐下听雨的旅人",
                                        readingPosition: "第 109 章 从旧渡口一路向北，直到灯火阑珊处",
                                        percentage: 0.8721, latestChapter: "第 125 章 一场迟到了十年的重逢与久别后的第一场雨",
                                        unreadCount: 16, updateStatus: String(localized: "停更"), bookType: String(localized: "漫画"))
        case .pdf:
            return ShelfCustomRowValues(title: "江南园林图录", readingPosition: "第 126 页", percentage: 0.625, bookType: "PDF")
        case .missing:
            return ShelfCustomRowValues(title: "山间来信")
        }
    }
}

struct ShelfLayoutPreview: View {
    let width: CGFloat
    let presentation: ShelfRowPresentation
    let sample: ShelfPreviewSample
    var selected: ShelfCustomField?
    var select: ((ShelfCustomField) -> Void)?

    static var backgroundColor: Color { ShelfCustomizationTheme.page }

    var body: some View {
        ShelfCustomListRow(presentation: presentation, highlightedField: selected, selectField: select) {
            ShelfPreviewCover(title: String(sample.values.title.prefix(4)))
        }
        .frame(width: ShelfCustomRowMetrics.columnWidth(width))
        .frame(maxWidth: .infinity)
        .background(Self.backgroundColor)
    }
}

private struct ShelfPreviewCover: View {
    let title: String

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 0.04, green: 0.31, blue: 0.28)
            Circle().fill(Color(red: 0.99, green: 0.92, blue: 0.73))
                .frame(width: 21, height: 21).offset(x: 31, y: 13)
            Path { p in
                p.move(to: CGPoint(x: 0, y: 65))
                for point in [CGPoint(x: 22, y: 48), CGPoint(x: 27, y: 51), CGPoint(x: 42, y: 30),
                              CGPoint(x: 60, y: 53), CGPoint(x: 60, y: 84), CGPoint(x: 0, y: 84)] {
                    p.addLine(to: point)
                }
            }.fill(Color(red: 0.24, green: 0.56, blue: 0.48))
            Path { p in
                p.move(to: CGPoint(x: 0, y: 56))
                p.addQuadCurve(to: CGPoint(x: 60, y: 51), control: CGPoint(x: 31, y: 82))
                p.addLine(to: CGPoint(x: 60, y: 84))
                p.addLine(to: CGPoint(x: 0, y: 84))
            }.fill(Color(red: 0.02, green: 0.21, blue: 0.19))
            Rectangle().fill(Color.white.opacity(0.3)).frame(width: 1).offset(x: 5)
            Text(title.map { String($0) }.joined(separator: "\n"))
                .font(.system(size: 11, weight: .medium, design: .serif))
                .foregroundStyle(.white).padding(.leading, 11).padding(.top, 8)
        }
        .frame(width: ShelfCustomRowMetrics.coverWidth, height: ShelfCustomRowMetrics.coverHeight)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct ShelfLayoutThumbnail: View {
    let lines: [ShelfLine]

    var body: some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(ShelfCustomizationTheme.text.opacity(0.2))
                .frame(width: 21, height: 30)
            VStack(alignment: .leading, spacing: lines.count > 5 ? 1 : 3) {
                ForEach(lines.indices, id: \.self) { index in
                    thumbnailLine(lines[index])
                        .frame(height: lines.count > 5 ? 1.5 : 3)
                }
            }
            .frame(width: 46, alignment: .leading)
        }
        .accessibilityHidden(true)
    }

    private func thumbnailLine(_ line: ShelfLine) -> some View {
        let fields = line.fields
        let trailing = line.trailing.flatMap { fields.contains($0) ? $0 : nil }
        let widths = widths(for: fields, trailing: trailing)
        return HStack(spacing: 2) {
            ForEach(fields.indices, id: \.self) { offset in
                let field = fields[offset]
                if field == trailing { Spacer(minLength: 1) }
                Capsule()
                    .fill(ShelfCustomizationTheme.text.opacity(field == .title ? 0.88 : 0.4))
                    .frame(width: widths[offset], height: lines.count > 5 ? 1.5 : 3)
            }
        }
    }

    private func widths(for fields: [ShelfCustomField], trailing: ShelfCustomField?) -> [CGFloat] {
        let count = fields.count
        guard count > 0 else { return [] }
        let gaps = CGFloat(max(0, count - 1)) * 2 + (trailing == nil ? 0 : 3)
        let available = max(6, 46 - gaps)
        let weights: [CGFloat] = fields.map { field in
            if field == .title { return 2.1 }
            if field == .percentage || field == .latestChapter { return 1.35 }
            if field == trailing { return 1.1 }
            return 1
        }
        let total = max(1, weights.reduce(0, +))
        return weights.map { max(2, available * $0 / total) }
    }
}
