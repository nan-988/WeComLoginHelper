import Foundation

public enum ClipboardPinPayload: Equatable {
    case imageFileURL(URL)
    case color(SampledRGBAColor, originalText: String)
    case text(String)
    case empty
}

public enum ClipboardPinParser {
    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tiff", "tif", "bmp"
    ]

    public static func classify(fileURLs: [URL], string: String?) -> ClipboardPinPayload {
        for url in fileURLs {
            guard url.isFileURL else { continue }
            let ext = url.pathExtension.lowercased()
            if supportedImageExtensions.contains(ext) {
                return .imageFileURL(url)
            }
        }

        guard let string = string else { return .empty }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        if let color = ColorSampler.parseColorString(trimmed) {
            return .color(color, originalText: trimmed)
        }
        return .text(string)
    }
}
