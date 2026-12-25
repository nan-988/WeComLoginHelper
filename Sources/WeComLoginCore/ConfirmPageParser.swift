import Foundation

public struct ConfirmPageSnapshot: Equatable {
    public let url: String
    public let webAreaDescription: String
    public let isLoaded: Bool
    public let staticTexts: [String]
    public let buttonTitles: [String]

    public init(
        url: String,
        webAreaDescription: String,
        isLoaded: Bool,
        staticTexts: [String],
        buttonTitles: [String]
    ) {
        self.url = url
        self.webAreaDescription = webAreaDescription
        self.isLoaded = isLoaded
        self.staticTexts = staticTexts
        self.buttonTitles = buttonTitles
    }
}

public enum ConfirmPageVerdict: Equatable {
    case loading
    case valid(systemPrompt: String)
    case errorPage(message: String)
    case ambiguous(reason: String)
    case unrecognized(reason: String)
}

public struct ConfirmPagePolicy: Equatable {
    public var trustedHosts: Set<String>
    public var expectedPathKeywords: [String]

    public init(
        trustedHosts: Set<String> = ConfirmPageParser.defaultTrustedHosts,
        expectedPathKeywords: [String] = []
    ) {
        self.trustedHosts = trustedHosts
        self.expectedPathKeywords = expectedPathKeywords
    }
}

public enum ConfirmPageParser {
    public static let defaultTrustedHosts: Set<String> = ["open.work.weixin.qq.com"]
    public static let untrustedHostReasonPrefix = "Untrusted host: "
    public static let confirmButtonTitles: Set<String> = ["登录", "确认", "确认登录", "允许登录", "确认授权", "同意", "允许"]
    public static let errorKeywords = ["参数错误", "已过期", "已失效", "无效", "失败", "错误"]

    private static let exactConfirmPaths: [[String]] = [
        ["wwopen", "sso", "confirm"],
        ["scanQRCodeAuthorize"]
    ]
    private static let exactTransitionPaths: [[String]] = [
        ["wwopen", "sso", "qrConnect"],
        ["wwopen", "sso", "3rd_qrConnect"],
        ["connect", "oauth2", "authorize"]
    ]
    private static let suffixTransitionPaths: [[String]] = [
        ["scanCallBack"],
        ["auth", "callback"]
    ]
    private static let explicitLoginPromptKeywords = [
        "登录确认", "确认登录", "授权确认", "确认授权", "允许登录", "授权登录", "登录授权"
    ]
    private static let negativeWarningPhrases = ["请勿确认", "请勿登录", "不要确认", "不要登录"]
    private static let ignoredPromptTexts: Set<String> = ["取消", "取消登录", "扫码认证"]
    private static let conflictKeywords = ["保存设置", "是否保存"]
    private static let conflictButtonTitles: Set<String> = ["保存"]

    public static func isTrustedAuthHost(
        _ host: String,
        trustedHosts: Set<String> = defaultTrustedHosts
    ) -> Bool {
        URLValidator.hostMatches(host, allowedPatterns: trustedHosts)
    }

    public static func isWeComOAuthHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower == "open.weixin.qq.com"
            || lower == "open.work.weixin.qq.com"
            || lower.hasSuffix(".weixin.qq.com")
    }

    public static func extractUntrustedHost(from reason: String) -> String? {
        guard reason.hasPrefix(untrustedHostReasonPrefix) else { return nil }
        let host = String(reason.dropFirst(untrustedHostReasonPrefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard URLValidator.isValidExactHost(host) else { return nil }
        return host
    }

    public static func mergingTrustedHost(
        _ host: String,
        into existingHosts: Set<String>
    ) -> Set<String>? {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard URLValidator.isValidExactHost(normalized) else { return nil }

        var updated = existingHosts.isEmpty ? defaultTrustedHosts : existingHosts
        guard !URLValidator.hostMatches(normalized, allowedPatterns: updated) else {
            return nil
        }
        updated.insert(normalized)
        return updated
    }

    public static func evaluate(
        _ snapshot: ConfirmPageSnapshot,
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) -> ConfirmPageVerdict {
        let url = snapshot.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty || url == "about:blank" {
            return .loading
        }

        guard let components = URLComponents(string: url),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" else {
            return .unrecognized(reason: "Non-HTTPS URL")
        }

        if components.user != nil || components.password != nil {
            return .unrecognized(reason: "URL contains userinfo")
        }

        if let port = components.port, port != 443 {
            return .unrecognized(reason: "Unexpected port")
        }

        let host = components.host?.lowercased() ?? ""
        guard URLValidator.isValidExactHost(host) else {
            return .unrecognized(reason: "Invalid host")
        }

        let isTrusted = isTrustedAuthHost(host, trustedHosts: policy.trustedHosts)
        let isOAuth = isWeComOAuthHost(host)
        if !isTrusted && !isOAuth {
            return .unrecognized(reason: "\(untrustedHostReasonPrefix)\(host)")
        }

        for text in snapshot.staticTexts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if errorKeywords.contains(where: { trimmed.contains($0) }) {
                return .errorPage(message: trimmed)
            }
        }

        if !isTrusted {
            return .loading
        }

        guard snapshot.isLoaded else {
            return .loading
        }

        guard let segments = URLValidator.pathSegments(from: components.percentEncodedPath) else {
            return .unrecognized(reason: "Invalid confirmation path")
        }

        let trimmedTexts = snapshot.staticTexts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedButtons = snapshot.buttonTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let matchingButtons = trimmedButtons.filter { confirmButtonTitles.contains($0) }

        guard exactConfirmPaths.contains(segments) else {
            let isTransitionPath = exactTransitionPaths.contains(segments)
                || suffixTransitionPaths.contains(where: {
                    segments.count >= $0.count && Array(segments.suffix($0.count)) == $0
                })
            if isTransitionPath && matchingButtons.isEmpty {
                return .loading
            }
            return .unrecognized(reason: "Unexpected confirmation path")
        }

        let policyPathRules = policy.expectedPathKeywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.hasPrefix("/") }
        if !policyPathRules.isEmpty {
            let matchesPolicy = policyPathRules.contains { kw in
                guard let kwSegments = URLValidator.pathSegments(from: kw) else { return false }
                return segments == kwSegments
            }
            if !matchesPolicy {
                return .unrecognized(reason: "Confirmation path does not match policy")
            }
        }

        if trimmedTexts.contains(where: { text in conflictKeywords.contains(where: { text.contains($0) }) })
            || trimmedButtons.contains(where: { conflictButtonTitles.contains($0) }) {
            return .unrecognized(reason: "Conflicting non-login confirmation content")
        }

        if trimmedTexts.contains(where: { text in negativeWarningPhrases.contains(where: { text.contains($0) }) }) {
            return .unrecognized(reason: "Conflicting negative login warning")
        }

        if matchingButtons.isEmpty {
            return .loading
        }
        if matchingButtons.count > 1 {
            return .ambiguous(reason: "Multiple candidate confirm buttons")
        }

        let displayCandidates = trimmedTexts.filter { text in
            !confirmButtonTitles.contains(text) && !ignoredPromptTexts.contains(text)
        }
        let preferredPrompt = displayCandidates.first { text in
            explicitLoginPromptKeywords.contains(where: { text.contains($0) })
        }
        let trimmedDesc = snapshot.webAreaDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let systemPrompt = preferredPrompt
            ?? displayCandidates.first
            ?? (!trimmedDesc.isEmpty ? trimmedDesc : "扫码认证")

        return .valid(systemPrompt: systemPrompt)
    }
}
