import SwiftUI
import AppKit
import Shared

struct MarkdownEditRequest: Identifiable {
    let id = UUID()
    let title: String
    let initialText: String
    let onSave: (String) -> Void
}

struct MarkdownEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let onSave: (String) -> Void
    @State private var text: String

    init(title: String, initialText: String, onSave: @escaping (String) -> Void) {
        self.title = title
        self.onSave = onSave
        _text = State(initialValue: initialText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                IconTile(systemName: "pencil.and.outline", size: 30, colors: [.appAccent, .appIndigo])
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    Text("直接编辑 Markdown；保存后立即更新排版预览与导出内容")
                        .font(.system(size: 9.8))
                        .foregroundStyle(Color.appSecondary)
                }
                Spacer(minLength: 4)
            }

            TextEditor(text: $text)
                .font(.system(size: 12.2, design: .monospaced))
                .foregroundStyle(Color.appLabel)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.appBackground.opacity(0.72))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.appSeparator.opacity(0.65), lineWidth: 0.8)
                )

            HStack(spacing: 8) {
                Text("\(text.count) 字符")
                    .font(.system(size: 9.4, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                    .monospacedDigit()
                Spacer(minLength: 4)
                Button("取消") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    onSave(text)
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 430, idealHeight: 500)
        .background(AppBackground())
    }
}

/// Page-by-page editor used by the whole-book document window.  It keeps a
/// draft per page so a user can edit several pages before saving once.
struct BookDocumentEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var manager: BookScanManager
    let session: BookSession
    @State private var drafts: [String: String]
    @State private var selectedPageID: String?

    init(session: BookSession, manager: BookScanManager) {
        self.session = session
        self.manager = manager
        let editable = session.pages.filter { $0.status == .done }
        _drafts = State(initialValue: Dictionary(uniqueKeysWithValues: editable.map { ($0.id, $0.markdown) }))
        _selectedPageID = State(initialValue: editable.first?.id)
    }

    private var selectedPage: BookPage? {
        guard let selectedPageID else { return nil }
        return session.pages.first(where: { $0.id == selectedPageID })
    }

    private var editablePages: [BookPage] {
        session.pages.filter { $0.status == .done }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                IconTile(systemName: "pencil.and.outline", size: 30, colors: [.appAccent, .appIndigo])
                VStack(alignment: .leading, spacing: 1) {
                    Text("编辑整书内容")
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.appLabel)
                    Text("选择页码后编辑 Markdown；保存会同步更新 book.md 与所有导出")
                        .font(.system(size: 9.8))
                        .foregroundStyle(Color.appSecondary)
                }
                Spacer(minLength: 4)
            }

            HStack(alignment: .top, spacing: 9) {
                pageSidebar
                    .frame(width: 152)
                editorPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                Text("可编辑 \(editablePages.count) / \(session.pages.count) 页")
                    .font(.system(size: 9.4, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.appSecondary)
                Spacer(minLength: 4)
                Button("取消") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("保存全部修改") { saveEdits() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(editablePages.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 680, idealWidth: 760, minHeight: 460, idealHeight: 540)
        .background(AppBackground())
    }

    private var pageSidebar: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 4) {
                ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in
                    let selected = page.id == selectedPageID
                    Button {
                        selectedPageID = page.id
                    } label: {
                        HStack(spacing: 5) {
                            Text("第 \(index + 1) 页")
                                .font(.system(size: 10.8, weight: .semibold))
                                .foregroundStyle(page.status == .done ? (selected ? Color.white : Color.appLabel) : Color.appSecondary)
                            Spacer(minLength: 2)
                            Image(systemName: page.status == .done ? "pencil" : "clock")
                                .font(.system(size: 5.5, weight: .bold))
                                .foregroundStyle(page.status == .done ? (selected ? Color.white : Color.appAccent) : Color.appSecondary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.appAccent : Color.appBackground.opacity(0.42))
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(page.status != .done)
                }
            }
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.appCard.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.appSeparator.opacity(0.52), lineWidth: 0.8)
        )
    }

    @ViewBuilder
    private var editorPane: some View {
        if let page = selectedPage, page.status == .done {
            TextEditor(text: draftBinding(for: page.id))
                .font(.system(size: 12.2, design: .monospaced))
                .foregroundStyle(Color.appLabel)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.appBackground.opacity(0.72))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.appSeparator.opacity(0.65), lineWidth: 0.8)
                )
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.appSecondary)
                Text("请选择已完成解析的页面")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.appSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.appBackground.opacity(0.38), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    private func draftBinding(for id: String) -> Binding<String> {
        Binding(
            get: { drafts[id] ?? "" },
            set: { drafts[id] = $0 }
        )
    }

    private func saveEdits() {
        for page in editablePages {
            let updated = drafts[page.id] ?? page.markdown
            if updated != page.markdown {
                _ = manager.updatePageMarkdown(
                    sessionID: session.id,
                    pageID: page.id,
                    markdown: updated
                )
            }
        }
        dismiss()
    }
}
