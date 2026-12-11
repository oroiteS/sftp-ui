import SwiftUI

/// Speed unit choices for custom rate limit entry.
public enum RateLimitUnit: String, CaseIterable, Identifiable {
    case kbps = "KB/s"
    case mbps = "MB/s"

    /// Identifiable conformance.
    public var id: String { rawValue }

    /// Multiplier in bytes per second.
    public var multiplier: Int64 {
        switch self {
        case .kbps: return 1024
        case .mbps: return 1024 * 1024
        }
    }
}

/// Popover for adjusting global upload and download bandwidth limits in real time.
public struct RateLimitPopoverView: View {
    @Bindable public var store: AppStore

    @State private var uploadValueText: String = ""
    @State private var uploadUnit: RateLimitUnit = .mbps
    @State private var downloadValueText: String = ""
    @State private var downloadUnit: RateLimitUnit = .mbps

    /// Creates a `RateLimitPopoverView`.
    public init(store: AppStore) {
        self.store = store
    }

    /// Renders upload/download preset pills and custom KB/s or MB/s inputs.
    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Transfer Rate Limits", systemImage: "speedometer")
                    .font(.headline)
                Spacer()
                Text("Applies live")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Divider()

            limitSection(
                title: "Upload Limit",
                icon: "arrow.up.circle.fill",
                tint: .blue,
                currentBytesPerSec: store.transferStore.rateLimit.uploadBytesPerSec,
                customText: $uploadValueText,
                unit: $uploadUnit
            ) { bytesPerSec in
                applyLimits(
                    upload: bytesPerSec,
                    download: store.transferStore.rateLimit.downloadBytesPerSec
                )
            }

            Divider()

            limitSection(
                title: "Download Limit",
                icon: "arrow.down.circle.fill",
                tint: .green,
                currentBytesPerSec: store.transferStore.rateLimit.downloadBytesPerSec,
                customText: $downloadValueText,
                unit: $downloadUnit
            ) { bytesPerSec in
                applyLimits(
                    upload: store.transferStore.rateLimit.uploadBytesPerSec,
                    download: bytesPerSec
                )
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear {
            syncFieldsFromStore()
        }
    }

    /// Renders one direction's preset buttons and custom numeric input row.
    private func limitSection(
        title: String,
        icon: String,
        tint: Color,
        currentBytesPerSec: Int64,
        customText: Binding<String>,
        unit: Binding<RateLimitUnit>,
        onApply: @escaping (Int64) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(tint)
                Spacer()
                Text(ByteFormatting.formatSpeed(currentBytesPerSec, zeroLabel: "Unlimited"))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(currentBytesPerSec > 0 ? .primary : .secondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 6)], spacing: 6) {
                ForEach(RateLimitConfig.presets, id: \.bytesPerSec) { preset in
                    let selected = currentBytesPerSec == preset.bytesPerSec
                    Button(preset.label) {
                        onApply(preset.bytesPerSec)
                        syncFieldsFromStore()
                    }
                    .buttonStyle(.bordered)
                    .tint(selected ? tint : nil)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 6) {
                TextField("Custom (0 = Unlimited)", text: customText)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit {
                        onApply(parseCustomSpeed(text: customText.wrappedValue, unit: unit.wrappedValue))
                    }
                Picker("", selection: unit) {
                    ForEach(RateLimitUnit.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .labelsHidden()
                .frame(width: 74)
                .controlSize(.small)

                Button("Set") {
                    onApply(parseCustomSpeed(text: customText.wrappedValue, unit: unit.wrappedValue))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    /// Populates custom text fields from the persisted `RateLimitConfig`.
    private func syncFieldsFromStore() {
        let up = store.transferStore.rateLimit.uploadBytesPerSec
        let down = store.transferStore.rateLimit.downloadBytesPerSec
        configureField(bytesPerSec: up, text: &uploadValueText, unit: &uploadUnit)
        configureField(bytesPerSec: down, text: &downloadValueText, unit: &downloadUnit)
    }

    /// Formats a byte-per-second limit into a text field value and unit.
    private func configureField(bytesPerSec: Int64, text: inout String, unit: inout RateLimitUnit) {
        if bytesPerSec <= 0 {
            text = ""
            unit = .mbps
        } else if bytesPerSec >= 1024 * 1024 && bytesPerSec % (1024 * 1024) == 0 {
            text = "\(bytesPerSec / (1024 * 1024))"
            unit = .mbps
        } else {
            text = "\(max(1, bytesPerSec / 1024))"
            unit = .kbps
        }
    }

    /// Converts user-entered speed text and unit into bytes per second.
    private func parseCustomSpeed(text: String, unit: RateLimitUnit) -> Int64 {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value > 0 else {
            return 0
        }
        return Int64((value * Double(unit.multiplier)).rounded())
    }

    /// Pushes updated upload/download limits to the core engine and persists them.
    private func applyLimits(upload: Int64, download: Int64) {
        Task {
            await store.transferStore.updateRateLimit(
                uploadBytesPerSec: upload,
                downloadBytesPerSec: download,
                using: store.coreClient
            )
            store.persistState()
        }
    }
}
