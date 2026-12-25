import CoreGraphics
import Foundation

public enum SelectionActionRoute: Equatable {
    case weComLogin(url: String, host: String)
    case unlistedQR(url: String, host: String, redactedURL: String)
    case multipleQRCodes(count: Int)
    case normalImage
}

public enum SelectionRouter {
    public static func classify(cgImage: CGImage, allowedHosts: Set<String>) -> SelectionActionRoute {
        let payloads = (try? QRScanner.decodeQR(from: cgImage)) ?? []
        var unique: [String] = []
        for p in payloads where !unique.contains(p) {
            unique.append(p)
        }

        if unique.isEmpty {
            return .normalImage
        }
        if unique.count > 1 {
            return .multipleQRCodes(count: unique.count)
        }

        let payload = unique[0]
        let validation = URLValidator.validate(payload, allowedHosts: allowedHosts)
        if validation.isValid {
            return .weComLogin(url: payload, host: validation.host ?? "")
        }

        if let candidateHost = URLValidator.candidateLoginHost(for: payload),
           !URLValidator.hostMatches(candidateHost, allowedPatterns: allowedHosts) {
            return .unlistedQR(
                url: payload,
                host: candidateHost,
                redactedURL: URLValidator.redactSensitive(payload)
            )
        }

        return .normalImage
    }

    public static func cropImage(_ image: CGImage, selectionInView: CGRect, viewSize: CGSize) -> CGImage? {
        guard viewSize.width > 0,
              viewSize.height > 0,
              selectionInView.width > 0,
              selectionInView.height > 0 else {
            return nil
        }

        let scaleX = CGFloat(image.width) / viewSize.width
        let scaleY = CGFloat(image.height) / viewSize.height

        let rawRect = CGRect(
            x: selectionInView.minX * scaleX,
            y: (viewSize.height - selectionInView.maxY) * scaleY,
            width: selectionInView.width * scaleX,
            height: selectionInView.height * scaleY
        )

        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let cropRect = rawRect.integral.intersection(bounds)
        guard !cropRect.isNull, !cropRect.isEmpty else {
            return nil
        }

        return image.cropping(to: cropRect)
    }

    public static func shouldAutoLoginOnQR(
        route: SelectionActionRoute,
        autoLoginEnabled: Bool,
        source: SelectionTriggerSource
    ) -> Bool {
        guard autoLoginEnabled else { return false }
        guard case .weComLogin = route else { return false }
        guard case .manualDrag(optionHeld: false) = source else { return false }
        return true
    }
}

public enum SelectionTriggerSource: Equatable, Sendable {
    case manualDrag(optionHeld: Bool)
    case smartSnapClick
    case editedSelection
    case historyReplay
}
