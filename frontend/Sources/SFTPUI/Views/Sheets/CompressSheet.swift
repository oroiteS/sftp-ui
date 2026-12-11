import SwiftUI

/// High-contrast native sheet for choosing archive output filename and format (`.zip` or `.tar.gz`).
public struct CompressSheet: View {
    @Bindable public var store: AppStore
    public let request: CompressRequest
    @Environment(\.dismiss) private var dismiss

    @State private var outputName: String = ""
    @State private var format: ArchiveFormat = .zip

    /// Creates a `CompressSheet`.
    public init(store: AppStore, request: CompressRequest) {
        self.store = store
        self.request = request
    }

    /// Renders archive configuration controls and selected target summary.
    public var body: some View {
        VStack(spacing: 0) {
            SheetHeaderBar(
                systemImage: "doc.zipper",
                tint: .orange,
                title: request.side == .remote ? "Compress Remote Items" : "Compress Local Items",
                subtitle: request.workingDir,
                isSubtitleMonospaced: true
            )

            VStack(alignment: .leading, spacing: 14) {
                FormSectionCard("Archive Settings") {
                    LabeledInputField(
                        "Archive Name",
                        placeholder: "release.zip",
                        text: $outputName,
                        isMonospaced: true,
                        autoFocus: true
                    ) {
                        submitCompress()
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        FormFieldLabel("Format")
                        Picker("Format", selection: $format) {
                            ForEach(ArchiveFormat.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .onChange(of: format) { _, nextFormat in
                            updateExtension(to: nextFormat)
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        FormFieldLabel("Selected Items", badge: "\(request.targets.count)")
                        Text(request.targets.joined(separator: ", "))
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(Color.primary.opacity(0.035))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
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

                Button("Compress") {
                    submitCompress()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(outputName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .frame(width: 480)
        .onAppear {
            outputName = "\(request.defaultOutputName)\(format.fileExtension)"
        }
    }

    /// Triggers compression and closes the sheet when `outputName` is non-empty.
    private func submitCompress() {
        let finalName = outputName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalName.isEmpty else { return }
        let chosenFormat = format
        dismiss()
        Task {
            await store.compressArchive(
                request: request,
                outputName: finalName,
                format: chosenFormat
            )
        }
    }

    /// Updates the archive output filename suffix when switching between `.zip` and `.tar.gz`.
    private func updateExtension(to nextFormat: ArchiveFormat) {
        var base = outputName
        if base.lowercased().hasSuffix(".tar.gz") {
            base = String(base.dropLast(".tar.gz".count))
        } else if base.lowercased().hasSuffix(".zip") {
            base = String(base.dropLast(".zip".count))
        }
        outputName = "\(base)\(nextFormat.fileExtension)"
    }
}
