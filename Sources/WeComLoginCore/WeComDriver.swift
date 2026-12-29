import AppKit
import ApplicationServices
import Foundation
import OSLog

package enum ConfirmReadState: String {
    case noWindow = "未发现新窗口"
    case windowListUnavailable = "未读到企微窗口列表"
    case unverifiedWindow = "未能核实窗口是本次新建的"
    case noWebArea = "新窗口未返回网页控件"
    case redirecting = "网页地址为空或仍在跳转"
    case notLoaded = "网页未报告加载完成"
    case noButton = "网页已加载，未读到确认按钮"
    case checking = "页面未通过校验"
    case ready = "确认页已就绪"
    case multiple = "多个候选窗口"

    package static func classify(_ page: ConfirmPageSnapshot, verdict: ConfirmPageVerdict) -> Self {
        switch verdict {
        case .valid: return .ready
        case .loading:
            if page.url.isEmpty || page.url == "about:blank" { return .redirecting }
            if !page.isLoaded { return .notLoaded }
            return page.buttonTitles.contains(where: ConfirmPageParser.confirmButtonTitles.contains)
                ? .redirecting : .noButton
        default: return .checking
        }
    }
}

// A window becoming focused on another Space does not establish that it is new.
package struct ConfirmWindowLookup<Window: Equatable> {
    private let existing: [Window]
    private let chatWasListed: Bool
    private var observed: [Window] = []

    package init?(listed: [Window], direct: [Window], chat: Window) {
        existing = listed + direct
        guard existing.contains(chat) else { return nil }
        chatWasListed = listed.contains(chat)
    }

    package mutating func candidates(listed: [Window], direct: [Window], created: [Window]) -> [Window] {
        for win in (chatWasListed ? listed : []) + created {
            if !existing.contains(win) && !observed.contains(win) { observed.append(win) }
        }
        // Prefer the live handle, keeping the event handle if even AXMainWindow is unavailable.
        return observed.map { win in direct.first(where: { $0 == win }) ?? win }
    }
}

package enum BubbleTimeoutDiagnostics {
    package static func classifyCompose(rawText: String?, attachmentCount: Int, expectedURL: String) -> String {
        guard let rawText else { return "missing" }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == expectedURL || rawText == expectedURL {
            return "stillTargetURL"
        }
        if trimmed.isEmpty {
            return attachmentCount > 0 ? "attachments(count=\(attachmentCount))" : "empty"
        }
        return "otherText(len=\(trimmed.count),att=\(attachmentCount))"
    }

    package static func formatLogLine(
        polls: Int,
        composeState: String,
        headerMatch: Bool,
        hasMsgTable: Bool,
        rowsPre: Int?,
        rowsNow: Int?,
        scrollY: Double?,
        preMatches: Int,
        tailMatches: Int,
        tailLinks: Int,
        tailSameHostLinks: Int,
        lastRowRoles: [String],
        weComFront: Bool,
        axHidden: Bool?
    ) -> String {
        let rowsPreText = rowsPre.map(String.init) ?? "-1"
        let rowsNowText = rowsNow.map(String.init) ?? "-1"
        let scrollText = scrollY.map { String(format: "%.2f", $0) } ?? "none"
        let rolesText = lastRowRoles.isEmpty ? "none" : lastRowRoles.joined(separator: ",")
        let hidden = axHidden.map(String.init) ?? "unknown"
        return "polls=\(polls) compose=\(composeState) headerMatch=\(headerMatch) msgTable=\(hasMsgTable ? "found" : "missing") rowsPre=\(rowsPreText) rowsNow=\(rowsNowText) scrollY=\(scrollText) preMatches=\(preMatches) tailMatches=\(tailMatches) tailLinks=\(tailLinks) tailSameHostLinks=\(tailSameHostLinks) lastRowRoles=\(rolesText) weComFront=\(weComFront) axHidden=\(hidden)"
    }
}

package struct MenuModeToggleCandidate<Element> {
    package let element: Element
    package let containerFrame: CGRect, contentFrame: CGRect, buttonFrame: CGRect
    package let containerChildRoles: [String], contentChildRoles: [String]
    package let buttonTitle: String, buttonDescription: String, buttonHelp: String
    package let buttonIdentifier: String, buttonSubrole: String, buttonValue: String
    package let buttonChildCount: Int, buttonEnabled: Bool
    package let buttonActions: [String], buttonInMainWindow: Bool
    package init(
        element: Element, containerFrame: CGRect, containerChildRoles: [String],
        contentFrame: CGRect, contentChildRoles: [String], buttonFrame: CGRect,
        buttonTitle: String, buttonDescription: String, buttonHelp: String,
        buttonIdentifier: String, buttonSubrole: String, buttonValue: String,
        buttonChildCount: Int, buttonEnabled: Bool, buttonActions: [String], buttonInMainWindow: Bool
    ) {
        self.element = element; self.containerFrame = containerFrame
        self.containerChildRoles = containerChildRoles; self.contentFrame = contentFrame
        self.contentChildRoles = contentChildRoles; self.buttonFrame = buttonFrame
        self.buttonTitle = buttonTitle; self.buttonDescription = buttonDescription; self.buttonHelp = buttonHelp
        self.buttonIdentifier = buttonIdentifier; self.buttonSubrole = buttonSubrole; self.buttonValue = buttonValue
        self.buttonChildCount = buttonChildCount; self.buttonEnabled = buttonEnabled
        self.buttonActions = buttonActions; self.buttonInMainWindow = buttonInMainWindow
    }
}

package enum MenuModeToggleMatch<Element: Equatable>: Equatable { case found(Element), notFound, disabled, ambiguous(Int) }
package enum MenuModeToggleDecision<Element: Equatable>: Equatable { case skipExistingEditor, press(Element), stop(String) }

public final class LiveWeComBackend: WeComFlowBackend {
    private let options: LoginOptions
    private var pid: pid_t = 0
    private var mainWin: AXUIElement?
    private var stealthGuard: StealthGuard?
    private var previouslyMinimized: AXUIElement?

    private var convTable: AXUIElement?
    private var convScrollBar: AXUIElement?
    private var previousScrollValue: Double?
    private var targetRows: [AXUIElement] = []
    private var previousSelectedRows: [AXUIElement] = []
    private var previousChatTitle: String?
    private var previousRowIndex: Int?
    private var didRestore = false

    private var headerPath: [Int]?
    private var editorPath: [Int]?
    private var inputArea: AXUIElement?
    private var lastWrittenURL: String?
    private var didAttemptReturn = false
    private var localTakeoverReason: UserTakeoverReason?
    private var didStopStealth = false
    private var lastStealthReport: StealthReport?
    private var missingInputSince: ContinuousClock.Instant?
    private var messagePollAttempt = 0
    private var preSendRowCount: Int?
    private var msgTable: AXUIElement?
    private var windowLookup: ConfirmWindowLookup<AXUIElement>?
    private var readState: ConfirmReadState?
    private var polls = 0
    private var stateChanges = 0
    private struct TrackedConfirmWindow {
        let window: AXUIElement
        var webArea: AXUIElement?
        var loginButton: AXUIElement?
        var closeButton: AXUIElement?
    }
    private struct ConfirmTimingStats {
        var windowListDuration: Duration = .zero
        var webAreaLookupDuration: Duration = .zero
        var webContentWalkDuration: Duration = .zero
        var waitStarted: ContinuousClock.Instant?
        var waitEnded: ContinuousClock.Instant?
        var cacheHits = 0
        var cacheMisses = 0
        var cacheInvalidations = 0

        func formatted(polls: Int) -> String? {
            guard polls > 0 || waitStarted != nil else { return nil }
            func ms(_ d: Duration) -> Int { Int(d / .milliseconds(1)) }
            let totalMs = waitStarted.map { ms($0.duration(to: waitEnded ?? .now)) } ?? 0
            return "confirmPolls=\(polls) confirmListMs=\(ms(windowListDuration)) " +
                "confirmLookupMs=\(ms(webAreaLookupDuration)) confirmWalkMs=\(ms(webContentWalkDuration)) " +
                "confirmTotalMs=\(totalMs) confirmCache=\(cacheHits)/\(cacheMisses)/\(cacheInvalidations)"
        }
    }
    public var confirmWaitDetail: String? { readState?.rawValue }
    public var confirmTimingSummary: String? { confirmStats.formatted(polls: polls) }
    private var confirmStats = ConfirmTimingStats()
    private var windowMap: [String: TrackedConfirmWindow] = [:]

    public init(options: LoginOptions) {
        self.options = options
    }

    public func prepareMainWindow(onProgress: ((String) -> Void)?) throws {
        let resolvedPID = try WeComDriver.findWeComMainPID()
        self.pid = resolvedPID

        if !options.dryRun {
            let hideEnabled = options.autoConfirm && options.stealthHideWeCom
            let windows = hideEnabled ? WeComDriver.listWindows(for: resolvedPID) : []
            let minimized = windows.first {
                AXHelper.stringAttribute($0, kAXTitleAttribute) == "企业微信" && AXHelper.boolAttribute($0, kAXMinimizedAttribute)
            }
            let guardObj = StealthGuard(
                weComPID: resolvedPID,
                previousFrontApp: NSWorkspace.shared.frontmostApplication,
                restoreVisibilityOnStop: hideEnabled && !options.keepWeComHiddenAfter,
                observeOnly: !hideEnabled
            )
            let focusTarget = minimized == nil ? guardObj.unfocusedChatWindow(in: windows) : nil
            guardObj.start(deferringHideFor: minimized ?? focusTarget)
            self.stealthGuard = guardObj
            if let minimized {
                onProgress?("[0/6] 检测到企微主窗口已最小化，正在后台恢复...")
                guard guardObj.restoreMinimizedMainWindow(minimized) else {
                    throw WeComDriverError.backgroundWindowUnavailable
                }
                previouslyMinimized = minimized
                guardObj.forceKeepHiddenOnStop()
            } else if let focusTarget {
                guardObj.focusThenHide(focusTarget)
            }
        }

        self.mainWin = try WeComDriver.ensureMainWindow(
            pid: resolvedPID,
            stealthGuard: stealthGuard,
            allowRecover: !options.dryRun,
            restoredWindow: previouslyMinimized,
            onProgress: onProgress
        )
        if let stealthGuard, stealthGuard.isHidingEnabled, let mainWin {
            switch stealthGuard.prepareForChat(mainWin) {
            case .ready:
                break
            case .focusUnavailable:
                throw WeComDriverError.windowFocusUnavailable
            case .visibilityUnconfirmed:
                throw WeComDriverError.windowVisibilityUnconfirmed
            }
        }
    }

