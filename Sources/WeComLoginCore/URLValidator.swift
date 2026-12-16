import Foundation

public struct AuthURLValidationResult: Equatable {
    public let isValid: Bool
    public let url: URL?
    public let host: String?
    public let keyLength: Int
    public let reason: String?

    public init(isValid: Bool, url: URL?, host: String?, keyLength: Int, reason: String?) {
        self.isValid = isValid
        self.url = url
        self.host = host
        self.keyLength = keyLength
        self.reason = reason
    }
}

public enum URLValidator {
    public static let defaultAllowedHosts: Set<String> = ["open.work.weixin.qq.com"]
    private static let knownTokenQueryKeys: Set<String> = ["key", "code", "token", "ticket", "state", "wwqrlogin"]

    public static func hostMatches(_ host: String, allowedPatterns: Set<String>) -> Bool {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedHost.isEmpty else { return false }

        for rawPattern in allowedPatterns {
            let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty else { continue }
            if pattern == normalizedHost {
                return true
            }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(2))
                guard !suffix.isEmpty,
                      !suffix.hasPrefix("."),
                      !suffix.hasSuffix("."),
                      !suffix.contains("*"),
                      suffix.split(separator: ".").count >= 2 else {
                    continue
                }
                if normalizedHost.hasSuffix("." + suffix),
                   normalizedHost.count > suffix.count + 1 {
                    return true
                }
            }
        }
        return false
    }

    public static func validate(
        _ raw: String,
        allowedHosts: Set<String> = defaultAllowedHosts,
        requiredPathPrefix: String? = nil,
        requiredQueryParam: String? = nil
    ) -> AuthURLValidationResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: nil, keyLength: 0, reason: "Invalid URL format")
        }

        if components.user != nil || components.password != nil {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "URL must not contain userinfo")
        }

        let scheme = components.scheme?.lowercased() ?? ""
        guard scheme == "https" else {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Scheme must be https")
        }

        if let port = components.port, port != 443 {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Unexpected port: \(port)")
        }

        let normalizedAllowed = Set(
            allowedHosts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !normalizedAllowed.isEmpty else {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "No allowed QR host configured")
        }

        let host = components.host?.lowercased() ?? ""
        guard hostMatches(host, allowedPatterns: normalizedAllowed) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Host not allowed: \(host)")
        }

        let path = components.path
        guard !path.isEmpty, path != "/" else {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Unexpected root path")
        }

        if let reqPrefix = requiredPathPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reqPrefix.isEmpty,
           !path.hasPrefix(reqPrefix) {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Unexpected path: \(path)")
        }

        let items = components.queryItems ?? []
        let keyLength: Int

        if let reqParam = requiredQueryParam?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reqParam.isEmpty {
            let matchingItems = items.filter { $0.name == reqParam }
            guard matchingItems.count == 1 else {
                let reason = matchingItems.isEmpty ? "Missing \(reqParam) parameter" : "Duplicate \(reqParam) parameter"
                return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: reason)
            }
            let val = matchingItems[0].value ?? ""
            guard !val.isEmpty, val.trimmingCharacters(in: .whitespacesAndNewlines) == val else {
                return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Empty or whitespace \(reqParam) parameter")
            }
            keyLength = val.count
        } else {
            let keyItems = items.filter { $0.name == "key" }
            if keyItems.count > 1 {
                return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Duplicate key parameter")
            }
            if let onlyKey = keyItems.first {
                let val = onlyKey.value ?? ""
                guard !val.isEmpty, val.trimmingCharacters(in: .whitespacesAndNewlines) == val else {
                    return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "Empty or whitespace key parameter")
                }
            }

            if let tokenItem = items.first(where: {
                knownTokenQueryKeys.contains($0.name.lowercased()) && !($0.value ?? "").isEmpty
            }) {
                keyLength = (tokenItem.value ?? "").count
            } else {
                keyLength = 0
            }
        }

        return AuthURLValidationResult(isValid: true, url: components.url, host: host, keyLength: keyLength, reason: nil)
    }

    public static func redactSensitive(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "(?i)((?:key|token|code|ticket|state)=)([^&\\s\"']+)",
            options: []
        ) else {
            return text
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return text }

        let result = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges >= 3 else { continue }
            let valueRange = match.range(at: 2)
            let len = valueRange.length
            result.replaceCharacters(in: valueRange, with: "<redacted:len\(len)>")
        }
        return result as String
    }
}
