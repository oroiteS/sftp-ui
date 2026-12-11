import AppKit
import SwiftUI

/// High-contrast native sheet for creating or editing a user-saved SSH host with Keychain-backed secrets.
public struct HostEditorSheet: View {
    @Bindable public var store: AppStore
    public let existingHost: SavedHost?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var sshConfigAlias: String = ""
    @State private var hostName: String = ""
    @State private var portText: String = "22"
    @State private var user: String = NSUserName()
    @State private var authType: SSHAuthType = .auto
    @State private var keyPath: String = ""
    @State private var password: String = ""
    @State private var passphrase: String = ""
    @State private var proxyJump: String = ""
    @State private var defaultLocalPath: String = ""
    @State private var defaultRemotePath: String = ""
    @State private var notes: String = ""

    /// Creates a `HostEditorSheet` for creating a new host or editing `existingHost`.
    public init(store: AppStore, existingHost: SavedHost?) {
        self.store = store
        self.existingHost = existingHost
    }

    /// Renders the 3-zone modal (fixed header, scrollable high-contrast form cards, fixed footer).
    public var body: some View {
        VStack(spacing: 0) {
            SheetHeaderBar(
                systemImage: "server.rack",
                tint: .accentColor,
                title: existingHost == nil ? "Add SSH Host" : "Edit SSH Host",
                subtitle: "Use an ~/.ssh/config alias or enter custom connection details. Deleting a saved host never modifies ~/.ssh/config."
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    connectionSection
                    authenticationSection
                    directoriesAndNotesSection
                }
                .padding(18)
            }

            SheetFooterBar {
                if let existingHost {
                    Button("Delete Host…", role: .destructive) {
                        dismiss()
                        store.requestDeleteHost(existingHost)
                    }
                    .buttonStyle(.bordered)
                }
            } trailing: {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save Host") {
                    saveAndDismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .frame(width: 580, height: 640)
        .onAppear {
            loadInitialValues()
        }
    }

    // MARK: - Sections

    /// Connection card containing Display Name, SSH config alias + Import dropdown, Host/Port, and Username/ProxyJump.
    private var connectionSection: some View {
        FormSectionCard("Connection") {
            LabeledInputField(
                "Display Name",
                placeholder: "e.g. Lab 5880",
                text: $name,
                autoFocus: existingHost == nil
            )

            HStack(alignment: .bottom, spacing: 10) {
                LabeledInputField(
                    "~/.ssh/config Alias",
                    placeholder: "e.g. lab-5880",
                    text: $sshConfigAlias,
                    badge: "Optional",
                    isMonospaced: true
                )
                .onChange(of: sshConfigAlias) { _, newValue in
                    autofillIfMatchingConfigAlias(newValue)
                }

                if !store.sshConfigHosts.isEmpty {
                    BorderedMenuSelector(
                        title: "Import Alias…",
                        systemImage: "terminal"
                    ) {
                        ForEach(store.sshConfigHosts) { cfg in
                            Button("\(cfg.alias)  (\(cfg.user ?? NSUserName())@\(cfg.hostName):\(String(cfg.port)))") {
                                applyConfigHost(cfg)
                            }
                        }
                    }
                    .frame(width: 158)
                }
            }

            HStack(alignment: .bottom, spacing: 12) {
                LabeledInputField(
                    "Host / IP Address",
                    placeholder: "e.g. 10.110.2.49",
                    text: $hostName,
                    badge: sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "Optional",
                    isMonospaced: true
                )

                LabeledInputField(
                    "Port",
                    placeholder: "22",
                    text: $portText,
                    isMonospaced: true
                )
                .frame(width: 100)
            }

            HStack(alignment: .bottom, spacing: 12) {
                LabeledInputField(
                    "Username",
                    placeholder: "e.g. root",
                    text: $user,
                    isMonospaced: true
                )

                LabeledInputField(
                    "ProxyJump",
                    placeholder: "e.g. bastion",
                    text: $proxyJump,
                    badge: "Optional",
                    isMonospaced: true
                )
            }
        }
    }

    /// Authentication card containing segmented Auth Method selector, Private Key Path + Browse, and Keychain secrets.
    private var authenticationSection: some View {
        FormSectionCard("Authentication") {
            VStack(alignment: .leading, spacing: 6) {
                FormFieldLabel("Auth Method")
                Picker("Auth Method", selection: $authType) {
                    Text("Auto").tag(SSHAuthType.auto)
                    Text("SSH Agent").tag(SSHAuthType.agent)
                    Text("Private Key").tag(SSHAuthType.key)
                    Text("Password").tag(SSHAuthType.password)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            HStack(alignment: .bottom, spacing: 10) {
                LabeledInputField(
                    "Private Key Path",
                    placeholder: "e.g. ~/.ssh/id_ed25519",
                    text: $keyPath,
                    badge: "Optional",
                    isMonospaced: true
                )
                FormAccessoryButton("Browse…", systemImage: "folder") {
                    pickPrivateKeyFile()
                }
            }

            HStack(alignment: .bottom, spacing: 12) {
                LabeledSecureField(
                    "Password",
                    placeholder: "Enter password (optional)",
                    text: $password,
                    badge: "Keychain"
                )

                LabeledSecureField(
                    "Private Key Passphrase",
                    placeholder: "Enter passphrase (optional)",
                    text: $passphrase,
                    badge: "Keychain"
                )
            }
        }
    }

    /// Default directories and optional notes card with native folder picker for local directory.
    private var directoriesAndNotesSection: some View {
        FormSectionCard("Default Directories & Notes") {
            HStack(alignment: .bottom, spacing: 10) {
                LabeledInputField(
                    "Default Local Directory",
                    placeholder: "e.g. /Users/syn/projects",
                    text: $defaultLocalPath,
                    badge: "Optional",
                    isMonospaced: true
                )
                FormAccessoryButton("Browse…", systemImage: "folder") {
                    pickLocalDirectory()
                }
            }

            LabeledInputField(
                "Default Remote Directory",
                placeholder: "e.g. /data/project",
                text: $defaultRemotePath,
                badge: "Optional",
                isMonospaced: true
            )

            LabeledInputField(
                "Notes",
                placeholder: "Optional notes about this host",
                text: $notes,
                badge: "Optional"
            )
        }
    }

    // MARK: - Actions & Helpers

    /// Indicates whether enough connection identity is present to save.
    private var canSave: Bool {
        let hasAlias = !sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasHost = !hostName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasAlias || hasHost
    }

    /// Populates form fields from `existingHost` and reads existing Keychain credentials.
    private func loadInitialValues() {
        guard let host = existingHost else { return }
        name = host.name
        sshConfigAlias = host.sshConfigAlias
        hostName = host.hostName
        portText = String(host.port)
        user = host.user
        authType = host.authType
        keyPath = host.keyPath
        proxyJump = host.proxyJump
        defaultLocalPath = host.defaultLocalPath
        defaultRemotePath = host.defaultRemotePath
        notes = host.notes
        password = (try? store.keychainStore.readSecret(for: host.hostKey, kind: .password)) ?? ""
        passphrase = (try? store.keychainStore.readSecret(for: host.hostKey, kind: .passphrase)) ?? ""
    }

    /// Fills connection preview fields when the user picks an alias from `~/.ssh/config`.
    private func applyConfigHost(_ cfg: SSHConfigHost) {
        sshConfigAlias = cfg.alias
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = cfg.alias
        }
        hostName = cfg.hostName
        portText = String(cfg.port)
        if let cfgUser = cfg.user, !cfgUser.isEmpty {
            user = cfgUser
        }
        if let firstKey = cfg.identityFiles?.first {
            keyPath = firstKey
        }
        proxyJump = cfg.proxyJump ?? ""
    }

    /// Auto-populates fields when the typed alias exactly matches an entry in `~/.ssh/config`.
    private func autofillIfMatchingConfigAlias(_ typed: String) {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let matched = store.sshConfigHosts.first(where: { $0.alias == trimmed }) else {
            return
        }
        if hostName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hostName = matched.hostName
            portText = String(matched.port)
            if let cfgUser = matched.user, !cfgUser.isEmpty {
                user = cfgUser
            }
            if let firstKey = matched.identityFiles?.first, keyPath.isEmpty {
                keyPath = firstKey
            }
            if proxyJump.isEmpty {
                proxyJump = matched.proxyJump ?? ""
            }
        }
    }

    /// Presents an `NSOpenPanel` to choose an SSH private key file.
    private func pickPrivateKeyFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "\(NSHomeDirectory())/.ssh")
        if panel.runModal() == .OK, let url = panel.url {
            keyPath = url.path
        }
    }

    /// Presents an `NSOpenPanel` to select a default local folder.
    private func pickLocalDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        if !defaultLocalPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: (defaultLocalPath as NSString).expandingTildeInPath)
        }
        if panel.runModal() == .OK, let url = panel.url {
            defaultLocalPath = url.path
        }
    }

    /// Persists the host metadata and Keychain secrets, then closes the sheet.
    private func saveAndDismiss() {
        let trimmedAlias = sshConfigAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedPort = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 22
        let fallbackName = !trimmedAlias.isEmpty ? trimmedAlias : trimmedHost

        let host = SavedHost(
            id: existingHost?.id ?? UUID(),
            name: displayName.isEmpty ? fallbackName : displayName,
            sshConfigAlias: trimmedAlias,
            hostName: trimmedHost,
            port: max(1, min(65535, parsedPort)),
            user: user.trimmingCharacters(in: .whitespacesAndNewlines),
            authType: authType,
            keyPath: keyPath.trimmingCharacters(in: .whitespacesAndNewlines),
            proxyJump: proxyJump.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultLocalPath: defaultLocalPath.trimmingCharacters(in: .whitespacesAndNewlines),
            defaultRemotePath: defaultRemotePath.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: notes
        )
        store.saveHost(host, password: password, passphrase: passphrase)
        dismiss()
    }
}
