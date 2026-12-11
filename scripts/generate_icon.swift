import AppKit
import Foundation

/// Renders a single square PNG icon image into the target iconset directory.
func renderIcon(size: Int, outputURL: URL) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)

    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "GenerateIcon", code: 1)
    }
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let s = CGFloat(size)

    // macOS squircle-like rounded background
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = s * 0.22
    let bgPath = NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner)
    bgPath.addClip()

    let colors = [
        NSColor(calibratedRed: 0.07, green: 0.16, blue: 0.34, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.36, blue: 0.64, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.14, green: 0.62, blue: 0.78, alpha: 1.0).cgColor,
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 0.55, 1.0])!
    cg.drawLinearGradient(
        gradient,
        start: CGPoint(x: rect.minX, y: rect.minY),
        end: CGPoint(x: rect.maxX, y: rect.maxY),
        options: []
    )

    // Subtle top gloss highlight
    let glossRect = CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height * 0.5)
    let glossColors = [
        NSColor(calibratedWhite: 1.0, alpha: 0.14).cgColor,
        NSColor(calibratedWhite: 1.0, alpha: 0.0).cgColor,
    ] as CFArray
    let gloss = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glossColors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        gloss,
        start: CGPoint(x: glossRect.midX, y: glossRect.maxY),
        end: CGPoint(x: glossRect.midX, y: glossRect.minY),
        options: []
    )

    // Dual-pane glass panels
    let paneWidth = rect.width * 0.34
    let paneHeight = rect.height * 0.44
    let paneY = rect.minY + rect.height * 0.28
    let leftPane = CGRect(x: rect.minX + rect.width * 0.12, y: paneY, width: paneWidth, height: paneHeight)
    let rightPane = CGRect(x: rect.maxX - rect.width * 0.12 - paneWidth, y: paneY, width: paneWidth, height: paneHeight)

    NSColor(calibratedWhite: 1.0, alpha: 0.22).setFill()
    NSBezierPath(roundedRect: leftPane, xRadius: s * 0.04, yRadius: s * 0.04).fill()
    NSColor(calibratedWhite: 1.0, alpha: 0.30).setFill()
    NSBezierPath(roundedRect: rightPane, xRadius: s * 0.04, yRadius: s * 0.04).fill()

    // Bidirectional transfer arrows centered across panes
    let strokeWidth = max(1.5, s * 0.048)
    NSColor.white.setStroke()

    /// Draws one horizontal arrow with a triangular arrowhead.
    func drawArrow(y: CGFloat, fromX: CGFloat, toX: CGFloat) {
        let dir: CGFloat = toX > fromX ? 1 : -1
        let head = s * 0.075
        let shaft = NSBezierPath()
        shaft.lineWidth = strokeWidth
        shaft.lineCapStyle = .round
        shaft.lineJoinStyle = .round
        shaft.move(to: CGPoint(x: fromX, y: y))
        shaft.line(to: CGPoint(x: toX, y: y))
        shaft.stroke()

        let tip = NSBezierPath()
        tip.lineWidth = strokeWidth
        tip.lineCapStyle = .round
        tip.lineJoinStyle = .round
        tip.move(to: CGPoint(x: toX - dir * head, y: y + head * 0.72))
        tip.line(to: CGPoint(x: toX, y: y))
        tip.line(to: CGPoint(x: toX - dir * head, y: y - head * 0.72))
        tip.stroke()
    }

    drawArrow(y: rect.midY + s * 0.075, fromX: rect.minX + rect.width * 0.26, toX: rect.maxX - rect.width * 0.24)
    drawArrow(y: rect.midY - s * 0.075, fromX: rect.maxX - rect.width * 0.26, toX: rect.minX + rect.width * 0.24)

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "GenerateIcon", code: 2)
    }
    try png.write(to: outputURL)
}

/// Entrypoint generating a complete macOS `.iconset` directory at the specified path.
func main() throws {
    guard CommandLine.arguments.count >= 2 else {
        fputs("Usage: swift generate_icon.swift <output.iconset>\n", stderr)
        exit(1)
    }
    let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

    let specs: [(String, Int)] = [
        ("icon_16x16.png", 16),
        ("icon_16x16@2x.png", 32),
        ("icon_32x32.png", 32),
        ("icon_32x32@2x.png", 64),
        ("icon_128x128.png", 128),
        ("icon_128x128@2x.png", 256),
        ("icon_256x256.png", 256),
        ("icon_256x256@2x.png", 512),
        ("icon_512x512.png", 512),
        ("icon_512x512@2x.png", 1024),
    ]

    for (name, pixels) in specs {
        try renderIcon(size: pixels, outputURL: iconsetURL.appendingPathComponent(name))
    }
}

try main()
