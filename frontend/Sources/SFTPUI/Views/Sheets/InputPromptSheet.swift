import SwiftUI

/// Reusable high-contrast single-field modal sheet for New File, New Folder, and Rename actions.
public struct InputPromptSheet: View {
    @Bindable public var store: AppStore
    public let request: InputPromptRequest
    @Environment(\.dismiss) private var dismiss

    @State private var text: String = ""

    /// Creates an `InputPromptSheet`.
    public init(store: AppStore, request: InputPromptRequest) {
        self.store = store
        self.request = request
    }

    /// Renders the consistent sheet header, high-contrast bordered input box, and footer actions.
    public var body: some View {
        VStack(spacing: 0) {
            SheetHeaderBar(
                systemImage: headerIcon,
                tint: .accentColor,
                title: request.title,
                subtitle: request.message
            )

            VStack(alignment: .leading, spacing: 12) {
                LabeledInputField(
                    "Name",
                    placeholder: request.placeholder,
                    text: $text,
                    isMonospaced: true,
                    autoFocus: true
                ) {
                    submit()
                }
            }
            .padding(18)

            SheetFooterBar {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(request.confirmLabel) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 420)
        .onAppear {
            text = request.initialValue
        }
    }

    /// Chooses an appropriate SF Symbol matching the prompt operation kind.
    private var headerIcon: String {
        switch request.kind {
        case .newFile: return "doc.badge.plus"
        case .newFolder: return "folder.badge.plus"
        case .rename: return "pencil.line"
        }
    }

    /// Submits the entered text to `AppStore` and closes the sheet.
    private func submit() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        dismiss()
        Task {
            await store.submitInputPrompt(request, value: value)
        }
    }
}