    public func locateChat(named name: String) -> (matchCount: Int, currentHeaderMatches: Bool) {
        guard let mainWin else { return (0, false) }
        preSendRowCount = nil
        // Let the input settle during the full uniqueness scan, only for an already open chat.
        missingInputSince = nil
        if !options.dryRun, isChatHeaderMatching(name),
           WeComDriver.findComposeInputArea(in: mainWin, path: &editorPath) == nil {
            missingInputSince = .now
        }
        var matches = WeComDriver.findConversationRows(in: mainWin, named: name, pid: pid, allowCache: !options.dryRun)
        var headerMatches = isChatHeaderMatching(name)
        if !headerMatches { missingInputSince = nil }

        if !options.dryRun,
           takeoverReason() == nil,
           matches.rows.isEmpty,
           !headerMatches,
           let table = matches.table,
           let sb = WeComDriver.verticalScrollBar(for: table),
           sb.value > 0.01,
           AXHelper.isAttributeSettable(sb.bar, kAXValueAttribute) {
            let scrollStart = ContinuousClock.now
            if AXHelper.setAttribute(kAXValueAttribute, value: NSNumber(value: 0.0), on: sb.bar) == .success {
                convScrollBar = sb.bar
                previousScrollValue = sb.value
                if let rescanned = WeComDriver.afterScroll(atTop: {
                    guard let value = AXHelper.attribute(sb.bar, kAXValueAttribute) as? NSNumber else { return false }
                    return value.doubleValue <= 0.01
                }, stop: { self.takeoverReason() != nil }, scan: {
                    WeComDriver.findConversationRows(in: mainWin, named: name, pid: self.pid, allowCache: false, scrollStart: scrollStart)
                }) {
                    matches = rescanned
                    headerMatches = isChatHeaderMatching(name)
                }
            }
        }

        convTable = matches.table
        targetRows = matches.rows
        previousChatTitle = nil
        previousRowIndex = nil
        if let table = convTable {
            previousSelectedRows = (AXHelper.attribute(table, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? []
            if previousSelectedRows.count == 1 {
                let prevRow = previousSelectedRows[0]
                previousChatTitle = WeComDriver.primaryTitle(of: prevRow)
                previousRowIndex = (AXHelper.attribute(prevRow, "AXIndex") as? NSNumber)?.intValue
            }
        }
        return (matches.rows.count, headerMatches)
    }

    public func selectChatAndVerifyHeader(named name: String) -> Bool {
        missingInputSince = nil
        preSendRowCount = nil
        guard takeoverReason() == nil, let mainWin, let table = convTable, targetRows.count == 1,
              WeComDriver.rowMatchesPrimaryTitle(targetRows[0], named: name), takeoverReason() == nil else {
            let outcome = SwitchChatOutcome(
                succeeded: false,
                outcome: takeoverReason() != nil ? "takeover" : "precheckFailed",
                attempts: 0,
                fallback: .none,
                lastErrors: SwitchChatAttemptResult()
            )
            logSwitchChatDiagnostics(
                outcome: outcome,
                targetName: name,
                row: targetRows.count == 1 ? targetRows[0] : nil,
                table: convTable
            )
            return false
        }

        var activeTable = table
        var activeRow = targetRows[0]
        let outcome = WeComDriver.switchChatWithRetry(
            shouldAbort: { self.takeoverReason() != nil },
            headerReady: { self.isChatHeaderMatching(name) },
            rowStillValid: { WeComDriver.rowMatchesPrimaryTitle(activeRow, named: name) },
            selectInitial: { WeComDriver.selectRow(activeRow, in: activeTable) },
            selectFallback: { needsRelocate in
                guard self.takeoverReason() == nil else { return nil }
                if needsRelocate {
                    WeComDriver.conversationLookupCache.invalidate(pid: self.pid)
                    let rescanned = WeComDriver.findConversationRows(in: mainWin, named: name, pid: self.pid, allowCache: false)
                    guard self.takeoverReason() == nil,
                          let freshTable = rescanned.table,
                          rescanned.rows.count == 1,
                          WeComDriver.rowMatchesPrimaryTitle(rescanned.rows[0], named: name) else {
                        return nil
                    }
                    activeTable = freshTable
                    activeRow = rescanned.rows[0]
                    self.convTable = freshTable
                    self.targetRows = rescanned.rows
                    let result = WeComDriver.selectRowWithFallback(activeRow, in: activeTable).result
                    return (.relocateAndSelect, result)
                }
                guard WeComDriver.rowMatchesPrimaryTitle(activeRow, named: name) else { return nil }
                return WeComDriver.selectRowWithFallback(activeRow, in: activeTable)
            }
        )

        let verified = outcome.succeeded && takeoverReason() == nil && isChatHeaderMatching(name)
        let finalOutcome: SwitchChatOutcome
        if outcome.succeeded && !verified {
            finalOutcome = SwitchChatOutcome(
                succeeded: false,
                outcome: takeoverReason() != nil ? "takeover" : "failed",
                attempts: outcome.attempts,
                fallback: outcome.fallback,
                lastErrors: outcome.lastErrors
            )
        } else {
            finalOutcome = outcome
        }

        if !verified || finalOutcome.outcome != "ok" {
            logSwitchChatDiagnostics(
                outcome: finalOutcome,
                targetName: name,
                row: activeRow,
                table: activeTable
            )
        }
        return verified
    }

    public func isChatHeaderMatching(_ name: String) -> Bool {
        guard let mainWin else { return false }
        return WeComDriver.isChatHeaderMatching(name, in: mainWin, path: &headerPath)
    }

    public func restorePreviousChatIfStillOn(expectedChat: String) -> Bool {
        guard !didRestore, takeoverReason() == nil, let mainWin, let table = convTable else {
            return false
        }
        didRestore = true
        guard isChatHeaderMatching(expectedChat) else {
            markUserTakeover(.chatSwitched)
            return false
        }
        guard takeoverReason() == nil, !previousSelectedRows.isEmpty else { return false }

        let start = ContinuousClock.now
        let activeTable = table
        var activeRow = previousSelectedRows[0]
        var relocated = false
        let prevTitle = previousChatTitle
        let prevIndex = previousRowIndex

        func relocatePreviousRow() -> AXUIElement? {
            guard let prevTitle else { return nil }
            let rows = (AXHelper.attribute(activeTable, kAXRowsAttribute) as? [AXUIElement]) ?? []
            let indices = WeComDriver.nearbyRestoreIndices(totalRows: rows.count, anchorIndex: prevIndex)
            var found: [AXUIElement] = []
            for idx in indices {
                let row = rows[idx]
                let matched = WeComDriver.matchesConversation(prevTitle, title: WeComDriver.standardConversationTitle(row)) {
                    WeComDriver.rowMatchesPrimaryTitle(row, named: prevTitle)
                }
                if matched { found.append(row) }
            }
            return found.count == 1 ? found[0] : nil
        }

        if let prevTitle, !WeComDriver.rowMatchesPrimaryTitle(activeRow, named: prevTitle) {
            if let fresh = relocatePreviousRow() {
                activeRow = fresh
                relocated = true
            } else {
                // Retry after restoring scroll offset if the original chat was scrolled out of view.
                restoreScrollIfNeeded()
                if let fresh = relocatePreviousRow() {
                    activeRow = fresh
                    relocated = true
                } else {
                    let ms = Int(start.duration(to: .now) / .milliseconds(1))
                    let line = "hadTitle=true relocated=false outcome=notFound attempts=0 fallback=none elapsedMs=\(ms)"
                    Logger(subsystem: "com.local.WeComLoginHelper", category: "ChatRestore").notice("\(line, privacy: .public)")
                    return false
                }
            }
        }

        var restoreHeaderPath: [Int]?
        func isRestored() -> Bool {
            if let prevTitle {
                return WeComDriver.isChatHeaderMatching(prevTitle, in: mainWin, path: &restoreHeaderPath)
            }
            return !isChatHeaderMatching(expectedChat)
        }

        let app = WeComDriver.axApp(for: pid)
        func ensureMainIfNeeded() {
            guard takeoverReason() == nil else { return }
            if AXHelper.attribute(app, kAXMainWindowAttribute).map({ CFEqual($0, mainWin) }) != true {
                _ = AXHelper.setAttribute(kAXMainAttribute, value: kCFBooleanTrue, on: mainWin)
            }
        }

        let outcome = WeComDriver.switchChatWithRetry(
            initialTimeout: 0.35,
            retryTimeout: 0.55,
            pollInterval: 0.04,
            shouldAbort: { self.takeoverReason() != nil },
            headerReady: isRestored,
            rowStillValid: {
                if let prevTitle {
                    return WeComDriver.rowMatchesPrimaryTitle(activeRow, named: prevTitle)
                }
                return AXHelper.stringAttribute(activeRow, kAXRoleAttribute) == kAXRowRole
            },
            selectInitial: {
                ensureMainIfNeeded()
                return WeComDriver.selectRow(activeRow, in: activeTable)
            },
            selectFallback: { needsRelocate in
                guard self.takeoverReason() == nil else { return nil }
                ensureMainIfNeeded()
                if needsRelocate, let fresh = relocatePreviousRow() {
                    activeRow = fresh
                    relocated = true
                    let result = WeComDriver.selectRowWithFallback(activeRow, in: activeTable).result
                    return (.relocateAndSelect, result)
                }
                if let prevTitle, !WeComDriver.rowMatchesPrimaryTitle(activeRow, named: prevTitle) {
                    return nil
                }
                return WeComDriver.selectRowWithFallback(activeRow, in: activeTable)
            }
        )

        if takeoverReason() == nil {
            restoreScrollIfNeeded()
        }
        let elapsedMs = Int(start.duration(to: .now) / .milliseconds(1))
        let line = "hadTitle=\(prevTitle != nil) relocated=\(relocated) outcome=\(outcome.outcome) " +
            "attempts=\(outcome.attempts) fallback=\(outcome.fallback.rawValue) elapsedMs=\(elapsedMs)"
        Logger(subsystem: "com.local.WeComLoginHelper", category: "ChatRestore").notice("\(line, privacy: .public)")
        return outcome.succeeded
    }

    private func restoreScrollIfNeeded() {
        if let bar = convScrollBar, let prev = previousScrollValue {
            _ = AXHelper.setAttribute(kAXValueAttribute, value: NSNumber(value: prev), on: bar)
            convScrollBar = nil
            previousScrollValue = nil
        }
    }

    public func inspectComposeBoxIfVisible() -> (text: String, hasAttachments: Bool)? {
        guard let mainWin, let area = WeComDriver.findComposeInputArea(in: mainWin, path: &editorPath) else {
            return nil
        }
        let text = AXHelper.stringAttribute(area, kAXValueAttribute)
        let hasAttachments = AXHelper.childCount(of: area) > 0
        return (text, hasAttachments)
    }

    public func ensureComposeInputReady() throws -> (text: String, hasAttachments: Bool) {
        if let reason = takeoverReason() { throw composeTakeover(reason) }
        guard let mainWin else { throw WeComDriverError.mainWindowNotFound }
        let area = try WeComDriver.waitForComposeInputArea(in: mainWin, missingSince: missingInputSince, path: &editorPath)
            ?? openMenuComposer(in: mainWin)
        self.inputArea = area
        return (AXHelper.stringAttribute(area, kAXValueAttribute), AXHelper.childCount(of: area) > 0)
    }

    private func composeTakeover(_ reason: UserTakeoverReason) -> WeComDriverError {
        markUserTakeover(reason)
        return .userTakeover(stage: "检查输入框", reason: reason.rawValue,
                             wroteLink: false, sent: false, confirmAttempted: false, confirmed: false)
    }

    private func openMenuComposer(in mainWin: AXUIElement) throws -> AXUIElement {
        let target = options.targetChat
        let match: MenuModeToggleMatch<AXUIElement> = options.dryRun ? .notFound : WeComDriver.waitForMenuModeToggle(
            find: { WeComDriver.findMenuModeToggle(in: mainWin) },
            stop: { self.takeoverReason() != nil || WeComDriver.findComposeInputArea(in: mainWin, path: &self.editorPath) != nil }
        )
        // Switching chats can leave the old header and the new row visible together.
        let headerOK = isChatHeaderMatching(target)
        let rowOK = WeComDriver.isSelectedConversationRowMatching(target, in: convTable)
        let appeared = WeComDriver.findComposeInputArea(in: mainWin, path: &editorPath)
        let takeover = takeoverReason()
        let action = WeComDriver.decideMenuModeToggleAction(
            hasExistingEditor: appeared != nil, dryRun: options.dryRun, hasTakeover: takeover != nil,
            headerMatches: headerOK, selectedRowMatches: rowOK, toggleMatch: match
        )
        if let takeover { throw composeTakeover(takeover) }
        guard headerOK && rowOK else { throw composeTakeover(.chatSwitched) }
        var area = appeared
        switch action {
        case .skipExistingEditor:
            break
        case .stop(let reason):
            throw WeComDriverError.inputBoxNotFound(reason)
        case .press(let button):
            guard WeComDriver.findMenuModeToggle(in: mainWin) == .found(button),
                  WeComDriver.isMenuModeToggleUsable(button, in: mainWin) else {
                throw WeComDriverError.inputBoxNotFound("菜单切换按钮已变化，请手动展开输入框")
            }
            guard WeComDriver.isSelectedConversationRowMatching(target, in: convTable),
                  isChatHeaderMatching(target) else { throw composeTakeover(.chatSwitched) }
            if let reason = takeoverReason() { throw composeTakeover(reason) }
            guard AXHelper.performPress(button) == .success else {
                throw WeComDriverError.inputBoxNotFound("无法切换到输入模式，请手动展开输入框")
            }
            _ = WeComDriver.waitUntil(timeout: 1.0, interval: 0.06) {
                if self.takeoverReason() != nil { return true }
                area = WeComDriver.findComposeInputArea(in: mainWin, path: &self.editorPath)
                return area != nil
            }
            if let reason = takeoverReason() { throw composeTakeover(reason) }
            guard WeComDriver.isSelectedConversationRowMatching(target, in: convTable),
                  isChatHeaderMatching(target) else { throw composeTakeover(.chatSwitched) }
        }
        guard let area, WeComDriver.isOwnedByMainWindow(area, mainWin: mainWin) else {
            throw WeComDriverError.inputBoxNotFound("未确认当前窗口的输入框，请手动展开后再试")
        }
        return area
    }

    public func writeComposeTextAndVerify(_ text: String, expectedChat: String) throws {
        func throwIfTakenOver(_ stage: String, wrote: Bool) throws {
            if let reason = takeoverReason() {
                throw WeComDriverError.userTakeover(
                    stage: stage,
                    reason: reason.rawValue,
                    wroteLink: wrote,
                    sent: false,
                    confirmAttempted: false,
                    confirmed: false
                )
            }
        }
        try throwIfTakenOver("写入链接前", wrote: false)
        guard let mainWin, let area = inputArea else {
            throw WeComDriverError.inputBoxNotFound("输入框引用失效")
        }
        // The history scan may take long enough for the user to switch chats or start typing.
        guard isChatHeaderMatching(expectedChat) else {
            markUserTakeover(.chatSwitched)
            try throwIfTakenOver("写入链接前", wrote: false)
            throw WeComDriverError.chatSwitchFailed(expectedChat)
        }
        guard AXHelper.hasPostEventAccess() else {
            throw WeComDriverError.axActionFailed("缺少按键投递权限，未写入链接")
        }
        let app = WeComDriver.axApp(for: pid)
        func windowReady() -> Bool {
            WeComDriver.isMainAndFocused(mainWin, in: app) &&
            AXHelper.attribute(area, kAXWindowAttribute).map { CFEqual($0, mainWin) } == true
        }
        func editorReady() -> Bool {
            AXHelper.attribute(app, kAXFocusedUIElementAttribute).map { CFEqual($0, area) } == true
        }
        let focusEstablished = WeComDriver.establishInputFocus(
            windowReady: windowReady,
            selectMain: {
                guard self.takeoverReason() == nil else { return }
                // A previous confirmation window may have left WeCom without a main window.
                _ = AXHelper.setAttribute(kAXMainAttribute, value: kCFBooleanTrue, on: mainWin)
                guard self.takeoverReason() == nil else { return }
                _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: mainWin)
                // AXRaise can unhide the app while preparing the editor.
                guard self.stealthGuard?.isHidingEnabled != true, !windowReady(),
                      self.takeoverReason() == nil else { return }
                _ = AXUIElementPerformAction(mainWin, kAXRaiseAction as CFString)
            },
            editorReady: editorReady,
            selectEditor: {
                guard self.takeoverReason() == nil else { return }
                _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: area)
            },
            shouldAbort: { self.takeoverReason() != nil }
        )
        try throwIfTakenOver("建立输入焦点", wrote: false)
        guard focusEstablished else {
            logFocusDiagnostics(stage: "establish", area: area)
            // Name the failed phase so the next field report distinguishes window vs editor focus.
            throw windowReady() ? WeComDriverError.inputFocusUnavailable : WeComDriverError.windowFocusUnavailable
        }
        if let stealthGuard, stealthGuard.isHidingEnabled,
           !stealthGuard.waitUntilOffscreen(phase: "beforeWrite", mainWindow: mainWin) {
            try throwIfTakenOver("写入链接前", wrote: false)
            throw WeComDriverError.windowVisibilityUnconfirmed
        }
        try throwIfTakenOver("写入链接前", wrote: false)
        guard isChatHeaderMatching(expectedChat),
              let current = WeComDriver.findComposeInputArea(in: mainWin, path: &editorPath), CFEqual(area, current) else {
            markUserTakeover(.chatSwitched)
            try throwIfTakenOver("写入链接前", wrote: false)
            throw WeComDriverError.chatSwitchFailed(expectedChat)
        }
        guard windowReady(), editorReady() else {
            logFocusDiagnostics(stage: "beforeWrite", area: area)
            throw WeComDriverError.inputFocusUnavailable
        }
        guard let draft = AXHelper.attribute(area, kAXValueAttribute) as? String,
              draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              AXHelper.childCount(of: area) == 0 else {
            throw WeComDriverError.composeBoxNotEmpty
        }
        try throwIfTakenOver("写入链接前", wrote: false)
        let err = AXHelper.setValue(text, on: area)
        guard err == .success else {
            throw WeComDriverError.composeWriteFailed("AXError \(err.rawValue)")
        }
        lastWrittenURL = text
        let matched = WeComDriver.waitUntil(timeout: 0.15, interval: 0.025) {
            AXHelper.stringAttribute(area, kAXValueAttribute) == text
        }
        guard matched else {
            try throwIfTakenOver("写入链接后", wrote: true)
            throw WeComDriverError.composeWriteFailed("回读内容不一致")
        }
        usleep(15_000)
        try throwIfTakenOver("写入链接后", wrote: true)
        guard isChatHeaderMatching(expectedChat) else {
            markUserTakeover(.chatSwitched)
            try throwIfTakenOver("写入链接后", wrote: true)
            throw WeComDriverError.chatSwitchFailed(expectedChat)
        }
        guard windowReady(), editorReady() else {
            logFocusDiagnostics(stage: "beforeReturn", area: area)
            throw WeComDriverError.inputFocusUnavailable
        }
        guard AXHelper.stringAttribute(area, kAXValueAttribute) == text else {
            markUserTakeover(.composeChanged)
            try throwIfTakenOver("写入链接后", wrote: true)
            throw WeComDriverError.composeWriteFailed("回车前输入内容发生变化")
        }
    }

