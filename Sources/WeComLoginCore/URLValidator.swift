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

    private static let knownLoginRules: [(segments: [String], requiredParam: String, allowContextPrefix: Bool)] = [
        (["wwopen", "sso", "qrConnect"], "key", false),
        (["scanCallBack"], "key", true),
        (["login"], "token", true)
    ]

    public static func isValidExactHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty,
              !host.contains("*"),
              !host.hasPrefix("."),
              !host.hasSuffix("."),
              !host.contains(".."),
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              host.rangeOfCharacter(from: .controlCharacters) == nil,
              !host.contains("/"),
              !host.contains("\\"),
              !host.contains("@"),
              !host.contains(":"),
              !host.contains("?"),
              !host.contains("#") else {
            return false
        }
        return true
    }

    public static func hostMatches(_ host: String, allowedPatterns: Set<String>) -> Bool {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidExactHost(normalizedHost) else { return false }

        for rawPattern in allowedPatterns {
            let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pattern.isEmpty else { continue }
            if !pattern.contains("*"), pattern == normalizedHost {
                return true
            }
            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(2))
                guard isValidExactHost(suffix),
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

    static func pathSegments(from rawPath: String) -> [String]? {
        guard rawPath.hasPrefix("/") else { return nil }
        let rawParts = rawPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard !rawParts.isEmpty else { return nil }

        var segments: [String] = []
        for part in rawParts {
            guard !part.isEmpty,
                  let decoded = String(part).removingPercentEncoding,
                  !decoded.isEmpty,
                  decoded != ".",
                  decoded != "..",
                  !decoded.contains("/"),
                  !decoded.contains("\\"),
                  decoded.rangeOfCharacter(from: .controlCharacters) == nil,
                  decoded.trimmingCharacters(in: .whitespacesAndNewlines) == decoded else {
                return nil
            }
            segments.append(decoded)
        }
        return segments
    }

    private static func validatedParamLength(
        named paramName: String,
        in items: [URLQueryItem]
    ) -> (length: Int?, reason: String?) {
        let lower = paramName.lowercased()
        let matches = items.filter { $0.name.lowercased() == lower }
        guard matches.count == 1 else {
            return (nil, matches.isEmpty ? "缺少登录参数（\(paramName)）" : "登录参数重复（\(paramName)）")
        }
        let item = matches[0]
        guard item.name == paramName else {
            return (nil, "登录参数名不匹配（\(paramName)）")
        }
        guard let value = item.value,
              !value.isEmpty,
              value.trimmingCharacters(in: .whitespacesAndNewlines) == value,
              value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              value.rangeOfCharacter(from: .controlCharacters) == nil else {
            return (nil, "登录参数为空或包含非法字符（\(paramName)）")
        }
        return (value.count, nil)
    }

    private static func validateStructure(
        _ raw: String,
        requiredPathPrefix: String? = nil,
        requiredQueryParam: String? = nil
    ) -> AuthURLValidationResult {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let components = URLComponents(string: trimmed) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: nil, keyLength: 0, reason: "不是有效的网址格式")
        }

        if components.user != nil || components.password != nil {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "网址包含不安全的账号信息")
        }

        guard components.scheme?.lowercased() == "https" else {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "仅支持安全的 HTTPS 网址")
        }

        if let port = components.port, port != 443 {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "不支持非标准端口（\(port)）")
        }

        let host = components.host?.lowercased() ?? ""
        guard isValidExactHost(host) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: components.host, keyLength: 0, reason: "不是有效的域名")
        }

        guard let segments = pathSegments(from: components.percentEncodedPath) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: "不是有效的扫码登录链接")
        }

        if let reqPrefix = requiredPathPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reqPrefix.isEmpty,
           reqPrefix != "/" {
            guard let prefixSegments = pathSegments(from: reqPrefix),
                  segments.count >= prefixSegments.count,
                  Array(segments.prefix(prefixSegments.count)) == prefixSegments else {
                return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: "链接路径不符合校验规则")
            }
        }

        guard let rule = knownLoginRules.first(where: {
            $0.allowContextPrefix
                ? segments.suffix($0.segments.count).elementsEqual($0.segments)
                : segments == $0.segments
        }) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: "链接路径不是已知的扫码登录入口")
        }

        let items = components.queryItems ?? []
        let ruleParam = validatedParamLength(named: rule.requiredParam, in: items)
        guard let ruleKeyLength = ruleParam.length else {
            return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: ruleParam.reason)
        }

        var keyLength = ruleKeyLength
        if let reqParam = requiredQueryParam?.trimmingCharacters(in: .whitespacesAndNewlines),
           !reqParam.isEmpty,
           reqParam != rule.requiredParam {
            let extraParam = validatedParamLength(named: reqParam, in: items)
            guard let extraLen = extraParam.length else {
                return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: extraParam.reason)
            }
            keyLength = extraLen
        }

        return AuthURLValidationResult(
            isValid: true,
            url: URL(string: trimmed) ?? components.url,
            host: host,
            keyLength: keyLength,
            reason: nil
        )
    }

    public static func candidateLoginHost(for raw: String) -> String? {
        let result = validateStructure(raw)
        return result.isValid ? result.host : nil
    }

    public static func validate(
        _ raw: String,
        allowedHosts: Set<String> = defaultAllowedHosts,
        requiredPathPrefix: String? = nil,
        requiredQueryParam: String? = nil
    ) -> AuthURLValidationResult {
        let structural = validateStructure(
            raw,
            requiredPathPrefix: requiredPathPrefix,
            requiredQueryParam: requiredQueryParam
        )
        guard structural.isValid, let host = structural.host else {
            return structural
        }

        let normalizedAllowed = Set(
            allowedHosts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !normalizedAllowed.isEmpty else {
            return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: "尚未配置允许的扫码域名")
        }

        guard hostMatches(host, allowedPatterns: normalizedAllowed) else {
            return AuthURLValidationResult(isValid: false, url: nil, host: host, keyLength: 0, reason: "域名 \(host) 不在白名单中")
        }

        return structural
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
