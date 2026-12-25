import AppKit
import CoreGraphics
import Foundation
import ImageIO
import WeComLoginCore

struct ClipboardPinItem {
    let image: CGImage
    let logicalSize: CGSize
    let sourceText: String?
}

enum ClipboardPinService {
    static func readCurrentPasteboard() -> ClipboardPinItem? {
        let pb = NSPasteboard.general

        // 1. Direct image data (PNG / TIFF / JPEG / PDF / NSImage)
        if let cgImage = readDirectImage(from: pb) {
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            let maxLogical: CGFloat = 900
            var w = CGFloat(cgImage.width) / scale
            var h = CGFloat(cgImage.height) / scale
            if w > maxLogical || h > maxLogical {
                let ratio = min(maxLogical / w, maxLogical / h)
                w *= ratio
                h *= ratio
            }
            return ClipboardPinItem(
                image: cgImage,
                logicalSize: CGSize(width: max(48, round(w)), height: max(48, round(h))),
                sourceText: nil
            )
        }

        // 2. File URLs / color string / plain text
        let fileURLs = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let string = pb.string(forType: .string)
        let payload = ClipboardPinParser.classify(fileURLs: fileURLs, string: string)

        switch payload {
        case .imageFileURL(let url):
            guard let cgImage = loadImage(from: url) else { return nil }
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            let maxLogical: CGFloat = 900
            var w = CGFloat(cgImage.width) / scale
            var h = CGFloat(cgImage.height) / scale
            if w > maxLogical || h > maxLogical {
                let ratio = min(maxLogical / w, maxLogical / h)
                w *= ratio
                h *= ratio
            }
            return ClipboardPinItem(
                image: cgImage,
                logicalSize: CGSize(width: max(48, round(w)), height: max(48, round(h))),
                sourceText: nil
            )

        case .color(let color, let originalText):
            guard let card = renderColorCard(color: color, label: originalText) else { return nil }
            return ClipboardPinItem(
                image: card,
                logicalSize: CGSize(width: 240, height: 120),
                sourceText: originalText
            )

        case .text(let text):
            guard let (card, logicalSize) = renderTextCard(text: text) else { return nil }
            return ClipboardPinItem(
                image: card,
                logicalSize: logicalSize,
                sourceText: text
            )

        case .empty:
            return nil
        }
    }

    private static func readDirectImage(from pb: NSPasteboard) -> CGImage? {
        let imageTypes: [NSPasteboard.PasteboardType] = [
            .png,
            .tiff,
            NSPasteboard.PasteboardType("public.jpeg"),
            .pdf
        ]
        for type in imageTypes {
            if let data = pb.data(forType: type), !data.isEmpty {
                if let img = decodeImageData(data) {
                    return img
                }
                if let nsImage = NSImage(data: data),
                   let cg = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    return cg
                }
            }
        }
        return nil
    }

    private static func loadImage(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func decodeImageData(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func renderColorCard(color: SampledRGBAColor, label: String) -> CGImage? {
        let scale: CGFloat = 2.0
        let logical = CGSize(width: 240, height: 120)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(logical.width * scale),
            pixelsHigh: Int(logical.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep, let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext
        ctx.scaleBy(x: scale, y: scale)

        // Swatch background
        let bg = NSColor(
            srgbRed: CGFloat(color.r) / 255.0,
            green: CGFloat(color.g) / 255.0,
            blue: CGFloat(color.b) / 255.0,
            alpha: CGFloat(color.a) / 255.0
        )
        NSColor(white: 0.92, alpha: 1.0).setFill()
        NSRect(origin: .zero, size: logical).fill()
        bg.setFill()
        NSRect(origin: .zero, size: logical).fill()

        // Bottom info strip
        let stripRect = NSRect(x: 0, y: 0, width: logical.width, height: 42)
        NSColor(white: 0.08, alpha: 0.78).setFill()
        stripRect.fill()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.75)
        ]

        let primary = label.count <= 24 ? label : color.hexString
        let secondary = primary.uppercased() == color.hexString ? color.rgbString : color.hexString
        (primary as NSString).draw(at: NSPoint(x: 12, y: 21), withAttributes: titleAttrs)
        (secondary as NSString).draw(at: NSPoint(x: 12, y: 6), withAttributes: subAttrs)

        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    private static func renderTextCard(text: String) -> (CGImage, CGSize)? {
        let displayText = text.count > 4000 ? String(text.prefix(4000)) + "\n…" : text
        let isCodeLike = displayText.contains("\n") && (displayText.contains("    ") || displayText.contains("\t") || displayText.contains("{") || displayText.contains(";"))
        let font = isCodeLike
            ? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            : NSFont.systemFont(ofSize: 14, weight: .regular)

        let padX: CGFloat = 18
        let padY: CGFloat = 16
        let maxTextWidth: CGFloat = 444
        let maxCardHeight: CGFloat = 560

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(white: 0.94, alpha: 1.0),
            .paragraphStyle: paragraph
        ]

        let attrStr = NSAttributedString(string: displayText, attributes: attrs)
        let bounding = attrStr.boundingRect(
            with: NSSize(width: maxTextWidth, height: maxCardHeight - padY * 2),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )

        let logical = CGSize(
            width: min(480, max(160, ceil(bounding.width) + padX * 2)),
            height: min(maxCardHeight, max(56, ceil(bounding.height) + padY * 2))
        )

        let scale: CGFloat = 2.0
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(logical.width * scale),
            pixelsHigh: Int(logical.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let ctx = nsCtx.cgContext
        ctx.scaleBy(x: scale, y: scale)

        let cardRect = NSRect(origin: .zero, size: logical)
        NSColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 0.96).setFill()
        NSBezierPath(rect: cardRect).fill()

        let textRect = NSRect(
            x: padX,
            y: padY,
            width: logical.width - padX * 2,
            height: logical.height - padY * 2
        )
        attrStr.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])

        NSGraphicsContext.restoreGraphicsState()
        guard let cg = rep.cgImage else { return nil }
        return (cg, logical)
    }
}
