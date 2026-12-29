import Foundation

public struct LoginOptions {
    public var targetChat: String
    public var dryRun: Bool
    public var autoConfirm: Bool
    public var closeConfirmWindow: Bool
    public var restoreChat: Bool
    public var stealthHideWeCom: Bool
    public var keepWeComHiddenAfter: Bool
    public var allowedQRHosts: Set<String>
    public var trustedConfirmHosts: Set<String>

    public var confirmPagePolicy: ConfirmPagePolicy {
        ConfirmPagePolicy(trustedHosts: trustedConfirmHosts)
    }

    public init(
        targetChat: String = "文件传输助手",
        dryRun: Bool = false,
        autoConfirm: Bool = true,
        closeConfirmWindow: Bool = true,
        restoreChat: Bool = true,
        stealthHideWeCom: Bool = true,
        keepWeComHiddenAfter: Bool = false,
        allowedQRHosts: Set<String> = URLValidator.defaultAllowedHosts,
        trustedConfirmHosts: Set<String> = ConfirmPageParser.defaultTrustedHosts
    ) {
        self.targetChat = targetChat
        self.dryRun = dryRun
        self.autoConfirm = autoConfirm
        self.closeConfirmWindow = closeConfirmWindow
        self.restoreChat = restoreChat
        self.stealthHideWeCom = stealthHideWeCom
        self.keepWeComHiddenAfter = keepWeComHiddenAfter
        self.allowedQRHosts = allowedQRHosts
        self.trustedConfirmHosts = trustedConfirmHosts
    }
}

public enum LoginConfirmationOutcome: String, Equatable {
    case dryRunPassed = "dry_run_passed"
    case submittedConfirmed = "submitted_confirmed"
    case openedForManualConfirm = "opened_for_manual_confirm"
}

public enum UserTakeoverReason: String, Equatable, Sendable {
    case chatSwitched = "目标会话已变化"
    case windowSwitched = "您已切换企业微信窗口"
    case appActivated = "您已切换到企业微信"
    case appUnhidden = "您已显示企业微信窗口"
    case userInteracted = "检测到您在企业微信中的操作"
    case composeChanged = "输入框内容已变化"

    // Older backends may still report window activity. Only the actual send target matters.
    var invalidatesTarget: Bool { self == .chatSwitched || self == .composeChanged }
}

public struct LoginRunReport {
    public let targetChatUsed: String
    public let systemPrompt: String
    public let outcome: LoginConfirmationOutcome
    public let confirmed: Bool
    public let closedWindow: Bool
    public let restoredChat: Bool
    public let confirmElapsedMs: Int
    public let elapsedMs: Int
    public let focusDiff: FocusGuardDiff
    public let stealthReport: StealthReport?
    public let takeoverDetected: Bool
    public let takeoverNotice: String?

    public init(
        targetChatUsed: String,
        systemPrompt: String,
        outcome: LoginConfirmationOutcome,
        confirmed: Bool,
        closedWindow: Bool,
        restoredChat: Bool,
        confirmElapsedMs: Int,
        elapsedMs: Int,
        focusDiff: FocusGuardDiff,
        stealthReport: StealthReport?,
        takeoverDetected: Bool = false,
        takeoverNotice: String? = nil
    ) {
        self.targetChatUsed = targetChatUsed
        self.systemPrompt = systemPrompt
        self.outcome = outcome
        self.confirmed = confirmed
        self.closedWindow = closedWindow
        self.restoredChat = restoredChat
        self.confirmElapsedMs = confirmElapsedMs
        self.elapsedMs = elapsedMs
        self.focusDiff = focusDiff
        self.stealthReport = stealthReport
        self.takeoverDetected = takeoverDetected
        self.takeoverNotice = takeoverNotice
    }
}

public enum WeComDriverError: Error, LocalizedError, Equatable {
    case invalidURL(String)
    case weComNotRunning
    case mainWindowNotFound
    case backgroundWindowUnavailable
    case windowVisibilityUnconfirmed
    case inputFocusUnavailable
    case windowFocusUnavailable
    case conversationNotFound(String)
    case ambiguousConversation(String, Int)
    case chatSwitchFailed(String)
    case inputBoxNotFound(String)
    case composeBoxNotEmpty
    case composeWriteFailed(String)
    case messageNotDetected
    case confirmWindowTimeout(String)
    case ambiguousConfirmWindow(Int)
    case confirmPageRejected(String)
    case confirmSubmitFailed(String)
    case confirmResultUnknown
    case userTakeover(stage: String, reason: String, wroteLink: Bool, sent: Bool, confirmAttempted: Bool, confirmed: Bool)
    case axActionFailed(String)