    public func countMatchingMessageLinks(url: String) -> Int? {
        guard let mainWin else { return nil }
        guard let rows = WeComDriver.readMessageRows(
            cachedTable: &msgTable,
            relocate: { WeComDriver.findMessageTable(in: mainWin, excludingConvTable: self.convTable) },
            fetchRows: { AXHelper.attribute($0, kAXRowsAttribute) as? [AXUIElement] }
        ) else {
            return nil
        }
        preSendRowCount = rows.count
        return WeComDriver.matchingMessageLinks(url: url, inRows: rows).count
    }

    public func postReturnOnce() -> Bool {
        guard !didAttemptReturn, takeoverReason() == nil else {
            return false
        }
        guard let mainWin, let area = inputArea, let expectedURL = lastWrittenURL else {
            return false
        }
        guard isChatHeaderMatching(options.targetChat) else {
            markUserTakeover(.chatSwitched)
            return false
        }
        let app = WeComDriver.axApp(for: pid)
        let windowReady = WeComDriver.isMainAndFocused(mainWin, in: app) &&
            AXHelper.attribute(area, kAXWindowAttribute).map { CFEqual($0, mainWin) } == true
        let editorReady = AXHelper.attribute(app, kAXFocusedUIElementAttribute).map { CFEqual($0, area) } == true
        guard windowReady, editorReady else {
            logFocusDiagnostics(stage: "postReturn", area: area)
            return false
        }
        guard AXHelper.stringAttribute(area, kAXValueAttribute) == expectedURL,
              AXHelper.childCount(of: area) == 0 else {
            markUserTakeover(.composeChanged)
            return false
        }
        guard takeoverReason() == nil else {
            return false
        }
        didAttemptReturn = true
        lastWrittenURL = nil
        messagePollAttempt = 0
        return AXHelper.postReturnKey(to: pid)
    }

    public func hasNewMatchingMessageLink(url: String, previousCount: Int) -> Bool {
        defer { messagePollAttempt += 1 }
        guard let mainWin else { return false }
        guard let rows = WeComDriver.readMessageRows(
            cachedTable: &msgTable,
            relocate: { WeComDriver.findMessageTable(in: mainWin, excludingConvTable: self.convTable) },
            fetchRows: { AXHelper.attribute($0, kAXRowsAttribute) as? [AXUIElement] }
        ) else {
            return false
        }
        return WeComDriver.matchingMessageLinks(url: url, inRows: rows, exceeding: previousCount,
                                                pollAttempt: messagePollAttempt).count > previousCount
    }

    public func logMessageNotDetectedDiagnostics(expectedURL: String, preSendCount: Int) {
        let composeEl = inputArea ?? mainWin.flatMap { WeComDriver.findComposeInputArea(in: $0) }
        let composeState: String
        if let composeEl {
            let rawText = AXHelper.attribute(composeEl, kAXValueAttribute) as? String
            let attCount = AXHelper.childCount(of: composeEl)
            composeState = BubbleTimeoutDiagnostics.classifyCompose(
                rawText: rawText,
                attachmentCount: attCount,
                expectedURL: expectedURL
            )
        } else {
            composeState = "missing"
        }

        let headerMatch = isChatHeaderMatching(options.targetChat)
        let table = msgTable ?? mainWin.flatMap { WeComDriver.findMessageTable(in: $0, excludingConvTable: convTable) }

        var rowsNow: Int?
        var scrollY: Double?
        var tailLinks = 0
        var tailMatches = 0
        var tailSameHostLinks = 0
        var lastRowRoles: [String] = []

        if let table {
            let rows = (AXHelper.attribute(table, kAXRowsAttribute) as? [AXUIElement]) ?? []
            rowsNow = rows.count
            scrollY = WeComDriver.verticalScrollBar(for: table)?.value
            let expectedHost = URLComponents(string: expectedURL)?.host?.lowercased()

            for row in rows.suffix(3) {
                AXHelper.walkRow(row, maxDepth: 6, maxNodes: 40, role: "AXLink", attribute: "AXURL") { _, value in
                    tailLinks += 1
                    if value == expectedURL {
                        tailMatches += 1
                    }
                    if let expectedHost,
                       let host = URLComponents(string: value)?.host?.lowercased(),
                       host == expectedHost {
                        tailSameHostLinks += 1
                    }
                }
            }

            if let lastRow = rows.last {
                var seenRoles = Set<String>()
                AXHelper.walk(lastRow, maxDepth: 6, maxNodes: 60) { el in
                    let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
                    if !role.isEmpty && seenRoles.insert(role).inserted {
                        lastRowRoles.append(role)
                    }
                    return lastRowRoles.count < 10
                }
            }
        }

        let weComFront = pid != 0 && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        let axHidden = pid != 0 ? (AXHelper.attribute(WeComDriver.axApp(for: pid), kAXHiddenAttribute) as? Bool) : nil

        let line = BubbleTimeoutDiagnostics.formatLogLine(
            polls: messagePollAttempt,
            composeState: composeState,
            headerMatch: headerMatch,
            hasMsgTable: table != nil,
            rowsPre: preSendRowCount,
            rowsNow: rowsNow,
            scrollY: scrollY,
            preMatches: preSendCount,
            tailMatches: tailMatches,
            tailLinks: tailLinks,
            tailSameHostLinks: tailSameHostLinks,
            lastRowRoles: lastRowRoles,
            weComFront: weComFront,
            axHidden: axHidden
        )
        Logger(subsystem: "com.local.WeComLoginHelper", category: "BubbleWait").notice("\(line, privacy: .public)")
    }

    public func pressNewMessageLink(url: String, previousCount: Int) throws {
        if let reason = takeoverReason() {
            throw WeComDriverError.userTakeover(
                stage: "打开链接前",
                reason: reason.rawValue,
                wroteLink: true,
                sent: true,
                confirmAttempted: false,
                confirmed: false
            )
        }
        guard let mainWin else { throw WeComDriverError.mainWindowNotFound }
        guard isChatHeaderMatching(options.targetChat) else {
            markUserTakeover(.chatSwitched)
            throw WeComDriverError.userTakeover(
                stage: "打开链接前",
                reason: UserTakeoverReason.chatSwitched.rawValue,
                wroteLink: true,
                sent: true,
                confirmAttempted: false,
                confirmed: false
            )
        }
        guard let rows = WeComDriver.readMessageRows(
            cachedTable: &msgTable,
            relocate: { WeComDriver.findMessageTable(in: mainWin, excludingConvTable: self.convTable) },
            fetchRows: { AXHelper.attribute($0, kAXRowsAttribute) as? [AXUIElement] }
        ) else {
            throw WeComDriverError.messageNotDetected
        }
        let links = WeComDriver.matchingMessageLinks(url: url, inRows: rows, exceeding: previousCount)
        guard links.count > previousCount, let targetLink = links.last else {
            throw WeComDriverError.messageNotDetected
        }

        let listed = readWindows() ?? []
        let direct = WeComDriver.directWindows(for: pid)
        guard let baseline = ConfirmWindowLookup(listed: listed, direct: direct, chat: mainWin) else {
            throw WeComDriverError.axActionFailed("无法核对原有企微窗口，未打开链接")
        }
        if let reason = takeoverReason() {
            throw WeComDriverError.userTakeover(
                stage: "打开链接前",
                reason: reason.rawValue,
                wroteLink: true,
                sent: true,
                confirmAttempted: false,
                confirmed: false
            )
        }
        windowLookup = baseline
        stealthGuard?.beginLinkWindowCapture()
        let pressErr = AXHelper.performPress(targetLink)
        guard pressErr == .success else {
            throw WeComDriverError.axActionFailed("AXPress on chat link failed (\(pressErr.rawValue))")
        }
    }

    private func readWindows() -> [AXUIElement]? {
        AXHelper.attribute(WeComDriver.axApp(for: pid), kAXWindowsAttribute) as? [AXUIElement]
    }

