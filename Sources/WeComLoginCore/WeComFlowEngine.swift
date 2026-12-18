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
}

public enum WeComDriverError: Error, LocalizedError, Equatable {
    case invalidURL(String)
    case weComNotRunning
    case mainWindowNotFound
    case backgroundWindowUnavailable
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
    case axActionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let reason):
            return "认证链接校验失败（\(reason)）"
        case .weComNotRunning:
            return "企业微信未运行，请先启动并登录企业微信。"
        case .mainWindowNotFound:
            return "未找到可用的企业微信主窗口。"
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
            return "确认页未通过安全校验（\(reason)），请手动检查。"
        case .confirmSubmitFailed(let reason):
            return "登录确认提交失败（\(reason)），已保留窗口供您查看。"
        case .confirmResultUnknown:
            return "已点击确认但未收到完成回执，请检查企业微信确认窗口或原浏览器。"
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
    func countMatchingMessageLinks(url: String) -> Int
    func postReturnOnce() -> Bool
    func hasNewMatchingMessageLink(url: String, previousCount: Int) -> Bool
    func pressNewMessageLink(url: String, previousCount: Int) throws
    func pollNewConfirmWindows() -> [ConfirmWindowCandidate]
    func pressConfirmButton(windowID: String) -> Bool
    func waitForConfirmCompletion(windowID: String) -> ConfirmCompletionResult
    func closeConfirmWindow(windowID: String) -> Bool
    func revealForManualConfirm()
    func stopStealth() -> StealthReport?
    func sleepInterval(_ seconds: TimeInterval)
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
        onProgress: ((String) -> Void)? = nil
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
        defer {
            advance(to: "total")
            timings.append("total=\((stageStart - started) / 1_000_000)")
            onTiming?(timings.joined(separator: " "))
        }
        let before = FocusGuard.capture()

        defer {
            _ = backend.stopStealth()
        }

        try backend.prepareMainWindow(onProgress: onProgress)

        advance(to: "locate")
        let chatLookup = backend.locateChat(named: options.targetChat)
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
            let stealthReport = backend.stopStealth()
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

        var restoredChat = false
        var didAttemptRestore = false
        defer {
            if options.restoreChat && !chatLookup.currentHeaderMatches && !didAttemptRestore {
                advance(to: "cleanup")
                didAttemptRestore = true
                restoredChat = backend.restorePreviousChatIfStillOn(expectedChat: options.targetChat)
            }
        }

        advance(to: "switchChat")
        if chatLookup.currentHeaderMatches {
            onProgress?("[1/6] 已在「\(options.targetChat)」会话，跳过切换")
        } else {
            onProgress?("[1/6] 切换会话至「\(options.targetChat)」...")
            guard backend.selectChatAndVerifyHeader(named: options.targetChat) else {
                throw WeComDriverError.chatSwitchFailed(options.targetChat)
            }
            onProgress?("[1/6] 会话切换完成")
        }

        onProgress?("[2/6] 检查输入框并发送认证链接...")
        advance(to: "compose")
        let composeState = try backend.ensureComposeInputReady()
        if !composeState.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || composeState.hasAttachments {
            throw WeComDriverError.composeBoxNotEmpty
        }

        advance(to: "baseline")
        let preSendCount = backend.countMatchingMessageLinks(url: url)
        advance(to: "send")
        try backend.writeComposeTextAndVerify(url, expectedChat: options.targetChat)

        guard backend.postReturnOnce() else {
            throw WeComDriverError.axActionFailed("Failed to post Return key")
        }

        onProgress?("[3/6] 等待消息气泡并打开内置浏览器...")
        advance(to: "bubble")
        let messageDeadline = Date().addingTimeInterval(messageWaitTimeout)
        var foundMessage = backend.hasNewMatchingMessageLink(url: url, previousCount: preSendCount)
        while !foundMessage && Date() < messageDeadline {
            backend.sleepInterval(0.025)
            foundMessage = backend.hasNewMatchingMessageLink(url: url, previousCount: preSendCount)
        }
        guard foundMessage else {
            throw WeComDriverError.messageNotDetected
        }

        advance(to: "open")
        try backend.pressNewMessageLink(url: url, previousCount: preSendCount)

        onProgress?("[4/6] 等待登录确认页加载...")
        advance(to: "page")
        let confirmDeadline = Date().addingTimeInterval(confirmPollTimeout)
        var readyCandidate: ConfirmWindowCandidate?
        var unrecognizedSince: Date?

        while Date() < confirmDeadline {
            let candidates = backend.pollNewConfirmWindows()
            if candidates.count > 1 {
                throw WeComDriverError.ambiguousConfirmWindow(candidates.count)
            }
            if let only = candidates.first {
                switch only.verdict {
                case .valid:
                    readyCandidate = only
                case .errorPage:
                    throw WeComDriverError.confirmPageRejected("确认页显示错误提示")
                case .ambiguous(let reason):
                    throw WeComDriverError.confirmPageRejected(reason)
                case .loading:
                    unrecognizedSince = nil
                case .unrecognized(let reason):
                    let now = Date()
                    if let first = unrecognizedSince {
                        if now.timeIntervalSince(first) >= unrecognizedGracePeriod {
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
            backend.sleepInterval(0.025)
        }

        guard let targetWindow = readyCandidate,
              case .valid(let systemPrompt) = targetWindow.verdict else {
            throw WeComDriverError.confirmWindowTimeout("页面未在超时前就绪")
        }

        if !options.autoConfirm {
            onProgress?("[5/6] 已打开确认页（\(systemPrompt)），等待您手动确认。")
            backend.revealForManualConfirm()
            let stealthReport = backend.stopStealth()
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
                focusDiff: FocusGuard.compare(before: before, after: after),
                stealthReport: stealthReport
            )
        }

        onProgress?("[5/6] 校验通过（\(systemPrompt)），后台提交确认...")
        advance(to: "confirm")
        guard targetWindow.hasLoginButton, backend.pressConfirmButton(windowID: targetWindow.id) else {
            throw WeComDriverError.axActionFailed("无法点击确认按钮")
        }

        let completion = backend.waitForConfirmCompletion(windowID: targetWindow.id)
        switch completion {
        case .completed:
            break
        case .failed(let msg):
            throw WeComDriverError.confirmSubmitFailed(msg)
        case .timedOut:
            throw WeComDriverError.confirmResultUnknown
        }

        let confirmElapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        advance(to: "cleanup")
        var closedWindow = false
        if options.closeConfirmWindow {
            closedWindow = backend.closeConfirmWindow(windowID: targetWindow.id)
        }

        onProgress?("[6/6] 恢复原会话并校验无感指标...")
        if options.restoreChat && !chatLookup.currentHeaderMatches && !didAttemptRestore {
            didAttemptRestore = true
            restoredChat = backend.restorePreviousChatIfStillOn(expectedChat: options.targetChat)
        }

        let stealthReport = backend.stopStealth()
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
            focusDiff: FocusGuard.compare(before: before, after: after),
            stealthReport: stealthReport
        )
    }
}
