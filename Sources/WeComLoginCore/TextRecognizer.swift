import CoreGraphics
import Foundation
import Vision

public enum TextRecognizerError: Error, LocalizedError, Equatable {
    case noTextFound

    public var errorDescription: String? {
        switch self {
        case .noTextFound:
            return "未在选区中识别到文字。"
        }
    }
}

public enum TextRecognizer {
    public static func recognizeText(from cgImage: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let lines = (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw TextRecognizerError.noTextFound
        }
        return joined
    }
}