    public var untrustedConfirmHost: String? {
        guard case .confirmPageRejected(let reason) = self else { return nil }
        return ConfirmPageParser.extractUntrustedHost(from: reason)
    }

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let reason):
            return "认证链接校验失败（\(reason)）"
        case .weComNotRunning:
            return "企业微信未运行，请先启动并登录企业微信。"
        case .mainWindowNotFound:
            return "未找到可用的企业微信主窗口。"
        case .windowVisibilityUnconfirmed:
            return "未能确认企微窗口已隐藏，未写入链接。请在企微按 ⌘H 隐藏后再扫码。"
        case .backgroundWindowUnavailable:
            return "无法在后台恢复企微窗口，已停止。请打开企微主窗口，按 ⌘H 隐藏后再扫码。"
        case .inputFocusUnavailable:
            return "企微输入框未获得键盘焦点，未投递回车。请检查目标会话是否留有草稿。"
        case .windowFocusUnavailable:
            return "企微主窗口未获得键盘焦点（系统可能忽略了焦点请求），未写入链接。请重试一次；仍失败请打开企微主窗口按 ⌘H 隐藏后再扫码。"
        case .conversationNotFound(let name):
            return "未找到目标会话「\(name)」，已停止发送。"
        case .ambiguousConversation(let name, let count):
            return "会话列表存在 \(count) 个「\(name)」，无法唯一确定目标，已停止发送。"
        case .chatSwitchFailed(let name):
            return "未能确认切换到目标会话「\(name)」，已停止发送。"
        case .inputBoxNotFound(let detail):
            return "未定位到可编辑输入框（\(detail)）"
        case .composeBoxNotEmpty:
            return "目标会话输入框已有草稿或附件，已中止发送以免覆盖您的内容。"
        case .composeWriteFailed(let detail):
            return "输入框写入校验失败（\(detail)），已停止发送。"
        case .messageNotDetected:
            return "已投递一次回车，未检测到新链接，未自动重发。请检查目标会话是否留有草稿。"
        case .confirmWindowTimeout(let detail):
            return detail.isEmpty
                ? "等待企业微信确认页超时。"
                : "等待企业微信确认页超时（\(detail)）。"
        case .ambiguousConfirmWindow(let count):
            return "检测到 \(count) 个候选内置浏览器窗口，无法确认请求归属，已停止操作。"
        case .confirmPageRejected(let reason):
            return "确认页未通过安全校验（\(reason)），已中止登录。"
        case .confirmSubmitFailed(let reason):
            return "登录确认提交失败（\(reason)）。"
        case .confirmResultUnknown:
            return "已点击确认但未收到完成回执，请检查企业微信确认窗口或原浏览器。"
        case .userTakeover(let stage, let reason, let wroteLink, let sent, let confirmAttempted, let confirmed):
            if confirmed {
                return "已提交登录确认。\(stage)时\(reason)，已停止自动关窗、恢复会话和隐藏窗口，请自行查看结果。"
            }
            if confirmAttempted {
                return "\(stage)时\(reason)，已停止后续操作。此前已点击确认，请检查确认窗口或原浏览器。"
            }
            if sent {
                return "\(stage)时\(reason)，链接已发送，不会重发。请查看已发送链接或确认窗口。"
            }
            if wroteLink {
                return "\(stage)时\(reason)，未投递回车。输入框可能留有已写入的链接。"
            }
            return "\(stage)时\(reason)，已立即停止且未写入或发送链接。"
        case .axActionFailed(let detail):
            return "辅助功能操作失败（\(detail)）"
        }
    }
}

public struct ConfirmWindowCandidate: Equatable {
    public let id: String
    public let verdict: ConfirmPageVerdict
    public let hasLoginButton: Bool

    public init(id: String, verdict: ConfirmPageVerdict, hasLoginButton: Bool) {
        self.id = id
        self.verdict = verdict
        self.hasLoginButton = hasLoginButton
    }
}

public enum ConfirmCompletionResult: Equatable {
    case completed
    case failed(String)
    case timedOut
}