    public func pollNewConfirmWindows() -> [ConfirmWindowCandidate] {
        polls += 1
        let pollStart = ContinuousClock.now
        if confirmStats.waitStarted == nil {
            confirmStats.waitStarted = pollStart
        }
        var state = ConfirmReadState.noWindow
        let listed = readWindows()
        let created = stealthGuard?.takeCreatedWindows() ?? []
        let direct = WeComDriver.directWindows(for: pid)
        confirmStats.windowListDuration += pollStart.duration(to: .now)
        let windows = windowLookup?.candidates(listed: listed ?? [], direct: direct, created: created) ?? []
        defer {
            confirmStats.waitEnded = .now
            if state != readState {
                readState = state
                stateChanges += 1
                if stateChanges <= 8 || state == .ready {
                    let line = "poll=\(polls) state=\(state.rawValue) listed=\(listed?.count ?? -1) direct=\(direct.count) created=\(created.count) tracked=\(windows.count)"
                    Logger(subsystem: "com.local.WeComLoginHelper", category: "ConfirmPage").notice("\(line, privacy: .public)")
                }
            }
        }
        guard !windows.isEmpty else {
            if listed?.isEmpty != false {
                state = direct.contains(where: { $0 != mainWin }) ? .unverifiedWindow : .windowListUnavailable
            }
            return []
        }
        var candidates: [ConfirmWindowCandidate] = []
        for win in windows {
            let existing = windowMap.first(where: { CFEqual($0.value.window, win) })
            if existing == nil {
                var owner: pid_t = 0
                guard AXUIElementGetPid(win, &owner) == .success, owner == pid,
                      AXHelper.stringAttribute(win, kAXRoleAttribute) == kAXWindowRole else { continue }
            }
            if AXHelper.boolAttribute(win, kAXMinimizedAttribute) { continue }

            let winID = existing?.key ?? String(windowMap.count)
            var tracked = existing?.value ?? TrackedConfirmWindow(window: win)
            var cachedWeb = tracked.webArea
            var lookupDur: Duration = .zero
            var walkDur: Duration = .zero

            let readResult = WeComDriver.readWithCachedWebArea(
                cached: &cachedWeb,
                validateOwnership: { web in
                    WeComDriver.isOwnedByMainWindow(web, mainWin: win)
                },
                readSnapshot: { web in
                    let t0 = ContinuousClock.now
                    defer { walkDur += t0.duration(to: .now) }
                    return WeComDriver.readConfirmWebSnapshot(from: web, policy: options.confirmPagePolicy)
                },
                findWebArea: {
                    let t0 = ContinuousClock.now
                    defer { lookupDur += t0.duration(to: .now) }
                    return WeComDriver.findConfirmWebArea(in: win)
                }
            )
            confirmStats.webAreaLookupDuration += lookupDur
            confirmStats.webContentWalkDuration += walkDur

            guard let result = readResult else {
                tracked.webArea = nil
                if existing != nil {
                    windowMap[winID] = tracked
                }
                if candidates.isEmpty { state = .noWebArea }
                continue
            }
            switch result.outcome {
            case .cacheHit: confirmStats.cacheHits += 1
            case .cacheMiss: confirmStats.cacheMisses += 1
            case .cacheInvalidated: confirmStats.cacheInvalidations += 1
            }

            tracked.webArea = result.webArea
            tracked.loginButton = result.snapshot.loginButton
            if tracked.closeButton == nil {
                tracked.closeButton = WeComDriver.findCloseButton(in: win)
            }
            windowMap[winID] = tracked
            state = windowMap.count > 1 ? .multiple : .classify(result.snapshot.snapshot, verdict: result.snapshot.verdict)
            candidates.append(ConfirmWindowCandidate(
                id: winID,
                verdict: result.snapshot.verdict,
                hasLoginButton: result.snapshot.loginButton != nil
            ))
        }
        return candidates
    }

    fileprivate func logFinalPageState() {
        if let readState, readState != .ready {
            let line = "final=\(readState.rawValue) polls=\(polls) changes=\(stateChanges)"
            Logger(subsystem: "com.local.WeComLoginHelper", category: "ConfirmPage").notice("\(line, privacy: .public)")
        }
        if let summary = confirmTimingSummary {
            Logger(subsystem: "com.local.WeComLoginHelper", category: "ConfirmPage").notice("\(summary, privacy: .public)")
        }
    }

    public func pressConfirmButton(windowID: String) -> Bool {
        guard takeoverReason() == nil else { return false }
        guard isChatHeaderMatching(options.targetChat) else {
            markUserTakeover(.chatSwitched)
            return false
        }
        guard let entry = windowMap[windowID], let loginBtn = entry.loginButton else { return false }
        guard takeoverReason() == nil else { return false }
        return AXHelper.performPress(loginBtn) == .success
    }

    public func waitForConfirmCompletion(windowID: String) -> ConfirmCompletionResult {
        guard var entry = windowMap[windowID] else { return .timedOut }
        let win = entry.window
        usleep(50_000)

        let started = ProcessInfo.processInfo.systemUptime
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            if takeoverReason() != nil { return .timedOut }
            if mainWin != nil, !isChatHeaderMatching(options.targetChat) {
                markUserTakeover(.chatSwitched)
                return .timedOut
            }
            var role: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(win, kAXRoleAttribute as CFString, &role)
            if WeComDriver.windowWasDestroyed(status) { return .completed }
            guard status == .success else {
                let interval: TimeInterval = ProcessInfo.processInfo.systemUptime - started < 0.8 ? 0.08 : 0.15
                Thread.sleep(forTimeInterval: interval)
                continue
            }
            var cachedWeb = entry.webArea
            var lookupDur: Duration = .zero
            var walkDur: Duration = .zero
            let readResult = WeComDriver.readWithCachedWebArea(
                cached: &cachedWeb,
                validateOwnership: { web in
                    WeComDriver.isOwnedByMainWindow(web, mainWin: win)
                },
                readSnapshot: { web in
                    let t0 = ContinuousClock.now
                    defer { walkDur += t0.duration(to: .now) }
                    return WeComDriver.readConfirmWebSnapshot(from: web, policy: options.confirmPagePolicy)
                },
                findWebArea: {
                    let t0 = ContinuousClock.now
                    defer { lookupDur += t0.duration(to: .now) }
                    return WeComDriver.findConfirmWebArea(in: win)
                }
            )
            confirmStats.webAreaLookupDuration += lookupDur
            confirmStats.webContentWalkDuration += walkDur
            confirmStats.waitEnded = .now
            guard let result = readResult else {
                entry.webArea = nil
                windowMap[windowID] = entry
                let interval: TimeInterval = ProcessInfo.processInfo.systemUptime - started < 0.8 ? 0.08 : 0.15
                Thread.sleep(forTimeInterval: interval)
                continue
            }
            switch result.outcome {
            case .cacheHit: confirmStats.cacheHits += 1
            case .cacheMiss: confirmStats.cacheMisses += 1
            case .cacheInvalidated: confirmStats.cacheInvalidations += 1
            }
            entry.webArea = result.webArea
            windowMap[windowID] = entry

            let info = result.snapshot
            if case .errorPage(let msg) = info.verdict {
                return .failed(msg)
            }
            if info.snapshot.staticTexts.contains(where: { text in
                ConfirmPageParser.errorKeywords.contains(where: { text.contains($0) })
            }) {
                return .failed("页面显示错误")
            }
            if WeComDriver.hasConfirmationReceipt(info.snapshot, trustedHosts: options.trustedConfirmHosts) {
                return .completed
            }
            let interval: TimeInterval = ProcessInfo.processInfo.systemUptime - started < 0.8 ? 0.08 : 0.15
            Thread.sleep(forTimeInterval: interval)
        }
        return .timedOut
    }

    public func closeConfirmWindow(windowID: String) -> Bool {
        guard takeoverReason() == nil else { return false }
        guard isChatHeaderMatching(options.targetChat) else {
            markUserTakeover(.chatSwitched)
            return false
        }
        guard let entry = windowMap[windowID], let closeBtn = entry.closeButton else { return false }
        guard takeoverReason() == nil else { return false }
        return AXHelper.performPress(closeBtn) == .success
    }

    public func revealForManualConfirm() {
        guard takeoverReason() == nil else { return }
        if stealthGuard?.isHidingEnabled == true {
            stealthGuard?.temporarilyUnhideForSend()
        }
        _ = stopStealth()
    }

    public func takeoverReason() -> UserTakeoverReason? {
        localTakeoverReason ?? stealthGuard?.userTakeoverReason
    }

    public func markUserTakeover(_ reason: UserTakeoverReason) {
        guard reason.invalidatesTarget else { return }
        if localTakeoverReason == nil {
            localTakeoverReason = reason
        }
        stealthGuard?.markUserTakeover(reason)
    }

    public func stopStealth() -> StealthReport? {
        if didStopStealth {
            return lastStealthReport
        }
        didStopStealth = true
        let tookOver = (takeoverReason() != nil)
        let hideEnabled = stealthGuard?.isHidingEnabled == true
        defer { stealthGuard = nil }

        if tookOver {
            previouslyMinimized = nil
            convScrollBar = nil
            previousScrollValue = nil
            let report = stealthGuard?.stop()
            lastStealthReport = report
            return report
        }

        restoreScrollIfNeeded()
        if let window = previouslyMinimized {
            previouslyMinimized = nil
            if WeComDriver.shouldReMinimizeOnStop(
                wasPreviouslyMinimized: true,
                hideEnabled: hideEnabled,
                keepHiddenAfter: options.keepWeComHiddenAfter
            ), !AXHelper.boolAttribute(window, kAXMinimizedAttribute) {
                _ = AXHelper.setAttribute(kAXMinimizedAttribute, value: kCFBooleanTrue, on: window)
            }
        }
        let report = stealthGuard?.stop()
        lastStealthReport = report
        return report
    }

    public func sleepInterval(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func logFocusDiagnostics(stage: String, area: AXUIElement) {
        let app = WeComDriver.axApp(for: pid)
        let mainAttr = AXHelper.attribute(app, kAXMainWindowAttribute)
        let focusedWinAttr = AXHelper.attribute(app, kAXFocusedWindowAttribute)
        let editorWinAttr = AXHelper.attribute(area, kAXWindowAttribute)
        let focusedUIAttr = AXHelper.attribute(app, kAXFocusedUIElementAttribute)
        let axHidden = AXHelper.attribute(app, kAXHiddenAttribute) as? Bool
        let weComFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid

        let line = FocusDiagnostics.format(
            stage: stage,
            mainWindowPresent: mainWin != nil,
            mainMatches: mainWin.map { win in mainAttr.map { CFEqual($0, win) } == true } ?? false,
            focusedWindowNil: focusedWinAttr == nil,
            focusedWindowMatches: mainWin.map { win in focusedWinAttr.map { CFEqual($0, win) } == true } ?? false,
            editorOwnedByMain: mainWin.map { win in editorWinAttr.map { CFEqual($0, win) } == true } ?? false,
            focusedElementNil: focusedUIAttr == nil,
            editorFocused: focusedUIAttr.map { CFEqual($0, area) } == true,
            axHidden: axHidden,
            weComFront: weComFront
        )
        Logger(subsystem: "com.local.WeComLoginHelper", category: "FocusDiag").notice("\(line, privacy: .public)")
    }

    private func logSwitchChatDiagnostics(
        outcome: SwitchChatOutcome,
        targetName: String,
        row: AXUIElement?,
        table: AXUIElement?
    ) {
        let app = WeComDriver.axApp(for: pid)
        let selectedRows = table.flatMap { AXHelper.attribute($0, kAXSelectedRowsAttribute) as? [AXUIElement] } ?? []
        let rowSelected = row.flatMap { AXHelper.attribute($0, kAXSelectedAttribute) as? Bool }
        let selectedTarget = row.map { target in selectedRows.contains { CFEqual($0, target) } } ?? false
        let headerMatched = outcome.succeeded ? true : isChatHeaderMatching(targetName)
        let headerCount = mainWin.map { WeComDriver.countChatHeaderTexts(in: $0) } ?? 0
        let windowCount = WeComDriver.listWindows(for: pid).count
        let mainAttr = AXHelper.attribute(app, kAXMainWindowAttribute)
        let focusedWinAttr = AXHelper.attribute(app, kAXFocusedWindowAttribute)
        let mainMatches = mainWin.map { win in mainAttr.map { CFEqual($0, win) } == true } ?? false
        let focusedMatches = mainWin.map { win in focusedWinAttr.map { CFEqual($0, win) } == true } ?? false
        let axHidden = AXHelper.attribute(app, kAXHiddenAttribute) as? Bool
        let weComFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid

        let line = SwitchChatDiagnostics.format(
            outcome: outcome.outcome,
            attempts: outcome.attempts,
            fallback: outcome.fallback,
            rowSelectError: outcome.lastErrors.rowSelectError,
            tableSelectError: outcome.lastErrors.tableSelectError,
            pressError: outcome.lastErrors.pressError,
            rowSelected: rowSelected,
            selectedCount: selectedRows.count,
            selectedTarget: selectedTarget,
            headerMatched: headerMatched,
            headerCount: headerCount,
            windowCount: windowCount,
            mainMatches: mainMatches,
            focusedMatches: focusedMatches,
            axHidden: axHidden,
            weComFront: weComFront,
            takeover: takeoverReason() != nil
        )
        Logger(subsystem: "com.local.WeComLoginHelper", category: "SwitchChatDiag").notice("\(line, privacy: .public)")
    }
}

package enum SwitchChatFallback: String, Equatable {
    case none
    case retrySelect
    case pressRow
    case relocateAndSelect
}

package struct SwitchChatAttemptResult: Equatable {
    package let rowSelectError: Int32?
    package let tableSelectError: Int32?
    package let pressError: Int32?

    package init(
        rowSelectError: Int32? = nil,
        tableSelectError: Int32? = nil,
        pressError: Int32? = nil
    ) {
        self.rowSelectError = rowSelectError
        self.tableSelectError = tableSelectError
        self.pressError = pressError
    }
}

package struct SwitchChatOutcome: Equatable {
    package let succeeded: Bool
    package let outcome: String
    package let attempts: Int
    package let fallback: SwitchChatFallback
    package let lastErrors: SwitchChatAttemptResult

    package init(
        succeeded: Bool,
        outcome: String,
        attempts: Int,
        fallback: SwitchChatFallback,
        lastErrors: SwitchChatAttemptResult
    ) {
        self.succeeded = succeeded
        self.outcome = outcome
        self.attempts = attempts
        self.fallback = fallback
        self.lastErrors = lastErrors
    }
}

