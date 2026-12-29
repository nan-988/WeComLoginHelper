import AppKit
import Foundation
import WeComLoginCore

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(current: String, latest: String)
        case available(ReleaseInfo)
        case downloading(ReleaseInfo, progress: Double, detail: String)
        case verifying(ReleaseInfo, detail: String)
        case installing(ReleaseInfo)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var availableRelease: ReleaseInfo?

    var onStateChanged: (() -> Void)?

    private let prefs = AppPreferences.shared
    private var windowController: UpdateWindowController?
    private var periodicTimer: Timer?
    private var activeTask: Task<Void, Never>?
    private var startedBackgroundChecks = false
    private let checkIntervalSeconds: TimeInterval = 24 * 60 * 60

    private init() {}

    var currentVersionString: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v
        }
        return "1.2.0"
    }

    var currentBuildString: String {
        if let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
           !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return b
        }
        return "13"
    }

    var currentBundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "com.local.WeComLoginHelper"
    }

    var canAutoReplaceCurrentApp: Bool {
        let url = Bundle.main.bundleURL
        let path = url.path
        guard url.pathExtension == "app" else { return false }
        if path.hasPrefix("/Volumes/") || path.contains("/.build/") {
            return false
        }
        let parentDir = url.deletingLastPathComponent().path
        return FileManager.default.isWritableFile(atPath: parentDir)
    }

    func startBackgroundChecks() {
        guard !startedBackgroundChecks else { return }
        startedBackgroundChecks = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.runScheduledCheckIfDue()
        }

        periodicTimer = Timer.scheduledTimer(withTimeInterval: 6 * 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.runScheduledCheckIfDue()
            }
        }
    }

    private func runScheduledCheckIfDue() {
        guard prefs.autoCheckUpdates else { return }
        let elapsed = Date().timeIntervalSince1970 - prefs.lastUpdateCheckTimestamp
        guard elapsed >= checkIntervalSeconds else { return }
        checkForUpdates(interactive: false)
    }

    func checkForUpdates(interactive: Bool) {
        if case .checking = state {
            if interactive { presentWindow() }
            return
        }
        if case .downloading = state {
            if interactive { presentWindow() }
            return
        }
        if case .verifying = state {
            if interactive { presentWindow() }
            return
        }
        if case .installing = state {
            if interactive { presentWindow() }
            return
        }

        setState(.checking)
        if interactive {
            presentWindow()
        }

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: UpdateChecker.defaultLatestReleaseURL, timeoutInterval: 15)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("WeComLoginHelper/\(self.currentVersionString)", forHTTPHeaderField: "User-Agent")

                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw UpdateCheckerError.invalidResponse
                }
                guard (200...299).contains(http.statusCode) else {
                    throw NSError(
                        domain: "UpdateManager",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "GitHub 返回 HTTP \(http.statusCode)"]
                    )
                }

                let release = try UpdateChecker.parseGitHubReleaseJSON(data)
                self.prefs.lastUpdateCheckTimestamp = Date().timeIntervalSince1970

                let decision = UpdateChecker.evaluate(
                    currentVersion: self.currentVersionString,
                    release: release,
                    skippedVersion: self.prefs.skippedUpdateVersion,
                    ignoreSkipped: interactive
                )

                switch decision {
                case .updateAvailable(let info):
                    self.availableRelease = info
                    self.setState(.available(info))
                    if interactive {
                        self.presentWindow()
                    } else {
                        self.presentWindow()
                        Notifier.shared.notify(
                            title: "发现新版本 \(info.version.displayString)",
                            body: info.title
                        )
                    }

                case .upToDate(let current, let latest):
                    self.availableRelease = nil
                    self.setState(.upToDate(current: current.displayString, latest: latest.displayString))

                case .skipped:
                    self.availableRelease = nil
                    self.setState(.idle)
                }
            } catch is CancellationError {
                self.setState(.idle)
            } catch {
                if interactive {
                    self.setState(.failed("检查更新失败：\(error.localizedDescription)"))
                } else {
                    self.setState(.idle)
                }
            }
        }
    }

    func skipRelease(_ release: ReleaseInfo) {
        prefs.skippedUpdateVersion = release.version.canonicalString
        availableRelease = nil
        setState(.idle)
        closeWindow()
    }

    func openReleasePage(_ release: ReleaseInfo) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    func dismissWindow() {
        closeWindow()
    }

    func downloadAndInstall(_ release: ReleaseInfo) {
        guard let zipAsset = release.zipAsset, let checksumAsset = release.checksumAsset else {
            openReleasePage(release)
            return
        }
        guard canAutoReplaceCurrentApp else {
            setState(.failed(UpdateCheckerError.installTargetNotWritable(Bundle.main.bundleURL.path).localizedDescription))
            return
        }

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            let fm = FileManager.default
            let workDir = fm.temporaryDirectory.appendingPathComponent("WeComLoginHelper-Update-\(UUID().uuidString)", isDirectory: true)
            var handedOffToScript = false
            defer {
                if !handedOffToScript {
                    try? fm.removeItem(at: workDir)
                }
            }

            do {
                try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

                // 1. Download SHA256SUMS.txt
                self.setState(.downloading(release, progress: 0.02, detail: "正在获取校验清单…"))
                let checksumData = try await Self.fetchTrustedData(from: checksumAsset.downloadURL, userAgent: "WeComLoginHelper/\(self.currentVersionString)")
                guard let checksumText = String(data: checksumData, encoding: .utf8),
                      let expectedHash = UpdateChecker.parseSHA256Sums(checksumText, matchingFileName: zipAsset.name) else {
                    throw UpdateCheckerError.missingChecksum
                }

                // 2. Download zip with live progress
                self.setState(.downloading(release, progress: 0.05, detail: "正在下载 \(zipAsset.name)…"))
                let zipURL = workDir.appendingPathComponent(zipAsset.name)
                try await Self.downloadTrustedFile(
                    from: zipAsset.downloadURL,
                    to: zipURL,
                    expectedTotalSize: zipAsset.size,
                    userAgent: "WeComLoginHelper/\(self.currentVersionString)"
                ) { [weak self] frac, received, total in
                    Task { @MainActor in
                        guard let self else { return }
                        let gotMB = String(format: "%.1f", Double(received) / 1_048_576.0)
                        let detail: String
                        if total > 0 {
                            let totMB = String(format: "%.1f", Double(total) / 1_048_576.0)
                            detail = "正在下载 \(gotMB) MB / \(totMB) MB"
                        } else {
                            detail = "正在下载 \(gotMB) MB…"
                        }
                        self.setState(.downloading(release, progress: max(0.05, min(0.99, frac)), detail: detail))
                    }
                }

                // 3-6. Verify SHA-256 (streaming), extract with ditto, validate Info.plist, and verify code signature off the main thread.
                let expectedBundleID = self.currentBundleIdentifier
                let expectedVersion = release.version
                let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
                let onStatus: @Sendable (String) -> Void = { [weak self] detail in
                    Task { @MainActor in
                        self?.setState(.verifying(release, detail: detail))
                    }
                }
                let extractedApp = try await Task.detached(priority: .userInitiated) { () -> URL in
                    let fm = FileManager.default

                    onStatus("正在校验 SHA-256 哈希…")
                    guard try UpdateChecker.verifySHA256(fileURL: zipURL, expectedHex: expectedHash) else {
                        throw UpdateCheckerError.checksumMismatch
                    }

                    onStatus("正在解压更新包…")
                    try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
                    try Self.runProcess(executable: "/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, extractDir.path])

                    guard let appURL = Self.findFirstAppBundle(in: extractDir) else {
                        throw UpdateCheckerError.invalidBundle("压缩包内未找到 .app 文件")
                    }

                    onStatus("正在校验版本与签名…")
                    let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
                    guard let plistData = try? Data(contentsOf: plistURL),
                          let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
                        throw UpdateCheckerError.invalidBundle("缺少或损坏的 Info.plist")
                    }

                    let newBundleID = plist["CFBundleIdentifier"] as? String ?? ""
                    guard newBundleID == expectedBundleID else {
                        throw UpdateCheckerError.invalidBundle("Bundle ID 不匹配（\(newBundleID)）")
                    }

                    let newVersionStr = plist["CFBundleShortVersionString"] as? String ?? ""
                    guard let newVersion = SemanticVersion(parsing: newVersionStr),
                          newVersion == expectedVersion else {
                        throw UpdateCheckerError.invalidBundle("版本号不匹配（\(newVersionStr) != \(expectedVersion.canonicalString)）")
                    }

                    do {
                        try Self.runProcess(executable: "/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", appURL.path])
                    } catch {
                        throw UpdateCheckerError.codeSignFailed(error.localizedDescription)
                    }

                    return appURL
                }.value

                // 7. Write & launch detached replacement script, then terminate self
                self.setState(.installing(release))
                let targetApp = Bundle.main.bundleURL
                let backupApp = workDir.appendingPathComponent("backup-\(targetApp.lastPathComponent)")
                let scriptURL = workDir.appendingPathComponent("apply-update.zsh")
                let script = UpdateChecker.buildRelaunchScript(
                    currentPID: ProcessInfo.processInfo.processIdentifier,
                    sourceAppPath: extractedApp.path,
                    targetAppPath: targetApp.path,
                    backupAppPath: backupApp.path,
                    cleanupDirPath: workDir.path
                )
                try script.write(to: scriptURL, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

                let launcher = Process()
                launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
                launcher.arguments = [scriptURL.path]
                launcher.standardInput = FileHandle.nullDevice
                launcher.standardOutput = FileHandle.nullDevice
                launcher.standardError = FileHandle.nullDevice
                try launcher.run()

                handedOffToScript = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NSApplication.shared.terminate(nil)
                }
            } catch is CancellationError {
                self.setState(.available(release))
            } catch {
                self.setState(.failed(error.localizedDescription))
            }
        }
    }

    private func setState(_ newState: State) {
        state = newState
        onStateChanged?()
    }

    private func presentWindow() {
        if windowController == nil {
            windowController = UpdateWindowController(manager: self)
        }
        windowController?.showAndFocus()
    }

    private func closeWindow() {
        windowController?.close()
    }

    // MARK: - Secure Networking & Subprocess Helpers

    private nonisolated static func fetchTrustedData(from url: URL, userAgent: String) async throws -> Data {
        guard UpdateChecker.isAllowedDownloadURL(url) else {
            throw UpdateCheckerError.untrustedDownloadURL(url.absoluteString)
        }
        let session = URLSession(configuration: .default, delegate: StrictRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateCheckerError.invalidResponse
        }
        return data
    }

    private nonisolated static func downloadTrustedFile(
        from url: URL,
        to destination: URL,
        expectedTotalSize: Int64,
        userAgent: String,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws {
        guard UpdateChecker.isAllowedDownloadURL(url) else {
            throw UpdateCheckerError.untrustedDownloadURL(url.absoluteString)
        }
        let downloader = ProgressFileDownloader(
            destination: destination,
            expectedTotalSize: expectedTotalSize,
            onProgress: onProgress
        )
        try await downloader.download(url: url, userAgent: userAgent)
    }

    private nonisolated static func findFirstAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return nil
        }
        for case let itemURL as URL in enumerator {
            if itemURL.pathExtension == "app" {
                return itemURL
            }
        }
        return nil
    }

    private nonisolated static func runProcess(executable: String, arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        proc.standardOutput = FileHandle.nullDevice

        final class StderrBox: @unchecked Sendable { var data = Data() }
        let errHandle = errPipe.fileHandleForReading
        let stderrBox = StderrBox()
        let group = DispatchGroup()

        try proc.run()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBox.data = errHandle.readDataToEndOfFile()
            group.leave()
        }
        proc.waitUntilExit()
        group.wait()

        if proc.terminationStatus != 0 {
            let errText = String(data: stderrBox.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw NSError(
                domain: "UpdateManager",
                code: Int(proc.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: errText.isEmpty ? "exit \(proc.terminationStatus)" : errText]
            )
        }
    }
}

