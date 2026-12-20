import Foundation
import AppKit

func makeIcon(outputPath: String, symbolName: String, colors: [NSColor], badge: String? = nil) {
    let size = 1024
    guard let rep = NSBitmapImageRep(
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
    ) else { fatalError("bitmap") }
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { fatalError("ctx") }
    NSGraphicsContext.current = ctx
    let full = NSRect(x: 0, y: 0, width: size, height: size)

    NSColor.clear.setFill()
    full.fill()

    let inset: CGFloat = 44
    let card = NSRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2)
    let radius: CGFloat = 224
    let path = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)

    NSGraphicsContext.saveGraphicsState()
    path.addClip()
    let gradient = NSGradient(colors: colors)!
    gradient.draw(in: path, angle: -45)

    // soft top highlight
    let highlight = NSBezierPath(ovalIn: NSRect(x: -260, y: 590, width: 1350, height: 800))
    NSColor.white.withAlphaComponent(0.14).setFill()
    highlight.fill()
    NSGraphicsContext.restoreGraphicsState()

    // inner border
    NSColor.white.withAlphaComponent(0.20).setStroke()
    let border = NSBezierPath(roundedRect: card.insetBy(dx: 2, dy: 2), xRadius: radius - 2, yRadius: radius - 2)
    border.lineWidth = 5
    border.stroke()

    // SF symbol
    var config = NSImage.SymbolConfiguration(pointSize: 430, weight: .semibold)
    config = config.applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
    if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let symbolSize = symbol.size
        let scale = min(CGFloat(560) / max(symbolSize.width, 1), CGFloat(560) / max(symbolSize.height, 1))
        let drawSize = NSSize(width: symbolSize.width * scale, height: symbolSize.height * scale)
        let drawRect = NSRect(
            x: (CGFloat(size) - drawSize.width) / 2,
            y: (CGFloat(size) - drawSize.height) / 2 + 18,
            width: drawSize.width,
            height: drawSize.height
        )
        symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    if let badge {
        let badgeRect = NSRect(x: 610, y: 88, width: 292, height: 132)
        let bp = NSBezierPath(roundedRect: badgeRect, xRadius: 66, yRadius: 66)
        NSColor.black.withAlphaComponent(0.22).setFill()
        bp.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        bp.lineWidth = 5
        bp.stroke()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 66, weight: .heavy),
            .foregroundColor: NSColor.white
        ]
        let text = NSAttributedString(string: badge, attributes: attrs)
        let ts = text.size()
        text.draw(at: NSPoint(x: badgeRect.midX - ts.width / 2, y: badgeRect.midY - ts.height / 2))
    }

    ctx.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png") }
    try! png.write(to: URL(fileURLWithPath: outputPath))
}

let args = CommandLine.arguments
let output = args.count > 1 ? args[1] : "icon_1024.png"
let kind = args.count > 2 ? args[2] : "app"
if kind == "uninstall" {
    makeIcon(outputPath: output, symbolName: "trash.fill", colors: [
        NSColor(calibratedRed: 0.93, green: 0.22, blue: 0.30, alpha: 1),
        NSColor(calibratedRed: 0.96, green: 0.48, blue: 0.18, alpha: 1)
    ])
} else {
    makeIcon(outputPath: output, symbolName: "text.viewfinder", colors: [
        NSColor(calibratedRed: 0.06, green: 0.42, blue: 0.98, alpha: 1),
        NSColor(calibratedRed: 0.43, green: 0.30, blue: 0.95, alpha: 1)
    ])
}
