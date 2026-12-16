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
    public static let confirmButtonTitles: Set<String> = ["登录", "确认", "确认登录", "允许登录", "确认授权", "同意", "允许"]
    public static let errorKeywords = ["参数错误", "已过期", "已失效", "无效", "失败", "错误"]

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

    public static func evaluate(
        _ snapshot: ConfirmPageSnapshot,
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) -> ConfirmPageVerdict {
        for text in snapshot.staticTexts {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if errorKeywords.contains(where: { trimmed.contains($0) }) {
                return .errorPage(message: trimmed)
            }
        }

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
        let isTrusted = isTrustedAuthHost(host, trustedHosts: policy.trustedHosts)
        if !isTrusted {
            if isWeComOAuthHost(host) {
                return .loading
            }
            return .unrecognized(reason: "Untrusted host: \(host)")
        }

        if !policy.expectedPathKeywords.isEmpty {
            let matchesKeyword = policy.expectedPathKeywords.contains { kw in
                let trimmedKw = kw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedKw.isEmpty else { return false }
                return url.contains(trimmedKw) || snapshot.webAreaDescription.contains(trimmedKw)
            }
            if !matchesKeyword {
                return .loading
            }
        }

        guard snapshot.isLoaded else {
            return .loading
        }

        let matchingButtons = snapshot.buttonTitles.filter { confirmButtonTitles.contains($0) }
        if matchingButtons.isEmpty {
            return .loading
        }
        if matchingButtons.count > 1 {
            return .ambiguous(reason: "Multiple candidate confirm buttons")
        }

        let trimmedTexts = snapshot.staticTexts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let systemPrompt = trimmedTexts.first(where: { $0.contains("登录确认") || $0.contains("授权") })
            ?? trimmedTexts.first(where: {
                !$0.isEmpty
                    && !$0.contains("取消登录")
                    && $0 != "取消"
                    && $0 != "扫码认证"
                    && !confirmButtonTitles.contains($0)
            })

        guard let prompt = systemPrompt, !prompt.isEmpty else {
            return .unrecognized(reason: "Missing system prompt on confirmation page")
        }

        return .valid(systemPrompt: prompt)
    }
}
