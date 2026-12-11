import AppKit
import SwiftUI

/// High-contrast native sheet for adding or editing Local, Remote, or Workspace Pair bookmarks.
public struct BookmarkEditorSheet: View {
    @Bindable public var store: AppStore
    public let existingBookmark: Bookmark?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var kind: BookmarkKind = .local
    @State private var localPath: String = NSHomeDirectory()
    @State private var selectedHostKey: String = ""
    @State private var remotePath: String = "/"

    /// Creates a `BookmarkEditorSheet`.
    public init(store: AppStore, existingBookmark: Bookmark?) {
        self.store = store
        self.existingBookmark = existingBookmark
    }

    /// Renders the high-contrast bookmark editor form with distinct selectors and bordered inputs.
    public var body: some View {
        VStack(spacing: 0) {
            SheetHeaderBar(
                systemImage: "star.fill",
                tint: .orange,
                title: existingBookmark == nil ? "Add Bookmark" : "Edit Bookmark",
                subtitle: "Save a quick shortcut to a local folder, remote path, or paired workspace."
            )

            VStack(alignment: .leading, spacing: 14) {
                FormSectionCard("Bookmark Details") {
                    LabeledInputField(
                        "Bookmark Name",
                        placeholder: "e.g. Production Web",
                        text: $name,
                        autoFocus: true
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        FormFieldLabel("Type")
                        Picker("Type", selection: $kind) {
                            ForEach(BookmarkKind.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }

                FormSectionCard("Target Location") {
                    if kind == .local || kind == .workspacePair {
                        HStack(alignment: .bottom, spacing: 10) {
                            LabeledInputField(
                                "Local Directory Path",
                                placeholder: "e.g. /Users/syn/projects",
                                text: $localPath,
                                isMonospaced: true
                            )
                            FormAccessoryButton("Browse…", systemImage: "folder") {
                                pickLocalDirectory()
                            }
                        }
                    }

                    if kind == .remote || kind == .workspacePair {
                        VStack(alignment: .leading, spacing: 5) {
                            FormFieldLabel("Remote Host")
                            BorderedMenuSelector(
                                title: selectedHostLabel,
                                systemImage: "server.rack",
                                isPlaceholder: selectedHostKey.isEmpty
                            ) {
                                ForEach(availableHostOptions, id: \.key) { option in
                                    Button(option.label) {
                                        selectedHostKey = option.key
                                    }
                                }
                            }
                        }

                        LabeledInputField(
                            "Remote Directory Path",
                            placeholder: "e.g. /var/www/app",
                            text: $remotePath,
                            isMonospaced: true
                        )
                    }
                }
            }
            .padding(18)

            SheetFooterBar {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save Bookmark") {
                    saveAndDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
        }
        .frame(width: 500)
        .onAppear {
            loadInitialValues()
        }
    }

    /// Combined list of user-saved hosts and `~/.ssh/config` hosts for remote bookmark selection.
    private var availableHostOptions: [(key: String, label: String)] {
        var options: [(String, String)] = []
        for saved in store.savedHosts {
            options.append((saved.hostKey, "\(saved.name) (Saved Host)"))
        }
        for cfg in store.sshConfigHosts {
            options.append(("config:\(cfg.alias)", "\(cfg.alias) (SSH Config)"))
        }
        if !selectedHostKey.isEmpty, !options.contains(where: { $0.0 == selectedHostKey }) {
            options.append((selectedHostKey, existingBookmark?.hostDisplayName ?? selectedHostKey))
        }
        return options
    }

    /// Display label currently shown inside the Remote Host dropdown selector.
    private var selectedHostLabel: String {
        if selectedHostKey.isEmpty {
            return "Select a remote host…"
        }
        if let match = availableHostOptions.first(where: { $0.key == selectedHostKey }) {
            return match.label
        }
        return resolveHostDisplayName(for: selectedHostKey)
    }

    /// Validates required fields for the selected bookmark kind.
    private var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch kind {
        case .local:
            return !localPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .remote:
            return !selectedHostKey.isEmpty && !remotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .workspacePair:
            return !localPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !selectedHostKey.isEmpty
                && !remotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Loads initial form state from `existingBookmark` or the active tab.
    private func loadInitialValues() {
        if let bm = existingBookmark {
            name = bm.name
            kind = bm.kind
            localPath = bm.localPath ?? store.activeTab.localPath
            selectedHostKey = bm.hostKey ?? store.activeTab.hostKey ?? ""
            remotePath = bm.remotePath ?? store.activeTab.remotePath
        } else {
            localPath = store.activeTab.localPath
            selectedHostKey = store.activeTab.hostKey ?? availableHostOptions.first?.key ?? ""
            remotePath = store.activeTab.remotePath
        }
    }

    /// Presents an `NSOpenPanel` to pick a local directory for the bookmark.
    private func pickLocalDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        if !localPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: (localPath as NSString).expandingTildeInPath)
        }
        if panel.runModal() == .OK, let url = panel.url {
            localPath = url.path
        }
    }

    /// Saves the bookmark to `AppStore` and dismisses the sheet.
    private func saveAndDismiss() {
        let hostDisplay = resolveHostDisplayName(for: selectedHostKey)
        let bookmark = Bookmark(
            id: existingBookmark?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            kind: kind,
            localPath: (kind == .local || kind == .workspacePair) ? localPath.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            hostKey: (kind == .remote || kind == .workspacePair) ? selectedHostKey : nil,
            hostDisplayName: (kind == .remote || kind == .workspacePair) ? hostDisplay : nil,
            remotePath: (kind == .remote || kind == .workspacePair) ? remotePath.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            sortOrder: existingBookmark?.sortOrder ?? 0
        )
        store.saveBookmark(bookmark)
        dismiss()
    }

    /// Resolves a user-friendly host label for a selected `hostKey`.
    private func resolveHostDisplayName(for hostKey: String) -> String {
        if hostKey.hasPrefix("config:") {
            return String(hostKey.dropFirst("config:".count))
        }
        if let saved = store.savedHosts.first(where: { $0.hostKey == hostKey }) {
            return saved.name
        }
        return hostKey
    }
}
