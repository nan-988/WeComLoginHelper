import CoreGraphics
import Foundation
import ImageIO
import Vision

public enum QRScannerError: Error, LocalizedError, Equatable {
    case captureCancelled
    case captureFailed(String)
    case imageLoadFailed
    case noQRCodeFound
    case multipleQRCodesFound(Int)

    public var errorDescription: String? {
        switch self {
        case .captureCancelled:
            return "Screen capture was cancelled."
        case .captureFailed(let message):
            return "Screen capture failed: \(message)"
        case .imageLoadFailed:
            return "Failed to load captured QR image."
        case .noQRCodeFound:
            return "No QR code detected in captured image."
        case .multipleQRCodesFound(let count):
            return "检测到 \(count) 个二维码，请只框选单个登录二维码。"
        }
    }
}

public enum QRScanner {
    public static func decodeQR(from cgImage: CGImage) throws -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let payloads = (request.results ?? [])
            .compactMap { $0.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return payloads
    }

    public static func decodeSingleQR(from cgImage: CGImage) throws -> String {
        let payloads = try decodeQR(from: cgImage)
        var unique: [String] = []
        for p in payloads where !unique.contains(p) {
            unique.append(p)
        }
        if unique.isEmpty {
            throw QRScannerError.noQRCodeFound
        }
        if unique.count > 1 {
            throw QRScannerError.multipleQRCodesFound(unique.count)
        }
        return unique[0]
    }

    public static func captureAndDecodeInteractive() throws -> String {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wecom-qr-\(UUID().uuidString).png")
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", tempURL.path]

        let errPipe = Pipe()
        process.standardError = errPipe

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw QRScannerError.captureFailed(error.localizedDescription)
        }

        guard process.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if process.terminationStatus == 1 && errMsg.isEmpty {
                throw QRScannerError.captureCancelled
            }
            throw QRScannerError.captureFailed(errMsg.isEmpty ? "exit \(process.terminationStatus)" : errMsg)
        }

        guard FileManager.default.fileExists(atPath: tempURL.path) else {
            throw QRScannerError.captureCancelled
        }

        guard let source = CGImageSourceCreateWithURL(tempURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw QRScannerError.imageLoadFailed
        }

        return try decodeSingleQR(from: cgImage)
    }
}
