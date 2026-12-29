import Foundation

public enum LoginCapsuleLayout {
    public static func frame(in visibleFrame: CGRect, preferredWidth: CGFloat) -> CGRect {
        let width = min(visibleFrame.width, min(360, max(240, preferredWidth)))
        let height = min(54, visibleFrame.height)
        return CGRect(
            x: visibleFrame.midX - width / 2,
            y: max(visibleFrame.minY, visibleFrame.maxY - height - 14),
            width: width, height: height
        )
    }
}

public enum LoginFeedback: Equatable, Sendable {
    case loading
    case succeeded(systemPrompt: String)
    case failed(message: String)
    case manualConfirm(systemPrompt: String)
    case takeover(message: String, confirmed: Bool)

    public init(report: LoginRunReport) {
        if report.takeoverNotice != nil {
            self = .takeover(message: "您已接管", confirmed: report.confirmed)
        } else if report.confirmed {
            self = .succeeded(systemPrompt: report.systemPrompt)
        } else {
            self = .manualConfirm(systemPrompt: report.systemPrompt)
        }
    }

    public init(error: Error) {
        if case WeComDriverError.userTakeover(_, let reason, _, _, _, let confirmed) = error {
            self = .takeover(message: reason, confirmed: confirmed)
            return
        }
        let message = URLValidator.redactSensitive(error.localizedDescription)
        let summary = message.prefix { !"，。；（\n".contains($0) }
        self = .failed(message: String(summary.prefix(24)))
    }

    public var duration: TimeInterval? {
        switch self {
        case .loading: return nil
        case .succeeded: return 1.8
        case .failed: return 3
        case .manualConfirm, .takeover: return 2.5
        }
    }

    public var shouldNotify: Bool {
        switch self {
        case .loading, .succeeded: return false
        case .failed, .manualConfirm, .takeover: return true
        }
    }
}
