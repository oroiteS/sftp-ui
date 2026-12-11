import SwiftUI

/// High-contrast native sheet for editing POSIX file permissions (`sftp.chmod`) via checkboxes or octal input.
public struct ChmodSheet: View {
    @Bindable public var store: AppStore
    public let request: ChmodRequest
    @Environment(\.dismiss) private var dismiss

    @State private var mode: UInt32 = 0o644
    @State private var octalText: String = "0644"

    /// Creates a `ChmodSheet`.
    public init(store: AppStore, request: ChmodRequest) {
        self.store = store
        self.request = request
    }

    /// Renders Owner/Group/Other permission toggles synced with a bordered octal input and live preview.
    public var body: some View {
        VStack(spacing: 0) {
            SheetHeaderBar(
                systemImage: "lock.doc.fill",
                tint: .accentColor,
                title: "Change Permissions",
                subtitle: request.entry.path,
                isSubtitleMonospaced: true
            )

            VStack(alignment: .leading, spacing: 14) {
                FormSectionCard("Access Matrix") {
                    permissionRow(label: "Owner", readBit: 0o400, writeBit: 0o200, execBit: 0o100)
                    Divider().opacity(0.45)
                    permissionRow(label: "Group", readBit: 0o040, writeBit: 0o020, execBit: 0o010)
                    Divider().opacity(0.45)
                    permissionRow(label: "Other", readBit: 0o004, writeBit: 0o002, execBit: 0o001)
                }

                FormSectionCard("Octal Mode") {
                    HStack(alignment: .bottom, spacing: 14) {
                        LabeledInputField(
                            "Mode (Octal)",
                            placeholder: "0755",
                            text: $octalText,
                            isMonospaced: true
                        )
                        .frame(width: 120)
                        .onChange(of: octalText) { _, newValue in
                            if let parsed = UInt32(newValue.trimmingCharacters(in: .whitespaces), radix: 8) {
                                mode = parsed & 0o7777
                            }
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            FormFieldLabel("Symbolic Preview")
                            Text(previewModeString)
                                .font(.system(size: 14, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                                )
                        }
                    }
                }
            }
            .padding(18)

            SheetFooterBar {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Apply") {
                    let chosenMode = mode
                    dismiss()
                    Task {
                        await store.applyChmod(request, mode: chosenMode)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 440)
        .onAppear {
            mode = request.entry.mode & 0o7777
            octalText = ByteFormatting.formatOctalMode(mode)
        }
    }

    /// Renders one permission row (Read, Write, Execute) for Owner, Group, or Other.
    private func permissionRow(label: String, readBit: UInt32, writeBit: UInt32, execBit: UInt32) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13.5, weight: .medium))
                .frame(width: 72, alignment: .leading)
            Spacer()
            Toggle("Read", isOn: bitBinding(readBit))
                .toggleStyle(.checkbox)
                .frame(width: 74, alignment: .leading)
            Toggle("Write", isOn: bitBinding(writeBit))
                .toggleStyle(.checkbox)
                .frame(width: 74, alignment: .leading)
            Toggle("Execute", isOn: bitBinding(execBit))
                .toggleStyle(.checkbox)
                .frame(width: 82, alignment: .leading)
        }
        .font(.system(size: 13))
    }

    /// Creates a two-way boolean binding for an individual POSIX permission bit.
    private func bitBinding(_ bit: UInt32) -> Binding<Bool> {
        Binding(
            get: { (mode & bit) != 0 },
            set: { enabled in
                if enabled {
                    mode |= bit
                } else {
                    mode &= ~bit
                }
                octalText = ByteFormatting.formatOctalMode(mode)
            }
        )
    }

    /// Computes a live 10-character preview of the selected POSIX permission bits.
    private var previewModeString: String {
        LocalFileBrowser.formatModeString(mode: mode, isDir: request.entry.isDir, isSymlink: request.entry.isSymlink)
    }
}