public protocol WeComFlowBackend: AnyObject {
    func prepareMainWindow(onProgress: ((String) -> Void)?) throws
    func locateChat(named: String) -> (matchCount: Int, currentHeaderMatches: Bool)
    func selectChatAndVerifyHeader(named: String) -> Bool
    func isChatHeaderMatching(_ name: String) -> Bool
    func restorePreviousChatIfStillOn(expectedChat: String) -> Bool
    func inspectComposeBoxIfVisible() -> (text: String, hasAttachments: Bool)?
    func ensureComposeInputReady() throws -> (text: String, hasAttachments: Bool)
    func writeComposeTextAndVerify(_ text: String, expectedChat: String) throws
    func countMatchingMessageLinks(url: String) -> Int?
    func postReturnOnce() -> Bool
    func hasNewMatchingMessageLink(url: String, previousCount: Int) -> Bool
    func logMessageNotDetectedDiagnostics(expectedURL: String, preSendCount: Int)
    func pressNewMessageLink(url: String, previousCount: Int) throws
    func pollNewConfirmWindows() -> [ConfirmWindowCandidate]
    var confirmWaitDetail: String? { get }
    var confirmTimingSummary: String? { get }
    func pressConfirmButton(windowID: String) -> Bool
    func waitForConfirmCompletion(windowID: String) -> ConfirmCompletionResult
    func closeConfirmWindow(windowID: String) -> Bool
    func revealForManualConfirm()
    func takeoverReason() -> UserTakeoverReason?
    func markUserTakeover(_ reason: UserTakeoverReason)
    func stopStealth() -> StealthReport?
    func sleepInterval(_ seconds: TimeInterval)
}

public extension WeComFlowBackend {
    var confirmWaitDetail: String? { nil }
    var confirmTimingSummary: String? { nil }
    func logMessageNotDetectedDiagnostics(expectedURL: String, preSendCount: Int) {}
    func takeoverReason() -> UserTakeoverReason? { nil }
    func markUserTakeover(_ reason: UserTakeoverReason) {}
}