package enum SwitchChatDiagnostics {
    package static func format(
        outcome: String,
        attempts: Int,
        fallback: SwitchChatFallback,
        rowSelectError: Int32?,
        tableSelectError: Int32?,
        pressError: Int32?,
        rowSelected: Bool?,
        selectedCount: Int,
        selectedTarget: Bool,
        headerMatched: Bool,
        headerCount: Int,
        windowCount: Int,
        mainMatches: Bool,
        focusedMatches: Bool,
        axHidden: Bool?,
        weComFront: Bool,
        takeover: Bool
    ) -> String {
        let rowErr = rowSelectError.map(String.init) ?? "none"
        let tableErr = tableSelectError.map(String.init) ?? "none"
        let press = pressError.map(String.init) ?? "none"
        let rowSel = rowSelected.map(String.init) ?? "unknown"
        let hidden = axHidden.map(String.init) ?? "unknown"
        return "outcome=\(outcome) attempts=\(attempts) fallback=\(fallback.rawValue) rowSelErr=\(rowErr) tableSelErr=\(tableErr) pressErr=\(press) rowSelected=\(rowSel) selectedCount=\(selectedCount) selectedTarget=\(selectedTarget) headerMatched=\(headerMatched) headerCount=\(headerCount) winCount=\(windowCount) mainMatch=\(mainMatches) focusedMatch=\(focusedMatches) axHidden=\(hidden) weComFront=\(weComFront) takeover=\(takeover)"
    }
}

package enum FocusDiagnostics {
    package static func format(
        stage: String,
        mainWindowPresent: Bool,
        mainMatches: Bool,
        focusedWindowNil: Bool,
        focusedWindowMatches: Bool,
        editorOwnedByMain: Bool,
        focusedElementNil: Bool,
        editorFocused: Bool,
        axHidden: Bool?,
        weComFront: Bool
    ) -> String {
        let hidden = axHidden.map(String.init) ?? "unknown"
        return "stage=\(stage) mainPresent=\(mainWindowPresent) mainMatch=\(mainMatches) focusedWinNil=\(focusedWindowNil) focusedWinMatch=\(focusedWindowMatches) editorInMain=\(editorOwnedByMain) focusedUINil=\(focusedElementNil) editorFocused=\(editorFocused) axHidden=\(hidden) weComFront=\(weComFront)"
    }
}

public enum WeComDriver {
    package static func shouldReMinimizeOnStop(
        wasPreviouslyMinimized: Bool,
        hideEnabled: Bool,
        keepHiddenAfter: Bool
    ) -> Bool {
        wasPreviouslyMinimized && hideEnabled && !keepHiddenAfter
    }

    static func isMainAndFocused(_ window: AXUIElement, in app: AXUIElement) -> Bool {
        AXHelper.attribute(app, kAXMainWindowAttribute).map { CFEqual($0, window) } == true &&
        AXHelper.attribute(app, kAXFocusedWindowAttribute).map { CFEqual($0, window) } == true
    }

    // AX can acknowledge focus requests even when no window is accepting keyboard events.
    package static func establishInputFocus(
        windowReady: () -> Bool, selectMain: () -> Void,
        editorReady: () -> Bool, selectEditor: () -> Void, timeout: TimeInterval = 0.3,
        shouldAbort: () -> Bool = { false }
    ) -> Bool {
        if shouldAbort() { return false }
        // Fullscreen space switches can silently drop the first request; retry once, never more.
        if !windowReady() {
            for attempt in 0...1 {
                if shouldAbort() { return false }
                selectMain()
                if shouldAbort() { return false }
                if waitUntil(timeout: timeout, interval: 0.015, condition: { shouldAbort() || windowReady() }) {
                    if shouldAbort() { return false }
                    break
                }
                if attempt == 1 { return false }
            }
        }
        if !editorReady() {
            for attempt in 0...1 {
                if shouldAbort() { return false }
                // Never refocus the editor after the target window changed underneath us.
                guard windowReady() else { return false }
                selectEditor()
                if shouldAbort() { return false }
                if waitUntil(timeout: timeout, interval: 0.015, condition: { shouldAbort() || editorReady() }) {
                    if shouldAbort() { return false }
                    break
                }
                if attempt == 1 { return false }
            }
        }
        return !shouldAbort() && windowReady() && editorReady()
    }

    public static func findMainWindow() throws -> (pid: pid_t, window: AXUIElement) {
        let windows = WeComInspector.listWindows()
        guard let main = windows.first(where: { !$0.isMinimized && $0.title == "企业微信" }) else {
            throw WeComDriverError.mainWindowNotFound
        }
        return (main.pid, main.element)
    }

    package enum WebAreaCacheOutcome: Equatable {
        case cacheHit
        case cacheMiss
        case cacheInvalidated
    }

    package static func readWithCachedWebArea<WebArea, Snapshot>(
        cached: inout WebArea?,
        validateOwnership: (WebArea) -> Bool,
        readSnapshot: (WebArea) -> Snapshot?,
        findWebArea: () -> WebArea?
    ) -> (webArea: WebArea, snapshot: Snapshot, outcome: WebAreaCacheOutcome)? {
        var invalidated = false
        if let existing = cached {
            if validateOwnership(existing), let snapshot = readSnapshot(existing) {
                return (existing, snapshot, .cacheHit)
            }
            cached = nil
            invalidated = true
        }
        guard let found = findWebArea(), let snapshot = readSnapshot(found) else {
            return nil
        }
        cached = found
        return (found, snapshot, invalidated ? .cacheInvalidated : .cacheMiss)
    }

