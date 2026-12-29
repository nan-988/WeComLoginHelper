import CryptoKit
import Foundation

public struct SemanticVersion: Comparable, Equatable, Codable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let preRelease: String?

    public init(major: Int, minor: Int, patch: Int, preRelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.preRelease = preRelease
    }

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip build metadata (+...) if present.
        if let plusIdx = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIdx])
        }

        let mainAndPre = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numericParts = mainAndPre[0].split(separator: ".", omittingEmptySubsequences: false)
        guard numericParts.count == 2 || numericParts.count == 3 else { return nil }

        var parsed: [Int] = []
        for part in numericParts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part),
                  value >= 0 else {
                return nil
            }
            parsed.append(value)
        }

        var pre: String? = nil
        if mainAndPre.count == 2 {
            let candidate = String(mainAndPre[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { return nil }
            pre = candidate
        }

        self.major = parsed[0]
        self.minor = parsed[1]
        self.patch = parsed.count == 3 ? parsed[2] : 0
        self.preRelease = pre
    }

    public var canonicalString: String {
        let base = "\(major).\(minor).\(patch)"
        if let preRelease, !preRelease.isEmpty {
            return "\(base)-\(preRelease)"
        }
        return base
    }

    public var displayString: String {
        "v\(canonicalString)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.preRelease, rhs.preRelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return false // release > pre-release
        case (.some, nil):
            return true  // pre-release < release
        case (.some(let lPre), .some(let rPre)):
            let lParts = lPre.split(separator: ".", omittingEmptySubsequences: false)
            let rParts = rPre.split(separator: ".", omittingEmptySubsequences: false)
            let count = max(lParts.count, rParts.count)
            for i in 0..<count {
                if i >= lParts.count { return true }
                if i >= rParts.count { return false }
                let lp = lParts[i]
                let rp = rParts[i]
                if lp == rp { continue }
                let lNum = lp.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(lp) : nil
                let rNum = rp.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(rp) : nil
                switch (lNum, rNum) {
                case (.some(let ln), .some(let rn)):
                    return ln < rn
                case (.some, nil):
                    return true
                case (nil, .some):
                    return false
                case (nil, nil):
                    return lp < rp
                }
            }
            return false
        }
    }
}

public struct ReleaseAsset: Equatable, Codable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let size: Int64

    public init(name: String, downloadURL: URL, size: Int64) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
    }
}

public struct ReleaseInfo: Equatable, Codable, Sendable {
    public let tagName: String
    public let version: SemanticVersion
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: String?
    public let zipAsset: ReleaseAsset?
    public let dmgAsset: ReleaseAsset?
    public let checksumAsset: ReleaseAsset?

    public var supportsAutoInstall: Bool {
        zipAsset != nil && checksumAsset != nil
    }

    public init(
        tagName: String,
        version: SemanticVersion,
        title: String,
        notes: String,
        htmlURL: URL,
        publishedAt: String?,
        zipAsset: ReleaseAsset?,
        dmgAsset: ReleaseAsset?,
        checksumAsset: ReleaseAsset?
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.zipAsset = zipAsset
        self.dmgAsset = dmgAsset
        self.checksumAsset = checksumAsset
    }
}

public enum UpdateCheckDecision: Equatable, Sendable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case skipped(ReleaseInfo)
    case updateAvailable(ReleaseInfo)
}

public enum UpdateCheckerError: Error, LocalizedError, Equatable {
    case invalidResponse
    case draftOrInvalidRelease
    case untrustedDownloadURL(String)
    case missingChecksum
    case checksumMismatch
    case invalidBundle(String)
    case codeSignFailed(String)
    case installTargetNotWritable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "无法解析更新服务器返回的数据。"
        case .draftOrInvalidRelease:
            return "最新版本尚未正式发布或版本号无效。"
        case .untrustedDownloadURL(let url):
            return "已拒绝不受信任的下载地址：\(url)"
        case .missingChecksum:
            return "更新包缺少 SHA-256 校验文件，已取消自动安装。"
        case .checksumMismatch:
            return "更新包 SHA-256 校验不匹配，文件可能已损坏或被篡改。"
        case .invalidBundle(let detail):
            return "更新包校验失败：\(detail)"
        case .codeSignFailed(let detail):
            return "更新包签名校验未通过：\(detail)"
        case .installTargetNotWritable(let path):
            return "当前应用位置不可写入（\(path)），请先将应用移到「应用程序」文件夹。"
        }
    }
}

