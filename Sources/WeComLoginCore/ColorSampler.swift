import CoreGraphics
import Foundation

public struct SampledRGBAColor: Equatable, Codable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8
    public let a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", Int(r), Int(g), Int(b))
    }

    public var rgbString: String {
        "rgb(\(r), \(g), \(b))"
    }

    public func formatted(asHex: Bool) -> String {
        asHex ? hexString : rgbString
    }
}

public enum ColorSampler {
    public static func samplePixel(
        in image: CGImage,
        atViewPoint point: CGPoint,
        viewSize: CGSize
    ) -> SampledRGBAColor? {
        guard viewSize.width > 0,
              viewSize.height > 0,
              image.width > 0,
              image.height > 0 else {
            return nil
        }

        let rawX = Int((point.x * CGFloat(image.width) / viewSize.width).rounded(.down))
        let rawY = Int(((viewSize.height - point.y) * CGFloat(image.height) / viewSize.height).rounded(.down))
        let px = min(max(rawX, 0), image.width - 1)
        let py = min(max(rawY, 0), image.height - 1)

        guard let crop = image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else {
            return nil
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue
            | CGImageAlphaInfo.premultipliedLast.rawValue
        var pixel = [UInt8](repeating: 0, count: 4)

        return pixel.withUnsafeMutableBytes { buffer -> SampledRGBAColor? in
            guard let base = buffer.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: 1,
                      height: 1,
                      bitsPerComponent: 8,
                      bytesPerRow: 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }
            context.interpolationQuality = .none
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))

            let bytes = buffer.bindMemory(to: UInt8.self)
            let pr = bytes[0]
            let pg = bytes[1]
            let pb = bytes[2]
            let pa = bytes[3]

            if pa == 0 {
                return SampledRGBAColor(r: 0, g: 0, b: 0, a: 0)
            }
            if pa < 255 {
                let alpha = Int(pa)
                let ur = UInt8(min(255, (Int(pr) * 255 + alpha / 2) / alpha))
                let ug = UInt8(min(255, (Int(pg) * 255 + alpha / 2) / alpha))
                let ub = UInt8(min(255, (Int(pb) * 255 + alpha / 2) / alpha))
                return SampledRGBAColor(r: ur, g: ug, b: ub, a: pa)
            }
            return SampledRGBAColor(r: pr, g: pg, b: pb, a: pa)
        }
    }

    public static func parseColorString(_ raw: String) -> SampledRGBAColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            let digits = Array(hex)
            guard digits.allSatisfy({ isHexDigit($0) }) else { return nil }

            func byte(_ high: Character, _ low: Character) -> UInt8? {
                UInt8(String([high, low]), radix: 16)
            }

            switch digits.count {
            case 3:
                guard let r = byte(digits[0], digits[0]),
                      let g = byte(digits[1], digits[1]),
                      let b = byte(digits[2], digits[2]) else { return nil }
                return SampledRGBAColor(r: r, g: g, b: b, a: 255)
            case 6:
                guard let r = byte(digits[0], digits[1]),
                      let g = byte(digits[2], digits[3]),
                      let b = byte(digits[4], digits[5]) else { return nil }
                return SampledRGBAColor(r: r, g: g, b: b, a: 255)
            case 8:
                guard let r = byte(digits[0], digits[1]),
                      let g = byte(digits[2], digits[3]),
                      let b = byte(digits[4], digits[5]),
                      let a = byte(digits[6], digits[7]) else { return nil }
                return SampledRGBAColor(r: r, g: g, b: b, a: a)
            default:
                return nil
            }
        }

        let lower = trimmed.lowercased()
        let isRGBA: Bool
        let prefixLength: Int
        if lower.hasPrefix("rgba(") {
            isRGBA = true
            prefixLength = 5
        } else if lower.hasPrefix("rgb(") {
            isRGBA = false
            prefixLength = 4
        } else {
            return nil
        }

        guard lower.hasSuffix(")") else { return nil }
        let inner = String(trimmed.dropFirst(prefixLength).dropLast())
        let parts = inner.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == (isRGBA ? 4 : 3) else { return nil }
        guard let r = parseByte(parts[0]),
              let g = parseByte(parts[1]),
              let b = parseByte(parts[2]) else {
            return nil
        }

        if isRGBA {
            guard let a = parseAlpha(parts[3]) else { return nil }
            return SampledRGBAColor(r: r, g: g, b: b, a: a)
        }
        return SampledRGBAColor(r: r, g: g, b: b, a: 255)
    }

    private static func isHexDigit(_ character: Character) -> Bool {
        switch character {
        case "0"..."9", "a"..."f", "A"..."F":
            return true
        default:
            return false
        }
    }

    private static func parseByte(_ text: String) -> UInt8? {
        guard !text.isEmpty,
              text.allSatisfy({ isASCIIDigit($0) }),
              let value = Int(text),
              value >= 0,
              value <= 255 else {
            return nil
        }
        return UInt8(value)
    }

    private static func parseAlpha(_ text: String) -> UInt8? {
        guard !text.isEmpty else { return nil }
        var dotCount = 0
        for character in text {
            if character == "." {
                dotCount += 1
                if dotCount > 1 { return nil }
            } else if !isASCIIDigit(character) {
                return nil
            }
        }
        guard let value = Double(text), value.isFinite, value >= 0, value <= 255 else {
            return nil
        }
        if value <= 1 {
            return UInt8((value * 255).rounded())
        }
        return UInt8(value.rounded())
    }

    private static func isASCIIDigit(_ character: Character) -> Bool {
        switch character {
        case "0"..."9":
            return true
        default:
            return false
        }
    }
}