public enum WeComFlowEngine {
    public static func execute(
        url: String,
        options: LoginOptions,
        backend: WeComFlowBackend,
        confirmPollTimeout: TimeInterval = 8.0,
        messageWaitTimeout: TimeInterval = 3.5,
        unrecognizedGracePeriod: TimeInterval = 1.5,
        onTiming: ((String) -> Void)? = nil,
        onProgress: ((String) -> Void)? = nil,
        spaceNotificationCenter: NotificationCenter? = nil
    ) throws -> LoginRunReport {
        let validation = URLValidator.validate(url, allowedHosts: options.allowedQRHosts)
        guard validation.isValid else {
            throw WeComDriverError.invalidURL(validation.reason ?? "unknown")
        }

        let start = Date()
        let started = DispatchTime.now().uptimeNanoseconds
        var stageStart = started
        var stage: StaticString = "prepare"
        var timings: [String] = []
        func advance(to next: StaticString) {
            let now = DispatchTime.now().uptimeNanoseconds
            timings.append("\(stage)=\((now - stageStart) / 1_000_000)")
            stageStart = now
            stage = next
        }
        let spaceObserver: SpaceChangeObserver? = options.dryRun
            ? nil
            : (spaceNotificationCenter.map { SpaceChangeObserver(notificationCenter: $0) } ?? SpaceChangeObserver())
        defer {
            advance(to: "total")
            timings.append("total=\((stageStart - started) / 1_000_000)")
            let spaceText = spaceObserver.map { String($0.stop()) } ?? "unobserved"
            timings.append("spaceChanges=\(spaceText)")
            if let confirmSummary = backend.confirmTimingSummary, !confirmSummary.isEmpty {
                timings.append(confirmSummary)
            }
            onTiming?(timings.joined(separator: " "))
        }
        let before = FocusGuard.capture()

        var lastTakeoverReason: UserTakeoverReason?
        var hasEnteredTargetChat = false
        var wroteLink = false
        var sentLink = false
        var confirmAttempted = false
        var confirmCompleted = false
        var needsRestore = false
        var restoredChat = false
        var didStopStealth = false

        func detectTakeover(requireTargetChat: Bool? = nil) -> UserTakeoverReason? {
            if let reason = lastTakeoverReason {
                return reason
            }
            let reported = backend.takeoverReason()
            var reason = reported?.invalidatesTarget == true ? reported : nil
            if reason == nil && (requireTargetChat ?? hasEnteredTargetChat) && !backend.isChatHeaderMatching(options.targetChat) {
                reason = .chatSwitched
            }
            if let reason {
                lastTakeoverReason = reason
                backend.markUserTakeover(reason)
            }
            return reason
        }

        func ensureNoTakeover(stage: String, requireTargetChat: Bool? = nil) throws {
            if let reason = detectTakeover(requireTargetChat: requireTargetChat) {
                throw WeComDriverError.userTakeover(
                    stage: stage,
                    reason: reason.rawValue,
                    wroteLink: wroteLink,
                    sent: sentLink,
                    confirmAttempted: confirmAttempted,
                    confirmed: confirmCompleted
                )
            }
        }

        func restoreChatIfNeeded(assumeNoTakeover: Bool = false, advanceStage: Bool = true) {
            guard needsRestore, assumeNoTakeover || detectTakeover() == nil else {
                return
            }
            needsRestore = false
            if advanceStage {
                advance(to: "cleanup")
            }
            restoredChat = backend.restorePreviousChatIfStillOn(expectedChat: options.targetChat)
            if restoredChat {
                hasEnteredTargetChat = false
            }
        }

        func stopStealthOnce() -> StealthReport? {
            guard !didStopStealth else { return nil }
            didStopStealth = true
            return backend.stopStealth()
        }

        defer {
            if !didStopStealth {
                restoreChatIfNeeded()
                if !restoredChat { _ = detectTakeover() }
                _ = stopStealthOnce()
            }
        }

        do {
            try backend.prepareMainWindow(onProgress: onProgress)
        } catch {
            try ensureNoTakeover(stage: "准备窗口", requireTargetChat: false)
            throw error
        }
        try ensureNoTakeover(stage: "准备窗口", requireTargetChat: false)

        advance(to: "locate")
        let chatLookup = backend.locateChat(named: options.targetChat)
        try ensureNoTakeover(stage: "查找会话", requireTargetChat: false)
        if chatLookup.matchCount == 0 && !chatLookup.currentHeaderMatches {
            throw WeComDriverError.conversationNotFound(options.targetChat)
        }
        if chatLookup.matchCount > 1 {
            throw WeComDriverError.ambiguousConversation(options.targetChat, chatLookup.matchCount)
        }

        if options.dryRun {
            var notes = "会话「\(options.targetChat)」已唯一匹配"
            if chatLookup.currentHeaderMatches, let box = backend.inspectComposeBoxIfVisible() {
                if !box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || box.hasAttachments {
                    throw WeComDriverError.composeBoxNotEmpty
                }
                notes += "，输入框为空"
            }
            onProgress?("[预览] \(notes)，未发送任何消息。")
            let stealthReport = stopStealthOnce()
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let after = FocusGuard.capture()
            return LoginRunReport(
                targetChatUsed: options.targetChat,
                systemPrompt: "预览检查通过",
                outcome: .dryRunPassed,
                confirmed: false,
                closedWindow: false,
                restoredChat: false,
                confirmElapsedMs: elapsed,
                elapsedMs: elapsed,
                focusDiff: FocusGuard.compare(before: before, after: after),
                stealthReport: stealthReport
            )
        }

        needsRestore = options.restoreChat && !chatLookup.currentHeaderMatches

        advance(to: "switchChat")
        if chatLookup.currentHeaderMatches {
            hasEnteredTargetChat = true
            onProgress?("[1/6] 已在「\(options.targetChat)」会话，跳过切换")
        } else {
            try ensureNoTakeover(stage: "切换会话前", requireTargetChat: false)
            onProgress?("[1/6] 切换会话至「\(options.targetChat)」...")
            guard backend.selectChatAndVerifyHeader(named: options.targetChat) else {
                try ensureNoTakeover(stage: "切换会话", requireTargetChat: false)
                throw WeComDriverError.chatSwitchFailed(options.targetChat)
            }
            hasEnteredTargetChat = true
            onProgress?("[1/6] 会话切换完成")
        }

        onProgress?("[2/6] 检查输入框并发送认证链接...")
        advance(to: "compose")
        try ensureNoTakeover(stage: "检查输入框前")
        let composeState: (text: String, hasAttachments: Bool)
        do {
            composeState = try backend.ensureComposeInputReady()
        } catch {
            try ensureNoTakeover(stage: "检查输入框")
            throw error
        }
        if !composeState.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || composeState.hasAttachments {
            throw WeComDriverError.composeBoxNotEmpty
        }

        advance(to: "baseline")
        try ensureNoTakeover(stage: "读取消息基线前")
        guard let preSendCount = backend.countMatchingMessageLinks(url: url) else {
            try ensureNoTakeover(stage: "读取消息基线")
            throw WeComDriverError.axActionFailed("无法读取目标会话消息列表基线，已中止发送")
        }
        advance(to: "send")
        try ensureNoTakeover(stage: "写入链接前")
        do {
            try backend.writeComposeTextAndVerify(url, expectedChat: options.targetChat)
        } catch {
            // The driver may have written the draft before verification was interrupted.
            if case WeComDriverError.userTakeover(_, _, let written, _, _, _) = error {
                wroteLink = written
            }
            try ensureNoTakeover(stage: "写入链接")
            throw error
        }
        wroteLink = true

        try ensureNoTakeover(stage: "发送回车前")
        guard backend.postReturnOnce() else {
            try ensureNoTakeover(stage: "发送回车")
            throw WeComDriverError.axActionFailed("Failed to post Return key")
        }
        sentLink = true

        onProgress?("[3/6] 等待消息气泡并打开内置浏览器...")
        advance(to: "bubble")
        let messageDeadline = Date().addingTimeInterval(messageWaitTimeout)
        let bubbleStart = ProcessInfo.processInfo.systemUptime
        var bubblePoll = 0
        var foundMessage = false
        while true {
            try ensureNoTakeover(stage: "等待消息气泡")
            foundMessage = backend.hasNewMatchingMessageLink(url: url, previousCount: preSendCount)
            if foundMessage { break }
            let remaining = messageDeadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            let elapsed = ProcessInfo.processInfo.systemUptime - bubbleStart
            let interval: TimeInterval = bubblePoll < 2 ? 0.05 : (elapsed < 1.0 ? 0.08 : 0.12)
            bubblePoll += 1
            backend.sleepInterval(min(interval, remaining))
        }
        guard foundMessage else {
            try ensureNoTakeover(stage: "等待消息气泡")
            backend.logMessageNotDetectedDiagnostics(expectedURL: url, preSendCount: preSendCount)
            throw WeComDriverError.messageNotDetected
        }

        advance(to: "open")
        try ensureNoTakeover(stage: "打开链接前")
        do {
            try backend.pressNewMessageLink(url: url, previousCount: preSendCount)
        } catch {
            try ensureNoTakeover(stage: "打开链接")
            throw error
        }

        onProgress?("[4/6] 等待登录确认页加载...")
        advance(to: "page")
        let startedPolling = ProcessInfo.processInfo.systemUptime
        let confirmDeadline = startedPolling + confirmPollTimeout
        var readyCandidate: ConfirmWindowCandidate?
        var trackedID: String?
        var didCloseConfirmWindow = false
        var unrecognizedSince: TimeInterval?

        func closeTrackedConfirmWindowOnFailure() {
            guard options.closeConfirmWindow,
                  let id = trackedID,
                  !didCloseConfirmWindow,
                  detectTakeover() == nil else {
                return
            }
            didCloseConfirmWindow = backend.closeConfirmWindow(windowID: id)
        }

        // Read once more after the final sleep, without extending the wait budget.
        while true {
            try ensureNoTakeover(stage: "等待确认页")
            let candidates = backend.pollNewConfirmWindows()
            if candidates.count > 1 {
                try ensureNoTakeover(stage: "等待确认页")
                throw WeComDriverError.ambiguousConfirmWindow(candidates.count)
            }
            if let only = candidates.first {
                if let trackedID, trackedID != only.id {
                    try ensureNoTakeover(stage: "等待确认页")
                    throw WeComDriverError.ambiguousConfirmWindow(2)
                }
                trackedID = only.id
                switch only.verdict {
                case .valid:
                    readyCandidate = only
                case .errorPage:
                    try ensureNoTakeover(stage: "等待确认页")
                    closeTrackedConfirmWindowOnFailure()
                    throw WeComDriverError.confirmPageRejected("确认页显示错误提示")
                case .ambiguous(let reason):
                    try ensureNoTakeover(stage: "等待确认页")
                    closeTrackedConfirmWindowOnFailure()
                    throw WeComDriverError.confirmPageRejected(reason)
                case .loading:
                    unrecognizedSince = nil
                case .unrecognized(let reason):
                    let now = ProcessInfo.processInfo.systemUptime
                    if let first = unrecognizedSince {
                        if now - first >= unrecognizedGracePeriod {
                            try ensureNoTakeover(stage: "等待确认页")
                            closeTrackedConfirmWindowOnFailure()
                            throw WeComDriverError.confirmPageRejected(reason)
                        }
                    } else {
                        unrecognizedSince = now
                    }
                }
                if readyCandidate != nil { break }
            } else {
                unrecognizedSince = nil
            }
            let now = ProcessInfo.processInfo.systemUptime
            guard now < confirmDeadline else { break }
            let elapsed = now - startedPolling
            let interval: TimeInterval = elapsed < 1.0 ? 0.08 : (elapsed < 3.0 ? 0.12 : 0.20)
            backend.sleepInterval(min(interval, confirmDeadline - now))
        }

        guard let targetWindow = readyCandidate,
              case .valid(let systemPrompt) = targetWindow.verdict else {
            try ensureNoTakeover(stage: "等待确认页")
            closeTrackedConfirmWindowOnFailure()
            let detail = trackedID == nil ? "未发现新网页窗口" : "网页控件未就绪"
            throw WeComDriverError.confirmWindowTimeout(backend.confirmWaitDetail ?? detail)
        }

        if !options.autoConfirm {
            try ensureNoTakeover(stage: "展示确认页前")
            restoreChatIfNeeded(assumeNoTakeover: true)
            onProgress?("[5/6] 已打开确认页（\(systemPrompt)），等待您手动确认。")
            backend.revealForManualConfirm()
            let stealthReport = stopStealthOnce()
            let elapsed = Int(Date().timeIntervalSince(start) * 1000)
            let after = FocusGuard.capture()
            return LoginRunReport(
                targetChatUsed: options.targetChat,
                systemPrompt: systemPrompt,
                outcome: .openedForManualConfirm,
                confirmed: false,
                closedWindow: false,
                restoredChat: restoredChat,
                confirmElapsedMs: elapsed,
                elapsedMs: elapsed,
                focusDiff: FocusGuard.compare(before: before, after: after, spaceChangeCount: spaceObserver?.stop()),
                stealthReport: stealthReport
            )
        }

        onProgress?("[5/6] 校验通过（\(systemPrompt)），后台提交确认...")
        advance(to: "confirm")
        try ensureNoTakeover(stage: "提交确认前")
        guard targetWindow.hasLoginButton else {
            closeTrackedConfirmWindowOnFailure()
            throw WeComDriverError.axActionFailed("无法点击确认按钮")
        }
        guard backend.pressConfirmButton(windowID: targetWindow.id) else {
            try ensureNoTakeover(stage: "提交确认")
            closeTrackedConfirmWindowOnFailure()
            throw WeComDriverError.axActionFailed("无法点击确认按钮")
        }
        confirmAttempted = true

        let completion = backend.waitForConfirmCompletion(windowID: targetWindow.id)
        switch completion {
        case .completed:
            confirmCompleted = true
        case .failed(let msg):
            try ensureNoTakeover(stage: "确认提交后")
            closeTrackedConfirmWindowOnFailure()
            throw WeComDriverError.confirmSubmitFailed(msg)
        case .timedOut:
            try ensureNoTakeover(stage: "确认提交后")
            closeTrackedConfirmWindowOnFailure()
            throw WeComDriverError.confirmResultUnknown
        }

        let confirmElapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        advance(to: "cleanup")
        var closedWindow = false
        var takeoverNotice: String?
        if let reason = detectTakeover() {
            let notice = "已提交「\(systemPrompt)」确认。\(reason.rawValue)，已跳过自动关窗、恢复会话和隐藏窗口。"
            takeoverNotice = notice
            onProgress?("[6/6] \(notice)")
        } else {
            if options.closeConfirmWindow {
                closedWindow = backend.closeConfirmWindow(windowID: targetWindow.id)
            }

            onProgress?("[6/6] 恢复原会话并校验无感指标...")
            if options.closeConfirmWindow, let reason = detectTakeover() {
                let notice = "已提交「\(systemPrompt)」确认。\(reason.rawValue)，已跳过恢复会话和隐藏窗口。"
                takeoverNotice = notice
                onProgress?("[6/6] \(notice)")
            } else {
                restoreChatIfNeeded(assumeNoTakeover: true, advanceStage: false)
            }
        }

        let stealthReport = stopStealthOnce()
        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        let after = FocusGuard.capture()
        return LoginRunReport(
            targetChatUsed: options.targetChat,
            systemPrompt: systemPrompt,
            outcome: .submittedConfirmed,
            confirmed: true,
            closedWindow: closedWindow,
            restoredChat: restoredChat,
            confirmElapsedMs: confirmElapsedMs,
            elapsedMs: elapsedMs,
            focusDiff: FocusGuard.compare(before: before, after: after, spaceChangeCount: spaceObserver?.stop()),
            stealthReport: stealthReport,
            takeoverDetected: lastTakeoverReason != nil,
            takeoverNotice: takeoverNotice
        )
    }
}