public enum UpdateChecker {
    public static let defaultRepoOwner = "nan-988"
    public static let defaultRepoName = "WeComLoginHelper"

    public static var defaultLatestReleaseURL: URL {
        URL(string: "https://api.github.com/repos/\(defaultRepoOwner)/\(defaultRepoName)/releases/latest")!
    }

    public static let defaultAllowedDownloadHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "github-releases.githubusercontent.com"
    ]

    public static func isAllowedDownloadURL(
        _ url: URL,
        allowedHosts: Set<String> = defaultAllowedDownloadHosts
    ) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" else {
            return false
        }
        guard url.user == nil && url.password == nil else {
            return false
        }
        if let port = url.port, port != 443 {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return allowedHosts.contains(host)
    }

    private struct GitHubReleaseDTO: Decodable {
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: String
        let published_at: String?
        let draft: Bool?
        let prerelease: Bool?
        let assets: [GitHubAssetDTO]?
    }

    private struct GitHubAssetDTO: Decodable {
        let name: String
        let browser_download_url: String
        let size: Int64?
    }

    public static func parseGitHubReleaseJSON(
        _ data: Data,
        allowedHosts: Set<String> = defaultAllowedDownloadHosts
    ) throws -> ReleaseInfo {
        let dto: GitHubReleaseDTO
        do {
            dto = try JSONDecoder().decode(GitHubReleaseDTO.self, from: data)
        } catch {
            throw UpdateCheckerError.invalidResponse
        }

        if dto.draft == true {
            throw UpdateCheckerError.draftOrInvalidRelease
        }
        guard let version = SemanticVersion(parsing: dto.tag_name) else {
            throw UpdateCheckerError.draftOrInvalidRelease
        }
        guard let htmlURL = URL(string: dto.html_url),
              isAllowedDownloadURL(htmlURL, allowedHosts: allowedHosts) else {
            throw UpdateCheckerError.untrustedDownloadURL(dto.html_url)
        }

        var zipCandidates: [ReleaseAsset] = []
        var dmgAsset: ReleaseAsset?
        var checksumAsset: ReleaseAsset?

        for assetDTO in dto.assets ?? [] {
            guard let url = URL(string: assetDTO.browser_download_url),
                  isAllowedDownloadURL(url, allowedHosts: allowedHosts) else {
                continue
            }
            let asset = ReleaseAsset(
                name: assetDTO.name,
                downloadURL: url,
                size: max(0, assetDTO.size ?? 0)
            )
            let lower = assetDTO.name.lowercased()
            if lower.hasSuffix(".zip") {
                zipCandidates.append(asset)
            } else if lower.hasSuffix(".dmg"), dmgAsset == nil {
                dmgAsset = asset
            } else if (lower == "sha256sums.txt" || lower.hasSuffix(".sha256") || lower.hasSuffix("sha256sums.txt")),
                      checksumAsset == nil {
                checksumAsset = asset
            }
        }

        let zipAsset = zipCandidates.first(where: {
            let l = $0.name.lowercased()
            return l.contains("universal") || l.contains("wecomloginhelper") || l.contains("企微登录助手")
        }) ?? zipCandidates.first

        let trimmedTitle = dto.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = trimmedTitle.isEmpty ? version.displayString : trimmedTitle
        let notes = (dto.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        return ReleaseInfo(
            tagName: dto.tag_name,
            version: version,
            title: title,
            notes: notes.isEmpty ? "此版本未附带详细更新说明。" : notes,
            htmlURL: htmlURL,
            publishedAt: dto.published_at,
            zipAsset: zipAsset,
            dmgAsset: dmgAsset,
            checksumAsset: checksumAsset
        )
    }

    public static func evaluate(
        currentVersion: String,
        release: ReleaseInfo,
        skippedVersion: String?,
        ignoreSkipped: Bool
    ) -> UpdateCheckDecision {
        let current = SemanticVersion(parsing: currentVersion) ?? SemanticVersion(major: 0, minor: 0, patch: 0)
        if release.version <= current {
            return .upToDate(current: current, latest: release.version)
        }
        if !ignoreSkipped,
           let skipped = skippedVersion,
           !skipped.isEmpty,
           (SemanticVersion(parsing: skipped)?.canonicalString ?? skipped) == release.version.canonicalString {
            return .skipped(release)
        }
        return .updateAvailable(release)
    }

    public static func parseSHA256Sums(_ text: String, matchingFileName fileName: String) -> String? {
        let targetBase = URL(fileURLWithPath: fileName).lastPathComponent
        guard !targetBase.isEmpty else { return nil }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }

            let hash = String(parts[0]).lowercased()
            guard hash.count == 64,
                  hash.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
                continue
            }

            var namePart = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if namePart.hasPrefix("*") {
                namePart.removeFirst()
            }
            if namePart.hasPrefix("./") {
                namePart = String(namePart.dropFirst(2))
            }
            let baseName = URL(fileURLWithPath: namePart).lastPathComponent
            if baseName == targetBase {
                return hash
            }
        }
        return nil
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(ofFileAt fileURL: URL, chunkSize: Int = 1024 * 1024) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        let effectiveChunk = max(4096, chunkSize)
        while true {
            let chunk = try autoreleasepool { () -> Data? in
                try handle.read(upToCount: effectiveChunk)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func verifySHA256(data: Data, expectedHex: String) -> Bool {
        let normalized = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count == 64,
              normalized.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            return false
        }
        return sha256Hex(of: data) == normalized
    }

    public static func verifySHA256(fileURL: URL, expectedHex: String, chunkSize: Int = 1024 * 1024) throws -> Bool {
        let normalized = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count == 64,
              normalized.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else {
            return false
        }
        return try sha256Hex(ofFileAt: fileURL, chunkSize: chunkSize) == normalized
    }

    public static func shellSingleQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Generates a safe detached `/bin/zsh` script that waits for the current app PID to exit,
    /// swaps in the verified replacement with rollback on failure, cleans temporary files, and relaunches.
    public static func buildRelaunchScript(
        currentPID: Int32,
        sourceAppPath: String,
        targetAppPath: String,
        backupAppPath: String,
        cleanupDirPath: String
    ) -> String {
        let qSource = shellSingleQuote(sourceAppPath)
        let qTarget = shellSingleQuote(targetAppPath)
        let qBackup = shellSingleQuote(backupAppPath)
        let qCleanup = shellSingleQuote(cleanupDirPath)

        return """
        #!/bin/zsh
        set -euo pipefail

        PID=\(currentPID)
        SOURCE_APP=\(qSource)
        TARGET_APP=\(qTarget)
        BACKUP_APP=\(qBackup)
        CLEANUP_DIR=\(qCleanup)

        cleanup() {
            /bin/rm -rf "$CLEANUP_DIR" >/dev/null 2>&1 || true
        }
        trap cleanup EXIT

        for _ in {1..100}; do
            if ! /bin/kill -0 "$PID" >/dev/null 2>&1; then
                break
            fi
            /bin/sleep 0.1
        done

        if [[ -e "$BACKUP_APP" ]]; then
            /bin/rm -rf "$BACKUP_APP"
        fi

        if [[ -e "$TARGET_APP" ]]; then
            /bin/mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if /usr/bin/ditto "$SOURCE_APP" "$TARGET_APP"; then
            /bin/rm -rf "$BACKUP_APP"
            /usr/bin/open "$TARGET_APP" >/dev/null 2>&1 || true
        else
            /bin/rm -rf "$TARGET_APP" >/dev/null 2>&1 || true
            if [[ -e "$BACKUP_APP" ]]; then
                /bin/mv "$BACKUP_APP" "$TARGET_APP" >/dev/null 2>&1 || true
            fi
            exit 1
        fi
        """
    }
}
