import SwiftUI
import UniformTypeIdentifiers

/// 从目录所在的呈现层打开文件选择器，覆盖层和全屏目录共用同一个入口。
struct CatalogAnnotationExportButton: View {
    let bookTitle: String
    let author: String?
    let entries: [BookAnnotationEntry]
    let onMessage: (String) -> Void

    @State private var document: ReaderExportDocument?
    @State private var isPresented = false

    var body: some View {
        Button(action: export) {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .medium))
                Text("导出")
                    .appFont(size: 13, weight: .medium)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("catalog.annotations.export.button")
        .fileExporter(
            isPresented: $isPresented, document: document,
            contentType: document?.contentType ?? .plainText,
            defaultFilename: document?.suggestedFilename ?? "reader-export.md"
        ) { result in
            switch result {
            case .success: onMessage("导出完成")
            case .failure(let error): onMessage("导出失败：\(error.localizedDescription)")
            }
            document = nil
        }
    }

    private func export() {
        guard !entries.isEmpty else {
            onMessage("暂无划线或笔记")
            return
        }
        let markdown = BookAnnotationExportFormatter.markdown(bookTitle: bookTitle, author: author, entries: entries)
        document = ReaderExportDocument(
            data: Data(markdown.utf8),
            suggestedFilename: BookAnnotationExportFormatter.suggestedFilename(bookTitle: bookTitle),
            contentType: UTType(filenameExtension: "md") ?? .plainText
        )
        isPresented = true
    }
}