    static func findConfirmWebArea(in window: AXUIElement) -> AXUIElement? {
        var webArea: AXUIElement?
        var scrollAreas: [AXUIElement] = []
        AXHelper.walk(window, maxDepth: 18, maxNodes: 800) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == "AXWebArea" {
                webArea = el
                return false
            }
            if role == kAXScrollAreaRole { scrollAreas.append(el) }
            return true
        }
        // WebKit can expose the document through AXContents before AXChildren is populated.
        if webArea == nil {
            for scroll in scrollAreas.prefix(8) {
                let contents = AXHelper.attribute(scroll, kAXContentsAttribute) as? [AXUIElement] ?? []
                for item in contents where AXHelper.stringAttribute(item, kAXRoleAttribute) == "AXWebArea" {
                    guard let owner = AXHelper.attribute(item, kAXWindowAttribute), CFEqual(owner, window) else { continue }
                    if let webArea, !CFEqual(webArea, item) { return nil }
                    webArea = item
                }
            }
        }
        return webArea
    }

    static func findCloseButton(in window: AXUIElement) -> AXUIElement? {
        AXHelper.attribute(window, kAXCloseButtonAttribute)
            .flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    static func readConfirmWebSnapshot(
        from web: AXUIElement,
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) -> (verdict: ConfirmPageVerdict, loginButton: AXUIElement?, snapshot: ConfirmPageSnapshot)? {
        var urlRef: CFTypeRef?
        let urlStatus = AXUIElementCopyAttributeValue(web, "AXURL" as CFString, &urlRef)
        if urlStatus == .invalidUIElement || urlStatus == .cannotComplete {
            return nil
        }
        let url: String = {
            guard urlStatus == .success, let raw = urlRef else { return "" }
            if let str = raw as? String { return str }
            if let u = raw as? URL { return u.absoluteString }
            if let num = raw as? NSNumber { return num.stringValue }
            return ""
        }()
        let desc = AXHelper.stringAttribute(web, kAXDescriptionAttribute)
        var loadedRef: CFTypeRef?
        let loadedStatus = AXUIElementCopyAttributeValue(web, "AXLoaded" as CFString, &loadedRef)
        if loadedStatus == .invalidUIElement || loadedStatus == .cannotComplete {
            return nil
        }
        let isLoaded = (loadedStatus == .success) ? ((loadedRef as? Bool) ?? false) : false

        var staticTexts: [String] = []
        var buttonTitles: [String] = []
        var loginButton: AXUIElement?

        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !(!isLoaded && (trimmedURL.isEmpty || trimmedURL == "about:blank")) {
            AXHelper.walkWebContent(web, maxDepth: 16, maxNodes: 500) { el, role, val, title in
                if role == kAXStaticTextRole {
                    if !val.isEmpty { staticTexts.append(val) }
                } else if role == kAXButtonRole {
                    if !title.isEmpty { buttonTitles.append(title) }
                    if ConfirmPageParser.confirmButtonTitles.contains(title) && loginButton == nil {
                        loginButton = el
                    }
                }
            }
        }

        let snapshot = ConfirmPageSnapshot(
            url: url,
            webAreaDescription: desc,
            isLoaded: isLoaded,
            staticTexts: staticTexts,
            buttonTitles: buttonTitles
        )
        return (ConfirmPageParser.evaluate(snapshot, policy: policy), loginButton, snapshot)
    }

    public static func inspectConfirmWindow(
        _ window: AXUIElement,
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) -> (verdict: ConfirmPageVerdict, loginButton: AXUIElement?, closeButton: AXUIElement?, snapshot: ConfirmPageSnapshot)? {
        guard let web = findConfirmWebArea(in: window),
              let info = readConfirmWebSnapshot(from: web, policy: policy) else { return nil }
        return (info.verdict, info.loginButton, findCloseButton(in: window), info.snapshot)
    }

    public static func findOpenConfirmWindow(
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) -> (
        window: AXUIElement,
        verdict: ConfirmPageVerdict,
        loginButton: AXUIElement?,
        closeButton: AXUIElement?
    )? {
        for w in WeComInspector.listWindows() where !w.isMinimized && w.title != "企业微信" {
            if let info = inspectConfirmWindow(w.element, policy: policy) {
                return (w.element, info.verdict, info.loginButton, info.closeButton)
            }
        }
        return nil
    }

    public static func confirmOpenWindow(
        dryRun: Bool,
        closeAfter: Bool,
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) throws -> (systemPrompt: String, confirmed: Bool, closed: Bool, focusDiff: FocusGuardDiff) {
        let before = FocusGuard.capture()
        guard let found = findOpenConfirmWindow(policy: policy) else {
            throw WeComDriverError.confirmWindowTimeout("未检测到已打开的确认窗口")
        }

        let systemPrompt: String
        switch found.verdict {
        case .valid(let prompt):
            systemPrompt = prompt
        case .loading:
            throw WeComDriverError.confirmPageRejected("页面仍在加载中")
        case .errorPage:
            throw WeComDriverError.confirmPageRejected("确认页显示错误提示")
        case .ambiguous(let reason):
            throw WeComDriverError.confirmPageRejected(reason)
        case .unrecognized(let reason):
            throw WeComDriverError.confirmPageRejected(reason)
        }

        if dryRun {
            let after = FocusGuard.capture()
            return (systemPrompt, false, false, FocusGuard.compare(before: before, after: after))
        }

        guard let loginBtn = found.loginButton else {
            throw WeComDriverError.axActionFailed("未找到确认按钮")
        }
        let pressErr = AXHelper.performPress(loginBtn)
        guard pressErr == .success else {
            throw WeComDriverError.axActionFailed("AXPress on confirm button failed (\(pressErr.rawValue))")
        }

        usleep(150_000)
        _ = waitUntil(timeout: 2.0, interval: 0.04) {
            guard let info = inspectConfirmWindow(found.window, policy: policy) else { return true }
            return info.loginButton == nil
        }

        var closed = false
        if closeAfter, let closeBtn = found.closeButton {
            closed = AXHelper.performPress(closeBtn) == .success
        }

        let after = FocusGuard.capture()
        return (systemPrompt, true, closed, FocusGuard.compare(before: before, after: after))
    }

    public static func executeBackgroundLogin(
        url: String,
        options: LoginOptions = LoginOptions(),
        onProgress: ((String) -> Void)? = nil
    ) throws -> LoginRunReport {
        let backend = LiveWeComBackend(options: options)
        defer { backend.logFinalPageState() }
        return try WeComFlowEngine.execute(
            url: url,
            options: options,
            backend: backend,
            onTiming: { line in
                Logger(subsystem: "com.local.WeComLoginHelper", category: "LoginTiming").notice("\(line, privacy: .public)")
            },
            onProgress: onProgress
        )
    }

    public static func diagnoseMainWindowLocators(
        chatNames: [String] = ["文件传输助手"]
    ) -> String {
        do {
            let (pid, mainWin) = try findMainWindow()
            let frameStr = AXHelper.frame(of: mainWin).map {
                "(\(Int($0.origin.x)),\(Int($0.origin.y)),\(Int($0.width))x\(Int($0.height)))"
            } ?? "nil"
            let tables = collectTables(in: mainWin)
            var lines: [String] = [
                "MainWindow: found pid=\(pid) frame=\(frameStr)",
                "Collected AXTables: \(tables.count)"
            ]

            var matchedConvTable: AXUIElement?
            for name in chatNames {
                let res = findConversationRows(in: mainWin, named: name)
                matchedConvTable = matchedConvTable ?? res.table
                lines.append("  Chat \"\(name)\": matches=\(res.rows.count)")
            }

            if let inputArea = findComposeInputArea(in: mainWin) {
                let fStr = AXHelper.frame(of: inputArea).map {
                    "(\(Int($0.origin.x)),\(Int($0.origin.y)),\(Int($0.width))x\(Int($0.height)))"
                } ?? "nil"
                lines.append("Compose AXTextArea: FOUND frame=\(fStr)")
            } else {
                lines.append("Compose AXTextArea: NOT FOUND (menu mode or hidden)")
            }

            if let msgTable = findMessageTable(in: mainWin, excludingConvTable: matchedConvTable) {
                let rows = (AXHelper.attribute(msgTable, kAXRowsAttribute) as? [AXUIElement]) ?? []
                let fStr = AXHelper.frame(of: msgTable).map {
                    "(\(Int($0.origin.x)),\(Int($0.origin.y)),\(Int($0.width))x\(Int($0.height)))"
                } ?? "nil"
                lines.append("Message AXTable: FOUND rows=\(rows.count) frame=\(fStr)")
            } else {
                lines.append("Message AXTable: NOT FOUND")
            }

            return lines.joined(separator: "\n")
        } catch {
            return "MainWindow diagnose failed: \(error.localizedDescription)"
        }
    }

    public static func testLocateChat(named chatName: String) -> String {
        let trimmed = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "⚠️ 请输入有效的会话名称。"
        }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: WeComInspector.weComBundleID).isEmpty else {
            return "⚠️ 企业微信未运行，请先启动企业微信。"
        }
        let windows = WeComInspector.listWindows()
        guard let mainWin = windows.first(where: { !$0.isMinimized && $0.title == "企业微信" && $0.childCount > 3 })?.element else {
            if windows.contains(where: { $0.title == "企业微信" && $0.isMinimized }) {
                return "⚠️ 企业微信主窗口当前已最小化（实际登录时会自动恢复）。"
            }
            return "⚠️ 企业微信主窗口当前未打开（实际登录时会自动拉起）。"
        }
        let res = findConversationRows(in: mainWin, named: trimmed)
        if res.rows.count == 1 {
            return "✅ 已在企微会话列表中唯一找到「\(trimmed)」"
        } else if res.rows.count > 1 {
            return "⚠️ 会话列表中存在 \(res.rows.count) 个「\(trimmed)」，存在歧义"
        }
        return "⚠️ 未找到「\(trimmed)」，请确认它出现在企微最近聊天列表中。"
    }

    // MARK: - Internal AX Helpers

    static func collectTables(in root: AXUIElement) -> [AXUIElement] {
        var tables: [AXUIElement] = []
        AXHelper.walkControl(root, maxDepth: 10, maxNodes: 2000) { el in
            if AXHelper.stringAttribute(el, kAXRoleAttribute) == kAXTableRole {
                tables.append(el)
                return .skipChildren
            }
            return .descend
        }
        return tables
    }

    package static func pickConversationTableIndex(winFrame: CGRect, tableFrames: [CGRect?]) -> Int? {
        let candidates = tableFrames.enumerated().compactMap { idx, frame -> (index: Int, minX: CGFloat)? in
            guard let f = frame else { return nil }
            let dx = f.minX - winFrame.minX
            guard f.width >= 180, f.width <= 380, dx >= 40, dx <= 300 else {
                return nil
            }
            return (idx, f.minX)
        }
        if let leftmost = candidates.min(by: { $0.minX < $1.minX }) {
            return leftmost.index
        }
        return tableFrames.isEmpty ? nil : 0
    }

    static func verticalScrollBar(for table: AXUIElement) -> (bar: AXUIElement, value: Double)? {
        guard let parentRef = AXHelper.attribute(table, kAXParentAttribute),
              CFGetTypeID(parentRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let scrollArea = parentRef as! AXUIElement
        guard let barRef = AXHelper.attribute(scrollArea, kAXVerticalScrollBarAttribute),
              CFGetTypeID(barRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let bar = barRef as! AXUIElement
        let rawVal = AXHelper.attribute(bar, kAXValueAttribute)
        let value = (rawVal as? NSNumber)?.doubleValue ?? 0.0
        return (bar, value)
    }

    package static func afterScroll<Result>(atTop: () -> Bool, stop: () -> Bool, scan: () -> Result) -> Result? {
        // Poll only the scroll bar. A full list scan can outlast the entire settling interval.
        var wasAtTop = false
        _ = waitUntil(timeout: 0.35, interval: 0.06) {
            if stop() { return true }
            let nowAtTop = atTop()
            defer { wasAtTop = nowAtTop }
            return nowAtTop && wasAtTop
        }
        return stop() ? nil : scan()
    }

    package final class ConversationLookupCache: @unchecked Sendable {
        package struct Entry: Equatable {
            package let pid: pid_t
            package let chatName: String
            package let totalRowCount: Int
            package var matchedIndex: Int
            package let fullVerifiedAt: ContinuousClock.Instant
        }

        private let lock = NSLock()
        private let ttl: Duration
        private var entry: Entry?

        package init(ttl: Duration = .seconds(600)) {
            self.ttl = ttl
        }

        package func hint(
            for pid: pid_t,
            chatName: String,
            totalRowCount: Int,
            now: ContinuousClock.Instant = .now
        ) -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry,
                  entry.pid == pid,
                  entry.chatName == chatName,
                  entry.totalRowCount == totalRowCount,
                  now - entry.fullVerifiedAt <= ttl else {
                return nil
            }
            return entry.matchedIndex
        }

        package func recordFullVerification(
            pid: pid_t,
            chatName: String,
            totalRowCount: Int,
            matchedIndex: Int,
            now: ContinuousClock.Instant = .now
        ) {
            guard pid != 0 else { return }
            lock.lock()
            entry = Entry(
                pid: pid,
                chatName: chatName,
                totalRowCount: totalRowCount,
                matchedIndex: matchedIndex,
                fullVerifiedAt: now
            )
            lock.unlock()
        }

        package func updateMatchedIndex(
            pid: pid_t,
            chatName: String,
            totalRowCount: Int,
            matchedIndex: Int
        ) {
            lock.lock()
            if var current = entry,
               current.pid == pid,
               current.chatName == chatName,
               current.totalRowCount == totalRowCount {
                current.matchedIndex = matchedIndex
                entry = current
            }
            lock.unlock()
        }

        package func invalidate(pid: pid_t? = nil) {
            lock.lock()
            if let pid {
                if entry?.pid == pid { entry = nil }
            } else {
                entry = nil
            }
            lock.unlock()
        }
    }

    package static let conversationLookupCache = ConversationLookupCache()

    package static func fastCandidateIndices(
        totalRows: Int,
        hintIndex: Int,
        headCount: Int = 16,
        windowRadius: Int = 3
    ) -> [Int] {
        guard totalRows > 0 else { return [] }
        var indices = Set<Int>()
        for i in 0..<min(headCount, totalRows) {
            indices.insert(i)
        }
        if hintIndex >= 0 && hintIndex < totalRows {
            let low = max(0, hintIndex - windowRadius)
            let high = min(totalRows - 1, hintIndex + windowRadius)
            for i in low...high {
                indices.insert(i)
            }
        }
        return indices.sorted()
    }

    static func findConversationRows(
        in mainWin: AXUIElement,
        named chatName: String,
        pid: pid_t = 0,
        allowCache: Bool = false,
        scrollStart: ContinuousClock.Instant? = nil
    ) -> (table: AXUIElement?, rows: [AXUIElement]) {
        let start = ContinuousClock.now
        guard let winFrame = AXHelper.frame(of: mainWin) else { return (nil, []) }
        let tables = collectTables(in: mainWin)
        let tableFrames = tables.map { AXHelper.frame(of: $0) }
        guard let tableIdx = pickConversationTableIndex(winFrame: winFrame, tableFrames: tableFrames) else {
            return (nil, [])
        }
        let table = tables[tableIdx]

        let tableReady = ContinuousClock.now
        let rows = (AXHelper.attribute(table, kAXRowsAttribute) as? [AXUIElement]) ?? []
        let scanStart = ContinuousClock.now
        func ms(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }

        if allowCache, pid != 0, scrollStart == nil,
           let hintIndex = conversationLookupCache.hint(for: pid, chatName: chatName, totalRowCount: rows.count) {
            let candidates = fastCandidateIndices(totalRows: rows.count, hintIndex: hintIndex)
            var matchedRows: [AXUIElement] = []
            var matchedIndex: Int?
            var fullChecks = 0
            var slowest = Duration.zero
            for idx in candidates {
                let row = rows[idx]
                let rowStart = ContinuousClock.now
                let matches = matchesConversation(chatName, title: standardConversationTitle(row)) {
                    fullChecks += 1
                    return rowMatchesPrimaryTitle(row, named: chatName)
                }
                if matches {
                    matchedRows.append(row)
                    matchedIndex = idx
                }
                slowest = max(slowest, rowStart.duration(to: .now))
            }
            if matchedRows.count > 1 {
                conversationLookupCache.invalidate(pid: pid)
                let line = "afterScroll=false cached=true scanned=\(candidates.count) rows=\(rows.count) " +
                    "fullChecks=\(fullChecks) matches=\(matchedRows.count) " +
                    "tableMs=\(ms(start.duration(to: tableReady))) rowsMs=\(ms(tableReady.duration(to: scanStart))) " +
                    "scanMs=\(ms(scanStart.duration(to: .now))) maxRowMs=\(ms(slowest))"
                Logger(subsystem: "com.local.WeComLoginHelper", category: "ChatLookup").notice("\(line, privacy: .public)")
                return (table, matchedRows)
            }
            if matchedRows.count == 1, let hitIdx = matchedIndex {
                conversationLookupCache.updateMatchedIndex(pid: pid, chatName: chatName, totalRowCount: rows.count, matchedIndex: hitIdx)
                let line = "afterScroll=false cached=true scanned=\(candidates.count) rows=\(rows.count) " +
                    "fullChecks=\(fullChecks) matches=1 " +
                    "tableMs=\(ms(start.duration(to: tableReady))) rowsMs=\(ms(tableReady.duration(to: scanStart))) " +
                    "scanMs=\(ms(scanStart.duration(to: .now))) maxRowMs=\(ms(slowest))"
                Logger(subsystem: "com.local.WeComLoginHelper", category: "ChatLookup").notice("\(line, privacy: .public)")
                return (table, matchedRows)
            }
            // Missed on fast path: invalidate and fall back to full scan below.
            conversationLookupCache.invalidate(pid: pid)
        }

        var matchedRows: [AXUIElement] = []
        var matchedIndex: Int?
        var fullChecks = 0
        var slowest = Duration.zero
        for (idx, row) in rows.enumerated() {
            let rowStart = ContinuousClock.now
            let matches = matchesConversation(chatName, title: standardConversationTitle(row)) {
                fullChecks += 1
                return rowMatchesPrimaryTitle(row, named: chatName)
            }
            if matches {
                matchedRows.append(row)
                matchedIndex = idx
            }
            slowest = max(slowest, rowStart.duration(to: .now))
        }
        if pid != 0 {
            if matchedRows.count == 1, let hitIdx = matchedIndex {
                conversationLookupCache.recordFullVerification(
                    pid: pid,
                    chatName: chatName,
                    totalRowCount: rows.count,
                    matchedIndex: hitIdx
                )
            } else {
                conversationLookupCache.invalidate(pid: pid)
            }
        }
        let line = "afterScroll=\(scrollStart != nil) cached=false scrollMs=\(ms((scrollStart ?? start).duration(to: start))) " +
            "rows=\(rows.count) fullChecks=\(fullChecks) matches=\(matchedRows.count) " +
            "tableMs=\(ms(start.duration(to: tableReady))) rowsMs=\(ms(tableReady.duration(to: scanStart))) " +
            "scanMs=\(ms(scanStart.duration(to: .now))) maxRowMs=\(ms(slowest))"
        Logger(subsystem: "com.local.WeComLoginHelper", category: "ChatLookup").notice("\(line, privacy: .public)")
        return (table, matchedRows)
    }

    package static func nearbyRestoreIndices(
        totalRows: Int,
        anchorIndex: Int?,
        before: Int = 2,
        after: Int = 6
    ) -> [Int] {
        guard totalRows > 0 else { return [] }
        guard let anchor = anchorIndex, anchor >= 0 else {
            return Array(0..<min(16, totalRows))
        }
        let clampedAnchor = min(anchor, totalRows - 1)
        let low = max(0, clampedAnchor - before)
        let high = min(totalRows - 1, clampedAnchor + after)
        return Array(low...high)
    }

    // WeCom 5.0.16 standard Mac row, measured relative to its cell, including offscreen rows.
    // Other layouts and candidates use the full topmost-text check.
    package static func isStandardTitle(cell: CGRect, childCount: Int, title: CGRect) -> Bool {
        (5...7).contains(childCount) && cell.height == 64 && title.height == 20 && title.width > 0 &&
            title.minX - cell.minX == 69 && title.minY - cell.minY == 12
    }

    fileprivate static func standardConversationTitle(_ row: AXUIElement) -> String? {
        let cells = AXHelper.children(of: row)
        guard cells.count == 1,
              let (cell, raw) = AXHelper.framedAttribute(cells[0], role: kAXCellRole, attribute: kAXChildrenAttribute),
              let children = raw as? [AXUIElement], children.count >= 2,
              let (title, text) = AXHelper.framedAttribute(children[1], role: kAXStaticTextRole, attribute: kAXValueAttribute),
              isStandardTitle(cell: cell, childCount: children.count, title: title) else { return nil }
        return text as? String
    }

    fileprivate static func primaryTitle(of row: AXUIElement) -> String? {
        if let fast = standardConversationTitle(row), !fast.isEmpty {
            return fast
        }
        var texts: [(String, AXUIElement)] = []
        AXHelper.walkRow(row, maxDepth: 4, maxNodes: 25, role: kAXStaticTextRole, attribute: kAXValueAttribute) { el, text in
            if !text.isEmpty { texts.append((text, el)) }
        }
        guard !texts.isEmpty else { return nil }
        let positioned = texts.compactMap { item -> (String, CGFloat)? in
            guard let y = AXHelper.frame(of: item.1)?.minY else { return nil }
            return (item.0, y)
        }
        return positioned.min(by: { $0.1 < $1.1 })?.0 ?? texts.first?.0
    }

    package static func matchesConversation(_ name: String, title: String?, verify: () -> Bool) -> Bool {
        if let title, !title.isEmpty, title != name { return false }
        return verify()
    }

    fileprivate static func rowMatchesPrimaryTitle(_ row: AXUIElement, named chatName: String) -> Bool {
        var texts: [(String, AXUIElement)] = []
        AXHelper.walkRow(row, maxDepth: 4, maxNodes: 25, role: kAXStaticTextRole, attribute: kAXValueAttribute) { el, text in
            if !text.isEmpty { texts.append((text, el)) }
        }
        return primaryTitleMatches(chatName, texts: texts, minY: { AXHelper.frame(of: $0)?.minY })
    }

    static func isSelectedConversationRowMatching(_ chatName: String, in table: AXUIElement?) -> Bool {
        guard let table,
              let selected = AXHelper.attribute(table, kAXSelectedRowsAttribute) as? [AXUIElement],
              selected.count == 1 else { return false }
        return rowMatchesPrimaryTitle(selected[0], named: chatName)
    }

    package static func primaryTitleMatches<Element>(
        _ name: String, texts: [(String, Element)], minY: (Element) -> CGFloat?
    ) -> Bool {
        // Only candidate rows need screen coordinates. A preview alone must never select a chat.
        guard texts.contains(where: { $0.0 == name }) else { return false }
        let positioned = texts.compactMap { item -> (String, CGFloat)? in
            guard let y = minY(item.1) else { return nil }
            return (item.0, y)
        }
        if let top = positioned.min(by: { $0.1 < $1.1 }) {
            return top.0 == name
        }
        return texts.first?.0 == name
    }

    package static func switchChatWithRetry(
        initialTimeout: TimeInterval = 0.60,
        retryTimeout: TimeInterval = 0.90,
        pollInterval: TimeInterval = 0.06,
        shouldAbort: () -> Bool,
        headerReady: () -> Bool,
        rowStillValid: () -> Bool,
        selectInitial: () -> SwitchChatAttemptResult,
        selectFallback: (_ needsRelocate: Bool) -> (fallback: SwitchChatFallback, result: SwitchChatAttemptResult)?
    ) -> SwitchChatOutcome {
        if shouldAbort() {
            return SwitchChatOutcome(
                succeeded: false,
                outcome: "takeover",
                attempts: 0,
                fallback: .none,
                lastErrors: SwitchChatAttemptResult()
            )
        }

        let firstResult = selectInitial()
        _ = waitUntil(timeout: initialTimeout, interval: pollInterval) {
            shouldAbort() || headerReady()
        }
        if shouldAbort() {
            return SwitchChatOutcome(
                succeeded: false,
                outcome: "takeover",
                attempts: 1,
                fallback: .none,
                lastErrors: firstResult
            )
        }
        if headerReady() {
            return SwitchChatOutcome(
                succeeded: true,
                outcome: "ok",
                attempts: 1,
                fallback: .none,
                lastErrors: firstResult
            )
        }

        let needsRelocate = firstResult.rowSelectError == AXError.invalidUIElement.rawValue || !rowStillValid()
        guard let retry = selectFallback(needsRelocate) else {
            return SwitchChatOutcome(
                succeeded: false,
                outcome: shouldAbort() ? "takeover" : "failed",
                attempts: 1,
                fallback: .none,
                lastErrors: firstResult
            )
        }

        _ = waitUntil(timeout: retryTimeout, interval: pollInterval) {
            shouldAbort() || headerReady()
        }
        if shouldAbort() {
            return SwitchChatOutcome(
                succeeded: false,
                outcome: "takeover",
                attempts: 2,
                fallback: retry.fallback,
                lastErrors: retry.result
            )
        }
        if headerReady() {
            return SwitchChatOutcome(
                succeeded: true,
                outcome: "recovered",
                attempts: 2,
                fallback: retry.fallback,
                lastErrors: retry.result
            )
        }
        return SwitchChatOutcome(
            succeeded: false,
            outcome: "failed",
            attempts: 2,
            fallback: retry.fallback,
            lastErrors: retry.result
        )
    }

    @discardableResult
    static func selectRow(_ row: AXUIElement, in table: AXUIElement) -> SwitchChatAttemptResult {
        let rowErr = AXHelper.setAttribute(kAXSelectedAttribute, value: kCFBooleanTrue, on: row)
        let tableErr = AXHelper.setAttribute(kAXSelectedRowsAttribute, value: [row] as CFArray, on: table)
        return SwitchChatAttemptResult(
            rowSelectError: rowErr.rawValue,
            tableSelectError: tableErr.rawValue,
            pressError: nil
        )
    }

    static func selectRowWithFallback(
        _ row: AXUIElement,
        in table: AXUIElement
    ) -> (fallback: SwitchChatFallback, result: SwitchChatAttemptResult) {
        _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: table)
        _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: row)
        let base = selectRow(row, in: table)
        if let pressTarget = pressableRowTarget(for: row) {
            let pressErr = AXHelper.performPress(pressTarget)
            return (
                .pressRow,
                SwitchChatAttemptResult(
                    rowSelectError: base.rowSelectError,
                    tableSelectError: base.tableSelectError,
                    pressError: pressErr.rawValue
                )
            )
        }
        return (.retrySelect, base)
    }

    private static func pressableRowTarget(for row: AXUIElement) -> AXUIElement? {
        if AXHelper.actions(of: row).contains(kAXPressAction) {
            return row
        }
        let cells = AXHelper.children(of: row)
        if cells.count == 1, AXHelper.actions(of: cells[0]).contains(kAXPressAction) {
            return cells[0]
        }
        return nil
    }

    static func countChatHeaderTexts(in mainWin: AXUIElement) -> Int {
        guard let winFrame = AXHelper.frame(of: mainWin) else { return 0 }
        var count = 0
        AXHelper.walkControl(mainWin, maxDepth: 8, maxNodes: 1000) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXTableRole { return .skipChildren }
            if role == kAXStaticTextRole,
               !AXHelper.stringAttribute(el, kAXValueAttribute).isEmpty,
               let f = AXHelper.frame(of: el),
               f.minX > winFrame.minX + 300,
               f.minY >= winFrame.minY,
               f.minY < winFrame.minY + 120 {
                count += 1
            }
            return .descend
        }
        return count
    }

    static func restoreSelection(_ rows: [AXUIElement], in table: AXUIElement) -> Bool {
        guard let first = rows.first else { return false }
        let e1 = AXHelper.setAttribute(kAXSelectedAttribute, value: kCFBooleanTrue, on: first)
        let e2 = AXHelper.setAttribute(kAXSelectedRowsAttribute, value: rows as CFArray, on: table)
        return e1 == .success || e2 == .success
    }

    static func isChatHeaderMatching(_ chatName: String, in mainWin: AXUIElement, path: inout [Int]?) -> Bool {
        guard let winFrame = AXHelper.frame(of: mainWin) else { return false }
        return AXHelper.findControl(mainWin, maxDepth: 8, maxNodes: 1000, path: &path, children: AXHelper.children(of:)) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXTableRole { return .skipChildren }
            if role == kAXStaticTextRole,
               AXHelper.stringAttribute(el, kAXValueAttribute) == chatName,
               let f = AXHelper.frame(of: el),
               f.minX > winFrame.minX + 300,
               f.minY >= winFrame.minY,
               f.minY < winFrame.minY + 120 {
                return .stop
            }
            return .descend
        } != nil
    }

    static func findComposeInputArea(in mainWin: AXUIElement) -> AXUIElement? {
        var path: [Int]?
        return findComposeInputArea(in: mainWin, path: &path)
    }

    static func findComposeInputArea(in mainWin: AXUIElement, path: inout [Int]?) -> AXUIElement? {
        AXHelper.findControl(mainWin, maxDepth: 14, maxNodes: 2000, path: &path, children: AXHelper.children(of:)) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXTableRole { return .skipChildren }
            if role == kAXTextAreaRole,
               AXHelper.isAttributeSettable(el, kAXValueAttribute) {
                return .stop
            }
            return .descend
        }
    }

    package static func composeGrace(since start: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> TimeInterval {
        guard let start else { return 0.25 }
        let remaining = now.duration(to: start + .milliseconds(250))
        return max(0, remaining / .seconds(1))
    }

    package static func waitForComposeInputArea<Element>(
        find: () -> Element?,
        grace: TimeInterval,
        interval: TimeInterval = 0.06
    ) -> Element? {
        if let immediate = find() { return immediate }
        var brief: Element?
        if grace > 0, waitUntil(timeout: grace, interval: interval, waitFirst: true, condition: {
            brief = find()
            return brief != nil
        }) {
            return brief
        }
        return nil
    }

    static func waitForComposeInputArea(in mainWin: AXUIElement, missingSince: ContinuousClock.Instant?, path: inout [Int]?) -> AXUIElement? {
        let grace = composeGrace(since: missingSince)
        return waitForComposeInputArea(find: { findComposeInputArea(in: mainWin, path: &path) }, grace: grace)
    }

    // The header can arrive before both the editor and the app-chat menu. Only retry a missing control.
    package static func waitForMenuModeToggle<Element: Equatable>(
        find: () -> MenuModeToggleMatch<Element>, stop: () -> Bool
    ) -> MenuModeToggleMatch<Element> {
        var match = find()
        if match == .notFound {
            _ = waitUntil(timeout: 0.65, interval: 0.08, waitFirst: true) {
                if stop() { return true }
                match = find()
                return match != .notFound
            }
        }
        return match
    }

    static func isOwnedByMainWindow(_ element: AXUIElement, mainWin: AXUIElement) -> Bool {
        guard let winRef = AXHelper.attribute(element, kAXWindowAttribute) else { return false }
        return CFGetTypeID(winRef) == AXUIElementGetTypeID() && CFEqual(winRef, mainWin)
    }

    static func isMenuModeToggleUsable(_ button: AXUIElement, in mainWin: AXUIElement) -> Bool {
        AXHelper.stringAttribute(button, kAXRoleAttribute) == kAXButtonRole &&
            AXHelper.boolAttribute(button, "AXEnabled") &&
            AXHelper.actions(of: button).contains(kAXPressAction) &&
            isOwnedByMainWindow(button, mainWin: mainWin) &&
            AXHelper.childCount(of: button) == 0 &&
            [kAXTitleAttribute, kAXDescriptionAttribute, "AXHelp", kAXIdentifierAttribute, kAXSubroleAttribute, kAXValueAttribute]
                .allSatisfy { AXHelper.stringAttribute(button, $0).isEmpty }
    }

    // WeCom 5.0.16 exposes no label for the 59 x 43 pt app-chat menu switch.
    // Match only the observed layout, including its scroll area and window ownership.
    private static func matchesMenuModeToggle<Element>(
        _ c: MenuModeToggleCandidate<Element>, windowFrame: CGRect, tolerance: CGFloat = 2.0
    ) -> Bool {
        let p = c.containerFrame, s = c.contentFrame, b = c.buttonFrame
        return p.width > 400 && p.height > 100 &&
            p.minX >= windowFrame.minX + 220 && p.minY >= windowFrame.minY - tolerance &&
            abs(p.maxX - windowFrame.maxX) <= tolerance && abs(p.maxY - windowFrame.maxY) <= tolerance &&
            c.containerChildRoles == ["AXSplitGroup", kAXButtonRole] &&
            c.contentChildRoles == [kAXScrollAreaRole] &&
            abs(s.minX - p.minX) <= tolerance && abs(s.maxX - p.maxX) <= tolerance &&
            abs(s.minY - p.minY) <= tolerance && abs(s.maxY - b.minY) <= tolerance && s.height > b.height &&
            abs(b.width - 59) <= tolerance && abs(b.height - 43) <= tolerance &&
            abs(b.maxX - p.maxX) <= tolerance && abs(b.maxY - p.maxY) <= tolerance &&
            c.buttonChildCount == 0 && c.buttonInMainWindow && c.buttonActions.contains(kAXPressAction) &&
            c.buttonTitle.isEmpty && c.buttonDescription.isEmpty && c.buttonHelp.isEmpty &&
            c.buttonIdentifier.isEmpty && c.buttonSubrole.isEmpty && c.buttonValue.isEmpty
    }

    package static func resolveMenuModeToggle<Element: Equatable>(
        windowFrame: CGRect, candidates: [MenuModeToggleCandidate<Element>], tolerance: CGFloat = 2.0
    ) -> MenuModeToggleMatch<Element> {
        let matched = candidates.filter { matchesMenuModeToggle($0, windowFrame: windowFrame, tolerance: tolerance) }
        if matched.isEmpty { return .notFound }
        if matched.count > 1 { return .ambiguous(matched.count) }
        return matched[0].buttonEnabled ? .found(matched[0].element) : .disabled
    }

    package static func decideMenuModeToggleAction<Element: Equatable>(
        hasExistingEditor: Bool, dryRun: Bool, hasTakeover: Bool, headerMatches: Bool,
        selectedRowMatches: Bool, toggleMatch: MenuModeToggleMatch<Element>
    ) -> MenuModeToggleDecision<Element> {
        if hasExistingEditor { return .skipExistingEditor }
        if dryRun { return .stop("预览模式未检测到可编辑输入框，未点击切换按钮") }
        if hasTakeover { return .stop("会话或输入内容已变化，未点击切换按钮") }
        if !headerMatches { return .stop("当前会话标题已变化，未点击切换按钮") }
        if !selectedRowMatches { return .stop("未唯一确认当前选中目标会话，未点击切换按钮") }
        switch toggleMatch {
        case .found(let el): return .press(el)
        case .disabled: return .stop("菜单模式切换按钮已禁用，请手动切换到输入模式后重试")
        case .ambiguous(let count): return .stop("检测到 \(count) 个候选菜单切换按钮，存在歧义，已停止")
        case .notFound: return .stop("未检测到可验证的菜单模式切换按钮，请手动切换到输入模式后重试")
        }
    }

    static func findMenuModeToggle(in mainWin: AXUIElement) -> MenuModeToggleMatch<AXUIElement> {
        guard let winFrame = AXHelper.frame(of: mainWin) else { return .notFound }
        var candidates: [MenuModeToggleCandidate<AXUIElement>] = []
        AXHelper.walkControl(mainWin, maxDepth: 14, maxNodes: 2000) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXTableRole || role == "AXWebArea" || role == kAXScrollAreaRole ||
               role == "AXOutline" || role == "AXList" || role == "AXRow" {
                return .skipChildren
            }
            guard role == "AXSplitGroup" else { return .descend }
            let children = AXHelper.children(of: el)
            guard children.count == 2 else { return .descend }
            let roles = children.map { AXHelper.stringAttribute($0, kAXRoleAttribute) }
            guard roles == ["AXSplitGroup", kAXButtonRole],
                  let pFrame = AXHelper.frame(of: el),
                  let cFrame = AXHelper.frame(of: children[0]),
                  let bFrame = AXHelper.frame(of: children[1]) else { return .descend }
            let contentRoles = AXHelper.childCount(of: children[0]) == 1
                ? AXHelper.children(of: children[0]).map { AXHelper.stringAttribute($0, kAXRoleAttribute) }
                : []
            let button = children[1]
            let candidate = MenuModeToggleCandidate(
                element: button, containerFrame: pFrame, containerChildRoles: roles,
                contentFrame: cFrame, contentChildRoles: contentRoles,
                buttonFrame: bFrame, buttonTitle: AXHelper.stringAttribute(button, kAXTitleAttribute),
                buttonDescription: AXHelper.stringAttribute(button, kAXDescriptionAttribute),
                buttonHelp: AXHelper.stringAttribute(button, "AXHelp"),
                buttonIdentifier: AXHelper.stringAttribute(button, kAXIdentifierAttribute),
                buttonSubrole: AXHelper.stringAttribute(button, kAXSubroleAttribute),
                buttonValue: AXHelper.stringAttribute(button, kAXValueAttribute),
                buttonChildCount: AXHelper.childCount(of: button),
                buttonEnabled: AXHelper.boolAttribute(button, "AXEnabled"),
                buttonActions: AXHelper.actions(of: button),
                buttonInMainWindow: isOwnedByMainWindow(button, mainWin: mainWin)
            )
            candidates.append(candidate)
            return .descend
        }
        return resolveMenuModeToggle(windowFrame: winFrame, candidates: candidates)
    }

    static func findMessageTable(
        in mainWin: AXUIElement,
        excludingConvTable convTable: AXUIElement?
    ) -> AXUIElement? {
        let tables = collectTables(in: mainWin)
        let convFrame = convTable.flatMap { AXHelper.frame(of: $0) }
        var candidates: [(table: AXUIElement, width: CGFloat)] = []

        for table in tables {
            if let conv = convTable, CFEqual(table, conv) { continue }
            guard let f = AXHelper.frame(of: table), f.width >= 300 else { continue }
            if let cf = convFrame, f.minX < cf.maxX - 20 { continue }
            candidates.append((table, f.width))
        }
        return candidates.max(by: { $0.width < $1.width })?.table
    }

    package static func recentMatches<Row, Match>(
        in rows: [Row], exceeding previousCount: Int? = nil, pollAttempt: Int? = nil, matches: (Row) -> [Match]
    ) -> [Match] {
        var found: [Match] = []
        // Before a new bubble renders, avoid walking old messages on each of the first two polls.
        // Baseline, duplicate checks and the final recheck always use the full window.
        let newestOnly = previousCount == 0 && pollAttempt.map { $0 < 2 } == true
        for row in rows.suffix(newestOnly ? 1 : 12).reversed() {
            found.insert(contentsOf: matches(row), at: 0)
            // Baseline needs all matches. After sending, keep the newest link and prove the count increased.
            if let previousCount, found.count > previousCount { break }
        }
        return found
    }

    package static func readMessageRows<Table, Row>(
        cachedTable: inout Table?,
        relocate: () -> Table?,
        fetchRows: (Table) -> [Row]?
    ) -> [Row]? {
        if let table = cachedTable, let rows = fetchRows(table) {
            return rows
        }
        cachedTable = relocate()
        guard let freshTable = cachedTable else { return nil }
        return fetchRows(freshTable)
    }

    static func matchingMessageLinks(url: String, inTable msgTable: AXUIElement, exceeding previousCount: Int? = nil,
                                     pollAttempt: Int? = nil) -> [AXUIElement] {
        let rows = (AXHelper.attribute(msgTable, kAXRowsAttribute) as? [AXUIElement]) ?? []
        return matchingMessageLinks(url: url, inRows: rows, exceeding: previousCount, pollAttempt: pollAttempt)
    }

    static func matchingMessageLinks(url: String, inRows rows: [AXUIElement], exceeding previousCount: Int? = nil,
                                     pollAttempt: Int? = nil) -> [AXUIElement] {
        return recentMatches(in: rows, exceeding: previousCount, pollAttempt: pollAttempt) { row in
            var links: [AXUIElement] = []
            AXHelper.walkRow(row, maxDepth: 6, maxNodes: 40, role: "AXLink", attribute: "AXURL") { el, value in
                if value == url { links.append(el) }
            }
            return links
        }
    }

    static func axApp(for pid: pid_t, timeout: Float = 0.8) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXHelper.setMessagingTimeout(timeout, on: app)
        return app
    }

    static func listWindows(for pid: pid_t) -> [AXUIElement] {
        return (AXHelper.attribute(axApp(for: pid), kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    package static func windowWasDestroyed(_ status: AXError) -> Bool {
        status == .invalidUIElement
    }

    package static func hasConfirmationReceipt(_ page: ConfirmPageSnapshot, trustedHosts: Set<String>) -> Bool {
        guard page.isLoaded, let url = URLComponents(string: page.url),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host,
              ConfirmPageParser.isTrustedAuthHost(host, trustedHosts: trustedHosts) else { return false }
        return page.staticTexts.contains {
            $0.contains("成功") || $0.contains("已完成") || $0.contains("已登录")
        }
    }

    package static func directWindows(for pid: pid_t) -> [AXUIElement] {
        let app = axApp(for: pid)
        var windows: [AXUIElement] = []
        for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            guard let ref = AXHelper.attribute(app, name),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else { continue }
            let win = ref as! AXUIElement
            if !windows.contains(win) { windows.append(win) }
        }
        return windows
    }

    static func findWeComMainPID() throws -> pid_t {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: WeComInspector.weComBundleID)
        guard !apps.isEmpty else {
            throw WeComDriverError.weComNotRunning
        }

        // First priority: PID that already owns a window titled "企业微信"
        for app in apps {
            let appEl = axApp(for: app.processIdentifier)
            let windows = (AXHelper.attribute(appEl, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            if windows.contains(where: { AXHelper.stringAttribute($0, kAXTitleAttribute) == "企业微信" }) {
                return app.processIdentifier
            }
        }

        // Second priority: PID that owns any window
        for app in apps {
            let appEl = axApp(for: app.processIdentifier)
            let windows = (AXHelper.attribute(appEl, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            if !windows.isEmpty {
                return app.processIdentifier
            }
        }

        // Third priority: PID that owns status bar item
        for app in apps {
            let appEl = axApp(for: app.processIdentifier)
            if let emb = AXHelper.attribute(appEl, "AXExtrasMenuBar"),
               CFGetTypeID(emb) == AXUIElementGetTypeID(),
               AXHelper.childCount(of: emb as! AXUIElement) > 0 {
                return app.processIdentifier
            }
        }

        return apps[0].processIdentifier
    }

    static func findReadyMainWindow(for pid: pid_t) -> AXUIElement? {
        let appEl = axApp(for: pid)
        let windows = (AXHelper.attribute(appEl, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if let listed = windows.first(where: { isReadyMainWindow($0) }) {
            return listed
        }
        // Fullscreen spaces can empty AXWindows while the main-window attribute still names the chat window.
        return directWindows(for: pid).first(where: isReadyMainWindow)
    }

    private static func isReadyMainWindow(_ win: AXUIElement) -> Bool {
        AXHelper.stringAttribute(win, kAXTitleAttribute) == "企业微信"
            && !AXHelper.boolAttribute(win, kAXMinimizedAttribute)
            && AXHelper.childCount(of: win) > 3
    }

    static func ensureMainWindow(
        pid: pid_t,
        stealthGuard: StealthGuard?,
        allowRecover: Bool,
        restoredWindow: AXUIElement?,
        onProgress: ((String) -> Void)?
    ) throws -> AXUIElement {
        if let restoredWindow {
            guard waitUntil(timeout: 1.5, interval: 0.06, condition: {
                isReadyMainWindow(restoredWindow)
            }) else {
                throw WeComDriverError.backgroundWindowUnavailable
            }
            return restoredWindow
        }
        if let ready = findReadyMainWindow(for: pid) {
            return ready
        }
        guard allowRecover else {
            throw WeComDriverError.mainWindowNotFound
        }

        let hideEnabled = stealthGuard?.isHidingEnabled == true
        let windows = WeComInspector.listWindows().filter { $0.pid == pid }
        if let minimizedMain = windows.first(where: { $0.title == "企业微信" && $0.isMinimized }) {
            // Hidden mode requires the separate restore-before-hide sequence.
            guard !hideEnabled else { throw WeComDriverError.backgroundWindowUnavailable }
            onProgress?("[0/6] 检测到企微主窗口已最小化，正在后台恢复...")
            _ = AXHelper.setAttribute(kAXMinimizedAttribute, value: kCFBooleanFalse, on: minimizedMain.element)
            var recovered: AXUIElement?
            if waitUntil(timeout: 1.5, interval: 0.06, condition: {
                recovered = findReadyMainWindow(for: pid)
                return recovered != nil
            }), let ready = recovered {
                return ready
            }
        }

        if hideEnabled {
            stealthGuard?.forceKeepHiddenOnStop()
        }
        onProgress?("[0/6] 检测到企微主窗口已关闭，正在尝试后台拉起...")

        runOpenBackground(hidden: true)
        var recovered: AXUIElement?
        if waitUntil(timeout: 1.5, interval: 0.06, condition: {
            recovered = findReadyMainWindow(for: pid)
            return recovered != nil
        }), let ready = recovered {
            return ready
        }

        // Reuse existing or background-launched windows only; never blindly press status items or force WeCom foreground.
        throw hideEnabled ? WeComDriverError.backgroundWindowUnavailable : WeComDriverError.mainWindowNotFound
    }

    static func runOpenBackground(hidden: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = hidden
            ? ["-g", "-j", "-b", WeComInspector.weComBundleID]
            : ["-g", "-b", WeComInspector.weComBundleID]
        try? process.run()
        process.waitUntilExit()
    }

    static func waitUntil(timeout: TimeInterval, interval: TimeInterval, waitFirst: Bool = false, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        if waitFirst {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { return false }
            Thread.sleep(forTimeInterval: min(interval, remaining))
        }
        while Date() < deadline {
            if condition() { return true }
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { break }
            Thread.sleep(forTimeInterval: min(interval, remaining))
        }
        return condition()
    }
}
