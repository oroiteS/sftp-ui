import SwiftUI

/// Fixed modal header displaying a tinted icon badge, title, and readable subtitle.
public struct SheetHeaderBar: View {
    public let systemImage: String
    public let tint: Color
    public let title: String
    public let subtitle: String
    public let isSubtitleMonospaced: Bool

    /// Creates a `SheetHeaderBar`.
    public init(
        systemImage: String,
        tint: Color = .accentColor,
        title: String,
        subtitle: String,
        isSubtitleMonospaced: Bool = false
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.title = title
        self.subtitle = subtitle
        self.isSubtitleMonospaced = isSubtitleMonospaced
    }

    /// Renders the consistent sheet header bar followed by a bottom divider.
    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(tint.opacity(0.16))
                    Image(systemName: systemImage)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(tint)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(isSubtitleMonospaced ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 15)

            Divider()
        }
        .background(.bar.opacity(0.55))
    }
}

/// Elevated rounded card grouping related form controls under an unclipped section title.
public struct FormSectionCard<Content: View>: View {
    public let title: String
    private let content: Content

    /// Creates a `FormSectionCard`.
    public init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    /// Renders the section title above a bordered elevated card surface.
    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.86))
                .padding(.leading, 2)

            VStack(alignment: .leading, spacing: 12) {
                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )
        }
    }
}

/// Top label row placed above inputs and selectors, with optional trailing `Optional` or `Keychain` pill badge.
public struct FormFieldLabel: View {
    public let title: String
    public let badge: String?
    public let badgeSystemImage: String?
    public let badgeTint: Color

    /// Creates a `FormFieldLabel`.
    public init(
        _ title: String,
        badge: String? = nil,
        badgeSystemImage: String? = nil,
        badgeTint: Color = .secondary
    ) {
        self.title = title
        self.badge = badge
        self.badgeSystemImage = badgeSystemImage
        self.badgeTint = badgeTint
    }

    /// Renders the left-aligned field title and optional right-aligned badge.
    public var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 4)
            if let badge, !badge.isEmpty {
                HStack(spacing: 3) {
                    if let badgeSystemImage {
                        Image(systemName: badgeSystemImage)
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    Text(badge)
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(badgeTint)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(badgeTint.opacity(0.12), in: Capsule())
            }
        }
    }
}

/// High-contrast bordered text input field with top label, focus ring, and crisp light/dark surface contrast.
public struct LabeledInputField: View {
    public let title: String
    public let placeholder: String
    @Binding public var text: String
    public var badge: String?
    public var isMonospaced: Bool
    public var autoFocus: Bool
    public var onSubmit: (() -> Void)?

    @FocusState private var isFocused: Bool

    /// Creates a `LabeledInputField`.
    public init(
        _ title: String,
        placeholder: String,
        text: Binding<String>,
        badge: String? = nil,
        isMonospaced: Bool = false,
        autoFocus: Bool = false,
        onSubmit: (() -> Void)? = nil
    ) {
        self.title = title
        self.placeholder = placeholder
        self._text = text
        self.badge = badge
        self.isMonospaced = isMonospaced
        self.autoFocus = autoFocus
        self.onSubmit = onSubmit
    }

    /// Renders the labeled input well with clear border and focus highlight.
    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !title.isEmpty {
                FormFieldLabel(title, badge: badge)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(isMonospaced ? .system(size: 13.5, design: .monospaced) : .system(size: 13.5))
                .multilineTextAlignment(.leading)
                .focused($isFocused)
                .onSubmit {
                    onSubmit?()
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(
                            isFocused ? Color.accentColor : Color.primary.opacity(0.24),
                            lineWidth: isFocused ? 1.5 : 1
                        )
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    isFocused = true
                }
        }
        .task {
            guard autoFocus else { return }
            try? await Task.sleep(for: .milliseconds(30))
            isFocused = true
        }
    }
}

/// High-contrast bordered secure input field with Keychain badge and inline show/hide password toggle.
public struct LabeledSecureField: View {
    public let title: String
    public let placeholder: String
    @Binding public var text: String
    public var badge: String?

    @State private var isRevealed: Bool = false
    @FocusState private var isFocused: Bool

    /// Creates a `LabeledSecureField`.
    public init(
        _ title: String,
        placeholder: String,
        text: Binding<String>,
        badge: String? = "Keychain"
    ) {
        self.title = title
        self.placeholder = placeholder
        self._text = text
        self.badge = badge
    }

    /// Renders the labeled secure input box with Keychain badge and visibility toggle.
    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FormFieldLabel(
                title,
                badge: badge,
                badgeSystemImage: badge == "Keychain" ? "lock.fill" : nil,
                badgeTint: badge == "Keychain" ? .accentColor : .secondary
            )
            HStack(spacing: 6) {
                Group {
                    if isRevealed {
                        TextField(placeholder, text: $text)
                    } else {
                        SecureField(placeholder, text: $text)
                    }
                }
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .multilineTextAlignment(.leading)
                .focused($isFocused)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isRevealed ? "Hide value" : "Show value")
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: 34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(
                        isFocused ? Color.accentColor : Color.primary.opacity(0.24),
                        lineWidth: isFocused ? 1.5 : 1
                    )
            )
            .contentShape(Rectangle())
            .onTapGesture {
                isFocused = true
            }
        }
    }
}

/// Clearly bordered interactive dropdown selector button visually distinct from text input wells.
public struct BorderedMenuSelector<MenuContent: View>: View {
    public let title: String
    public let systemImage: String?
    public let isPlaceholder: Bool
    private let menuContent: MenuContent

    /// Creates a `BorderedMenuSelector`.
    public init(
        title: String,
        systemImage: String? = nil,
        isPlaceholder: Bool = false,
        @ViewBuilder content: () -> MenuContent
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isPlaceholder = isPlaceholder
        self.menuContent = content()
    }

    /// Renders a bordered control-surface dropdown menu aligned to the standard `34pt` field height.
    public var body: some View {
        Menu {
            menuContent
        } label: {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isPlaceholder ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }
}

/// Bordered `34pt`-tall accessory button (e.g. `Browse…`) aligned pixel-perfectly beside `LabeledInputField`.
public struct FormAccessoryButton: View {
    public let title: String
    public let systemImage: String?
    public let action: () -> Void

    /// Creates a `FormAccessoryButton`.
    public init(_ title: String, systemImage: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    /// Renders the bordered accessory button matching standard field height.
    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12.5))
                }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Fixed bottom action bar shared by modal sheets.
public struct SheetFooterBar<Leading: View, Trailing: View>: View {
    private let leading: Leading
    private let trailing: Trailing

    /// Creates a `SheetFooterBar`.
    public init(
        @ViewBuilder leading: () -> Leading = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.leading = leading()
        self.trailing = trailing()
    }

    /// Renders a top divider and evenly padded bottom button strip.
    public var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                leading
                Spacer()
                trailing
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
        }
        .background(.bar.opacity(0.55))
    }
}
