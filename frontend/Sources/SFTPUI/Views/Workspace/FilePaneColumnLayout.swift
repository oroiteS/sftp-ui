import AppKit
import SwiftUI

/// Computed pixel-exact widths shared between `FilePaneView` column headers and every file row.
public struct FilePaneColumnLayout: Sendable, Equatable {
    public let nameWidth: CGFloat
    public let sizeWidth: CGFloat
    public let modTimeWidth: CGFloat
    public let permWidth: CGFloat
    public let showsPermissions: Bool
    public let totalContentWidth: CGFloat
    public let needsHorizontalScroll: Bool

    /// Width of each inter-column resize handle / gutter between columns.
    public static let handleWidth: CGFloat = 8
    /// Horizontal outer padding on each side of header and file rows.
    public static let horizontalPadding: CGFloat = 12

    /// Default widths when the user has not customized a column.
    public static let defaultSizeWidth: CGFloat = 74
    public static let defaultModTimeWidth: CGFloat = 118
    public static let defaultPermWidth: CGFloat = 80
    /// Minimum comfortable width reserved for the Name column before borrowing space from metadata columns.
    public static let comfortableMinNameWidth: CGFloat = 180
    /// Hard floor for the Name column so filenames are never crushed to a single dot.
    public static let hardMinNameWidth: CGFloat = 140

    /// Allowed drag bounds per column.
    public static let nameRange: ClosedRange<CGFloat> = 120...900
    public static let sizeRange: ClosedRange<CGFloat> = 48...180
    public static let modTimeRange: ClosedRange<CGFloat> = 48...220
    public static let permRange: ClosedRange<CGFloat> = 44...150

    /// Resolves effective widths for the current pane width, prioritizing the Name column when space is tight
    /// unless the user explicitly locked a column width via manual dragging.
    public static func resolve(
        availablePaneWidth: CGFloat,
        showsPermissions: Bool,
        customNameWidth: CGFloat,
        customSizeWidth: CGFloat,
        customModTimeWidth: CGFloat,
        customPermWidth: CGFloat
    ) -> FilePaneColumnLayout {
        let handleCount: CGFloat = showsPermissions ? 4 : 3
        let fixedChrome = (horizontalPadding * 2) + (handleCount * handleWidth)
        let innerAvailable = max(240, availablePaneWidth - fixedChrome)

        let hasCustomName = customNameWidth > 0
        let hasCustomSize = customSizeWidth > 0
        let hasCustomModTime = customModTimeWidth > 0
        let hasCustomPerm = customPermWidth > 0

        var sizeW = hasCustomSize ? clamp(customSizeWidth, to: sizeRange) : defaultSizeWidth
        var modTimeW = hasCustomModTime ? clamp(customModTimeWidth, to: modTimeRange) : defaultModTimeWidth
        var permW = showsPermissions ? (hasCustomPerm ? clamp(customPermWidth, to: permRange) : defaultPermWidth) : 0

        // When space is tight and the user has not locked metadata columns, shrink Modified -> Perms -> Size first
        // so the Name column stays comfortably readable instead of collapsing.
        let desiredNameFloor = hasCustomName ? clamp(customNameWidth, to: nameRange) : comfortableMinNameWidth
        var deficit = (desiredNameFloor + sizeW + modTimeW + permW) - innerAvailable
        if deficit > 0 {
            if !hasCustomModTime {
                let floor: CGFloat = 82
                let canGive = max(0, modTimeW - floor)
                let take = min(canGive, deficit)
                modTimeW -= take
                deficit -= take
            }
            if deficit > 0 && showsPermissions && !hasCustomPerm {
                let floor: CGFloat = 62
                let canGive = max(0, permW - floor)
                let take = min(canGive, deficit)
                permW -= take
                deficit -= take
            }
            if deficit > 0 && !hasCustomSize {
                let floor: CGFloat = 56
                let canGive = max(0, sizeW - floor)
                let take = min(canGive, deficit)
                sizeW -= take
                deficit -= take
            }
        }

        let metaTotal = sizeW + modTimeW + permW
        let remainingForName = innerAvailable - metaTotal
        let nameW: CGFloat
        if hasCustomName {
            nameW = clamp(customNameWidth, to: nameRange)
        } else {
            nameW = max(hardMinNameWidth, remainingForName)
        }

        let requiredContentWidth = fixedChrome + nameW + metaTotal
        let totalWidth = max(availablePaneWidth, requiredContentWidth)
        let needsScroll = requiredContentWidth > availablePaneWidth + 0.5

        return FilePaneColumnLayout(
            nameWidth: nameW,
            sizeWidth: sizeW,
            modTimeWidth: modTimeW,
            permWidth: permW,
            showsPermissions: showsPermissions,
            totalContentWidth: totalWidth,
            needsHorizontalScroll: needsScroll
        )
    }

    /// Clamps `value` into `range`.
    public static func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Interactive macOS column divider handle supporting horizontal drag resizing, `resizeLeftRight` cursor, and double-click reset.
public struct ColumnResizeHandle: View {
    public let currentWidth: CGFloat
    public let range: ClosedRange<CGFloat>
    public let onWidthChange: (CGFloat) -> Void
    public let onReset: () -> Void

    @State private var isHovered: Bool = false
    @State private var dragStartWidth: CGFloat?

    /// Creates a `ColumnResizeHandle`.
    public init(
        currentWidth: CGFloat,
        range: ClosedRange<CGFloat>,
        onWidthChange: @escaping (CGFloat) -> Void,
        onReset: @escaping () -> Void
    ) {
        self.currentWidth = currentWidth
        self.range = range
        self.onWidthChange = onWidthChange
        self.onReset = onReset
    }

    /// Renders an 8pt-wide hit target with a centered 1px divider that highlights on hover or active drag.
    public var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.clear)
            Rectangle()
                .fill(isHovered || dragStartWidth != nil ? Color.accentColor.opacity(0.85) : Color.primary.opacity(0.16))
                .frame(width: isHovered || dragStartWidth != nil ? 2 : 1, height: 14)
                .cornerRadius(1)
        }
        .frame(width: FilePaneColumnLayout.handleWidth, height: 22)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else if dragStartWidth == nil {
                NSCursor.arrow.set()
            }
        }
        .onTapGesture(count: 2) {
            onReset()
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = currentWidth
                        NSCursor.resizeLeftRight.set()
                    }
                    let base = dragStartWidth ?? currentWidth
                    let proposed = FilePaneColumnLayout.clamp(base + value.translation.width, to: range)
                    onWidthChange(proposed)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    if !isHovered {
                        NSCursor.arrow.set()
                    }
                }
        )
    }
}
