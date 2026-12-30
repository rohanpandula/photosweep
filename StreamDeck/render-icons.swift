import AppKit
import Foundation

// Generates crisp Darkroom @1x and @2x PNG assets for dev.photosweep.deck.sdPlugin/images/
let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "StreamDeck/dev.photosweep.deck.sdPlugin/images", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func renderPng(name: String, baseSize: Int, symbol: String, color: NSColor, bg: NSColor? = nil) {
    for scale in [1, 2] {
        let px = baseSize * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: px,
            pixelsHigh: px,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { continue }
        rep.size = NSSize(width: baseSize, height: baseSize)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

        let rect = NSRect(x: 0, y: 0, width: baseSize, height: baseSize)
        if let bg {
            bg.setFill()
            let inset = rect.insetBy(dx: 2, dy: 2)
            NSBezierPath(roundedRect: inset, xRadius: CGFloat(baseSize) * 0.18, yRadius: CGFloat(baseSize) * 0.18).fill()
            color.withAlphaComponent(0.45).setStroke()
            let strokePath = NSBezierPath(roundedRect: inset, xRadius: CGFloat(baseSize) * 0.18, yRadius: CGFloat(baseSize) * 0.18)
            strokePath.lineWidth = 1.5
            strokePath.stroke()
        }

        if let baseImg = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(baseSize) * (bg == nil ? 0.62 : 0.44), weight: .semibold)
                .applying(NSImage.SymbolConfiguration(hierarchicalColor: color))
            if let img = baseImg.withSymbolConfiguration(cfg) {
                let isz = img.size
                let dx = (CGFloat(baseSize) - isz.width) / 2
                let dy = (CGFloat(baseSize) - isz.height) / 2
                img.draw(in: NSRect(x: dx, y: dy, width: isz.width, height: isz.height))
            }
        }
        NSGraphicsContext.restoreGraphicsState()

        let suffix = scale == 2 ? "@2x.png" : ".png"
        let url = outDir.appendingPathComponent("\(name)\(suffix)")
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

let cardBg = NSColor(red: 0.098, green: 0.114, blue: 0.141, alpha: 1.0)
let teal = NSColor(red: 0.18, green: 0.83, blue: 0.75, alpha: 1.0)
let green = NSColor(red: 0.16, green: 0.78, blue: 0.56, alpha: 1.0)
let orange = NSColor(red: 0.96, green: 0.42, blue: 0.22, alpha: 1.0)
let red = NSColor(red: 0.94, green: 0.29, blue: 0.30, alpha: 1.0)
let amber = NSColor(red: 0.96, green: 0.66, blue: 0.22, alpha: 1.0)
let slate = NSColor(red: 0.65, green: 0.70, blue: 0.78, alpha: 1.0)
let indigo = NSColor(red: 0.45, green: 0.52, blue: 0.98, alpha: 1.0)

renderPng(name: "plugin", baseSize: 144, symbol: "sparkles.rectangle.stack", color: teal, bg: cardBg)
renderPng(name: "category", baseSize: 28, symbol: "sparkles.rectangle.stack", color: .white)
renderPng(name: "offline_key", baseSize: 72, symbol: "photo.stack", color: slate, bg: cardBg)
renderPng(name: "ic_keep", baseSize: 40, symbol: "checkmark.circle.fill", color: green)
renderPng(name: "ic_clean", baseSize: 40, symbol: "scissors", color: teal)
renderPng(name: "ic_move", baseSize: 40, symbol: "arrow.up.right.square.fill", color: orange)
renderPng(name: "ic_delete", baseSize: 40, symbol: "trash.fill", color: red)
renderPng(name: "ic_stage", baseSize: 40, symbol: "folder.badge.plus", color: amber)
renderPng(name: "ic_undo", baseSize: 40, symbol: "arrow.uturn.backward.circle.fill", color: slate)
renderPng(name: "ic_loupe", baseSize: 40, symbol: "magnifyingglass", color: teal)
renderPng(name: "ic_review", baseSize: 40, symbol: "bolt.shield.fill", color: green)
renderPng(name: "ic_dial", baseSize: 40, symbol: "dial.medium.fill", color: indigo)

print("Rendered Stream Deck icons to \(outDir.path)")