private final class StrictRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, UpdateChecker.isAllowedDownloadURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

private final class ProgressFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let expectedTotalSize: Int64
    private let onProgress: @Sendable (Double, Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false
    private let lock = NSLock()
    private var session: URLSession?

    init(
        destination: URL,
        expectedTotalSize: Int64,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) {
        self.destination = destination
        self.expectedTotalSize = expectedTotalSize
        self.onProgress = onProgress
    }

    func download(url: URL, userAgent: String) async throws {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        self.session = session

        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            self.continuation = cont
            lock.unlock()
            session.downloadTask(with: req).resume()
        }
        session.finishTasksAndInvalidate()
    }

    private func complete(_ result: Result<Void, Error>) {
        lock.lock()
        guard !finished, let cont = continuation else {
            lock.unlock()
            return
        }
        finished = true
        continuation = nil
        lock.unlock()
        cont.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        if let url = request.url, UpdateChecker.isAllowedDownloadURL(url) {
            completionHandler(request)
        } else {
            completionHandler(nil)
            complete(.failure(UpdateCheckerError.untrustedDownloadURL(request.url?.absoluteString ?? "")))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let total = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotalSize
        let progress = total > 0 ? Double(totalBytesWritten) / Double(total) : 0.0
        onProgress(progress, totalBytesWritten, total)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            complete(.failure(NSError(
                domain: "UpdateManager",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "下载失败（HTTP \(http.statusCode)）"]
            )))
            return
        }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            complete(.success(()))
        } catch {
            complete(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            complete(.failure(error))
        }
    }
}
