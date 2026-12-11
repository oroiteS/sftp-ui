import SwiftUI

/// Modal sheet for verifying an unknown or changed SSH host key fingerprint (`ssh.hostKeyPrompt`).
public struct HostKeyPromptSheet: View {
    @Bindable public var store: AppStore
    public let prompt: HostKeyPromptEvent

    @State private var saveToKnownHosts: Bool = true

    /// Creates a `HostKeyPromptSheet`.
    public init(store: AppStore, prompt: HostKeyPromptEvent) {
        self.store = store
        self.prompt = prompt
    }

    /// Renders host fingerprint details, mismatch warning when applicable, and Trust/Reject buttons.
    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: prompt.mismatch ? "exclamationmark.shield.fill" : "lock.shield.fill")
                    .font(.title)
                    .foregroundStyle(prompt.mismatch ? .red : .accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(prompt.mismatch ? "Host Key Fingerprint Changed!" : "Verify SSH Host Key")
                        .font(.headline)
                    Text(prompt.mismatch
                         ? "The remote host key does not match ~/.ssh/known_hosts. A man-in-the-middle attack or server reinstall may have occurred."
                         : "The authenticity of host \"\(prompt.hostName)\" cannot be established yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Host")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(prompt.hostName)
                        .font(.system(.caption, design: .monospaced))
                }
                HStack {
                    Text("Key Type")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(prompt.keyType)
                        .font(.system(.caption, design: .monospaced))
                }
                Divider()
                Text("Fingerprint")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(prompt.fingerprint)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(12)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))

            Toggle("Save fingerprint to ~/.ssh/known_hosts", isOn: $saveToKnownHosts)
                .toggleStyle(.checkbox)
                .font(.callout)

            HStack {
                Spacer()
                Button("Reject", role: .cancel) {
                    Task {
                        await store.respondToHostKeyPrompt(prompt, accept: false, saveToKnownHosts: false)
                    }
                }
                .keyboardShortcut(.cancelAction)

                Button(prompt.mismatch ? "Trust Anyway" : "Trust & Connect") {
                    let save = saveToKnownHosts
                    Task {
                        await store.respondToHostKeyPrompt(prompt, accept: true, saveToKnownHosts: save)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(prompt.mismatch ? .red : nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
