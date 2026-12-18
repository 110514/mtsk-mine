import SwiftUI
import UIKit

enum LocalBookEditField: Hashable { case title, introduction }

struct LocalBookEditAction: ViewModifier {
    let field: LocalBookEditField
    @Binding var active: LocalBookEditField?
    let viewModel: BookDetailViewModel
    var availableHeight: CGFloat = 0

    func body(content: Content) -> some View {
        if let book = viewModel.localBook {
            Group {
                if active == field {
                    LocalBookInlineEditor(field: field, active: $active,
                                          initialText: field == .title ? book.title : (book.introduction ?? ""),
                                          availableHeight: availableHeight) { text in
                        switch field {
                        case .title: try await viewModel.renameLocalBook(to: text)
                        case .introduction: try await viewModel.updateLocalIntroduction(text)
                        }
                    }
                } else {
                    Button { active = field } label: { content.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .disabled(active != nil)
                        .accessibilityHint(field == .title ? "修改书名" : "编辑简介")
                        .accessibilityIdentifier(field == .title ? "detail.local.editTitle" : "detail.local.editIntroduction")
                }
            }
            .id(field)
        } else {
            content
        }
    }
}

private struct LocalBookInlineEditor: View {
    let field: LocalBookEditField
    @Binding var active: LocalBookEditField?
    let initialText: String
    let availableHeight: CGFloat
    let onSave: @MainActor (String) async throws -> Void
    @State private var draft = InlineDraft()
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if field == .title {
                    TitleTextField(initialText: initialText, draft: draft, onSubmit: save)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                } else {
                    IntroductionTextView(initialText: initialText, draft: draft)
                        .frame(height: min(360, max(88, availableHeight * 0.55)))
                }
            }
            .allowsHitTesting(!saving)
            .frame(maxWidth: .infinity)
            .background(Color.primary.opacity(0.04))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            if let message {
                Text(verbatim: message).font(.footnote).foregroundStyle(.red)
            }
            HStack(spacing: 4) {
                Button("取消") {
                    draft.editor?.resignFirstResponder()
                    active = nil
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 44)
                Spacer(minLength: 0)
                Button { save() } label: {
                    Text("保存").opacity(saving ? 0 : 1)
                        .overlay { if saving { ProgressView().tint(.white) } }
                }
                .buttonStyle(.borderedProminent)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .disabled(saving)
        }
        .padding(field == .title ? 8 : 0)
        .background {
            if field == .title { RoundedRectangle(cornerRadius: 12).fill(.regularMaterial) }
        }
    }

    private func save() {
        guard !saving, let editor = draft.editor else { return }
        guard editor.markedTextRange == nil else {
            message = "请先完成输入法选词，再保存。"
            return
        }
        guard let range = editor.textRange(from: editor.beginningOfDocument, to: editor.endOfDocument),
              var text = range.isEmpty ? "" : editor.text(in: range) else {
            message = "无法读取输入内容，请重试。"
            return
        }
        if field == .title {
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { message = "书名不能为空。"; return }
        }
        editor.resignFirstResponder()
        message = nil
        saving = true
        Task { @MainActor in
            do {
                try await onSave(text)
                active = nil
            } catch {
                saving = false
                message = error.localizedDescription
            }
        }
    }
}

@MainActor private final class InlineDraft {
    weak var editor: (UIView & UITextInput)?
}

private struct TitleTextField: UIViewRepresentable {
    let initialText: String
    let draft: InlineDraft
    let onSubmit: @MainActor () -> Void

    func makeUIView(context: Context) -> UITextField {
        let editor = UITextField()
        editor.text = initialText
        editor.placeholder = "书名"
        editor.accessibilityIdentifier = "detail.local.titleText"
        editor.font = .preferredFont(forTextStyle: .headline)
        editor.adjustsFontForContentSizeCategory = true
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.returnKeyType = .done
        editor.delegate = context.coordinator
        draft.editor = editor
        DispatchQueue.main.async { [weak editor] in editor?.becomeFirstResponder() }
        return editor
    }

    func updateUIView(_ editor: UITextField, context: Context) {
        context.coordinator.submit = onSubmit
    }

    func makeCoordinator() -> Coordinator { Coordinator(submit: onSubmit) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var submit: @MainActor () -> Void
        init(submit: @escaping @MainActor () -> Void) { self.submit = submit }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if textField.markedTextRange == nil { submit() }
            return false
        }
    }
}

/// 输入期间由 UITextView 持有草稿。只在创建时填入原文，避免刷新时打断组词或重置光标。
private struct IntroductionTextView: UIViewRepresentable {
    let initialText: String
    let draft: InlineDraft

    func makeUIView(context: Context) -> UITextView {
        let editor = UITextView()
        editor.backgroundColor = .clear
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainerInset = UIEdgeInsets(top: 14, left: 12, bottom: 20, right: 12)
        editor.keyboardDismissMode = .interactive
        editor.alwaysBounceVertical = true
        editor.text = initialText
        editor.accessibilityLabel = "书籍简介"
        editor.accessibilityIdentifier = "detail.local.introductionText"
        draft.editor = editor
        DispatchQueue.main.async { [weak editor] in editor?.becomeFirstResponder() }
        return editor
    }

    func updateUIView(_ editor: UITextView, context: Context) {}
}
