import AppKit
import ApplicationServices
import Foundation
import OSLog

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
    private var didRestore = false

    private var inputArea: AXUIElement?
    private var missingInputSince: ContinuousClock.Instant?
    private var messagePollAttempt = 0
    private var msgTable: AXUIElement?
    private var preExistingWindows: [AXUIElement] = []
    private var windowMap: [String: (window: AXUIElement, loginButton: AXUIElement?, closeButton: AXUIElement?)] = [:]

    public init(options: LoginOptions) {
        self.options = options
    }

    public func prepareMainWindow(onProgress: ((String) -> Void)?) throws {
        let resolvedPID = try WeComDriver.findWeComMainPID()
        self.pid = resolvedPID

        if !options.dryRun && options.autoConfirm && options.stealthHideWeCom {
            previouslyMinimized = WeComDriver.listWindows(for: resolvedPID).first {
                AXHelper.stringAttribute($0, kAXTitleAttribute) == "企业微信" && AXHelper.boolAttribute($0, kAXMinimizedAttribute)
            }
            let guardObj = StealthGuard(
                weComPID: resolvedPID,
                previousFrontApp: NSWorkspace.shared.frontmostApplication,
                restoreVisibilityOnStop: !options.keepWeComHiddenAfter
            )
            guardObj.start()
            self.stealthGuard = guardObj
        }

        self.mainWin = try WeComDriver.ensureMainWindow(
            pid: resolvedPID,
            stealthGuard: stealthGuard,
            allowRecover: !options.dryRun,
            onProgress: onProgress
        )
        if let stealthGuard, !stealthGuard.waitUntilOffscreen() {
            throw WeComDriverError.backgroundWindowUnavailable
        }
    }

    public func locateChat(named name: String) -> (matchCount: Int, currentHeaderMatches: Bool) {
        guard let mainWin else { return (0, false) }
        // Let the input settle during the full uniqueness scan, only for an already open chat.
        missingInputSince = nil
        if !options.dryRun, WeComDriver.isChatHeaderMatching(name, in: mainWin),
           WeComDriver.findComposeInputArea(in: mainWin) == nil {
            missingInputSince = .now
        }
        var matches = WeComDriver.findConversationRows(in: mainWin, named: name)
        let headerMatches = WeComDriver.isChatHeaderMatching(name, in: mainWin)
        if !headerMatches { missingInputSince = nil }

        if !options.dryRun,
           matches.rows.isEmpty,
           !headerMatches,
           let table = matches.table,
           let sb = WeComDriver.verticalScrollBar(for: table),
           sb.value > 0.01,
           AXHelper.isAttributeSettable(sb.bar, kAXValueAttribute) {
            convScrollBar = sb.bar
            previousScrollValue = sb.value
            _ = AXHelper.setAttribute(kAXValueAttribute, value: NSNumber(value: 0.0), on: sb.bar)
            var scrolledMatches: (table: AXUIElement?, rows: [AXUIElement]) = (table, [])
            _ = WeComDriver.waitUntil(timeout: 0.35, interval: 0.02) {
                scrolledMatches = WeComDriver.findConversationRows(in: mainWin, named: name)
                return !scrolledMatches.rows.isEmpty
            }
            if !scrolledMatches.rows.isEmpty {
                matches = scrolledMatches
            }
        }

        convTable = matches.table
        targetRows = matches.rows
        if let table = convTable {
            previousSelectedRows = (AXHelper.attribute(table, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? []
        }
        return (matches.rows.count, headerMatches)
    }

    public func selectChatAndVerifyHeader(named name: String) -> Bool {
        missingInputSince = nil
        guard let mainWin, let table = convTable, targetRows.count == 1 else { return false }
        WeComDriver.selectRow(targetRows[0], in: table)
        return WeComDriver.waitUntil(timeout: 1.5, interval: 0.02) {
            WeComDriver.isChatHeaderMatching(name, in: mainWin)
        }
    }

    public func isChatHeaderMatching(_ name: String) -> Bool {
        guard let mainWin else { return false }
        return WeComDriver.isChatHeaderMatching(name, in: mainWin)
    }

    public func restorePreviousChatIfStillOn(expectedChat: String) -> Bool {
        guard !didRestore, let mainWin, let table = convTable else {
            return false
        }
        didRestore = true
        guard WeComDriver.isChatHeaderMatching(expectedChat, in: mainWin) else {
            return false
        }
        let restoredSelection = !previousSelectedRows.isEmpty && WeComDriver.restoreSelection(previousSelectedRows, in: table)
        restoreScrollIfNeeded()
        return restoredSelection
    }

    private func restoreScrollIfNeeded() {
        if let bar = convScrollBar, let prev = previousScrollValue {
            _ = AXHelper.setAttribute(kAXValueAttribute, value: NSNumber(value: prev), on: bar)
            convScrollBar = nil
            previousScrollValue = nil
        }
    }

    public func inspectComposeBoxIfVisible() -> (text: String, hasAttachments: Bool)? {
        guard let mainWin, let area = WeComDriver.findComposeInputArea(in: mainWin) else {
            return nil
        }
        let text = AXHelper.stringAttribute(area, kAXValueAttribute)
        let hasAttachments = !AXHelper.children(of: area).isEmpty
        return (text, hasAttachments)
    }

    public func ensureComposeInputReady() throws -> (text: String, hasAttachments: Bool) {
        guard let mainWin else { throw WeComDriverError.mainWindowNotFound }
        let area = try WeComDriver.ensureComposeInputArea(in: mainWin, missingSince: missingInputSince)
        self.inputArea = area
        let text = AXHelper.stringAttribute(area, kAXValueAttribute)
        let hasAttachments = !AXHelper.children(of: area).isEmpty
        return (text, hasAttachments)
    }

    public func writeComposeTextAndVerify(_ text: String, expectedChat: String) throws {
        guard let mainWin, let area = inputArea else {
            throw WeComDriverError.inputBoxNotFound("输入框引用失效")
        }
        // The history scan may take long enough for the user to switch chats or start typing.
        guard WeComDriver.isChatHeaderMatching(expectedChat, in: mainWin) else {
            throw WeComDriverError.chatSwitchFailed(expectedChat)
        }
        guard AXHelper.hasPostEventAccess() else {
            throw WeComDriverError.axActionFailed("缺少按键投递权限，未写入链接")
        }
        let app = AXUIElementCreateApplication(pid)
        func windowReady() -> Bool {
            AXHelper.attribute(app, kAXMainWindowAttribute).map { CFEqual($0, mainWin) } == true &&
            AXHelper.attribute(app, kAXFocusedWindowAttribute).map { CFEqual($0, mainWin) } == true &&
            AXHelper.attribute(area, kAXWindowAttribute).map { CFEqual($0, mainWin) } == true
        }
        func editorReady() -> Bool {
            AXHelper.attribute(app, kAXFocusedUIElementAttribute).map { CFEqual($0, area) } == true
        }
        guard WeComDriver.establishInputFocus(
            windowReady: windowReady,
            selectMain: {
                // Same combo StealthGuard uses on background windows: mark main + focused, then raise.
                _ = AXHelper.setAttribute(kAXMainAttribute, value: kCFBooleanTrue, on: mainWin)
                _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: mainWin)
                _ = AXUIElementPerformAction(mainWin, kAXRaiseAction as CFString)
            },
            editorReady: editorReady,
            selectEditor: { _ = AXHelper.setAttribute(kAXFocusedAttribute, value: kCFBooleanTrue, on: area) }
        ) else {
            // Name the failed phase so the next field report distinguishes window vs editor focus.
            throw windowReady() ? WeComDriverError.inputFocusUnavailable : WeComDriverError.windowFocusUnavailable
        }
        if let stealthGuard, !stealthGuard.waitUntilOffscreen() {
            throw WeComDriverError.backgroundWindowUnavailable
        }
        guard WeComDriver.isChatHeaderMatching(expectedChat, in: mainWin),
              let current = WeComDriver.findComposeInputArea(in: mainWin), CFEqual(area, current) else {
            throw WeComDriverError.chatSwitchFailed(expectedChat)
        }
        guard windowReady(), editorReady() else { throw WeComDriverError.inputFocusUnavailable }
        guard let draft = AXHelper.attribute(area, kAXValueAttribute) as? String,
              draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              AXHelper.children(of: area).isEmpty else {
            throw WeComDriverError.composeBoxNotEmpty
        }
        let err = AXHelper.setValue(text, on: area)
        guard err == .success else {
            throw WeComDriverError.composeWriteFailed("AXError \(err.rawValue)")
        }
        let matched = WeComDriver.waitUntil(timeout: 0.15, interval: 0.01) {
            AXHelper.stringAttribute(area, kAXValueAttribute) == text
        }
        guard matched else {
            throw WeComDriverError.composeWriteFailed("回读内容不一致")
        }
        usleep(15_000)
        guard WeComDriver.isChatHeaderMatching(expectedChat, in: mainWin) else {
            throw WeComDriverError.chatSwitchFailed(expectedChat)
        }
        guard windowReady(), editorReady() else { throw WeComDriverError.inputFocusUnavailable }
        guard AXHelper.stringAttribute(area, kAXValueAttribute) == text else {
            throw WeComDriverError.composeWriteFailed("回车前输入内容发生变化")
        }
    }

    public func countMatchingMessageLinks(url: String) -> Int {
        guard let mainWin else { return 0 }
        if msgTable == nil {
            msgTable = WeComDriver.findMessageTable(in: mainWin, excludingConvTable: convTable)
        }
        guard let table = msgTable else { return 0 }
        return WeComDriver.matchingMessageLinks(url: url, inTable: table).count
    }

    public func postReturnOnce() -> Bool {
        messagePollAttempt = 0
        return AXHelper.postReturnKey(to: pid)
    }

    public func hasNewMatchingMessageLink(url: String, previousCount: Int) -> Bool {
        guard let table = msgTable else { return countMatchingMessageLinks(url: url) > previousCount }
        defer { messagePollAttempt += 1 }
        return WeComDriver.matchingMessageLinks(url: url, inTable: table, exceeding: previousCount,
                                                pollAttempt: messagePollAttempt).count > previousCount
    }

    public func pressNewMessageLink(url: String, previousCount: Int) throws {
        guard let mainWin else { throw WeComDriverError.mainWindowNotFound }
        if msgTable == nil {
            msgTable = WeComDriver.findMessageTable(in: mainWin, excludingConvTable: convTable)
        }
        guard let table = msgTable else {
            throw WeComDriverError.messageNotDetected
        }
        let links = WeComDriver.matchingMessageLinks(url: url, inTable: table, exceeding: previousCount)
        guard links.count > previousCount, let targetLink = links.last else {
            throw WeComDriverError.messageNotDetected
        }

        preExistingWindows = WeComDriver.listWindows(for: pid)
        let pressErr = AXHelper.performPress(targetLink)
        guard pressErr == .success else {
            throw WeComDriverError.axActionFailed("AXPress on chat link failed (\(pressErr.rawValue))")
        }
    }

    public func pollNewConfirmWindows() -> [ConfirmWindowCandidate] {
        var candidates: [ConfirmWindowCandidate] = []
        for win in WeComDriver.listWindows(for: pid) {
            if preExistingWindows.contains(where: { CFEqual($0, win) }) { continue }
            if AXHelper.boolAttribute(win, kAXMinimizedAttribute) { continue }
            guard let info = WeComDriver.inspectConfirmWindow(win, policy: options.confirmPagePolicy) else { continue }
            let winID = String(CFHash(win))
            windowMap[winID] = (win, info.loginButton, info.closeButton)
            candidates.append(ConfirmWindowCandidate(
                id: winID,
                verdict: info.verdict,
                hasLoginButton: info.loginButton != nil
            ))
        }
        return candidates
    }

    public func pressConfirmButton(windowID: String) -> Bool {
        guard let entry = windowMap[windowID], let loginBtn = entry.loginButton else { return false }
        return AXHelper.performPress(loginBtn) == .success
    }

    public func waitForConfirmCompletion(windowID: String) -> ConfirmCompletionResult {
        guard let entry = windowMap[windowID] else { return .timedOut }
        let win = entry.window
        usleep(35_000)

        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            let currentWindows = WeComDriver.listWindows(for: pid)
            if !currentWindows.contains(where: { CFEqual($0, win) }) {
                return .completed
            }
            guard let info = WeComDriver.inspectConfirmWindow(win, policy: options.confirmPagePolicy) else {
                return .completed
            }
            if case .errorPage(let msg) = info.verdict {
                return .failed(msg)
            }
            if info.snapshot.staticTexts.contains(where: { text in
                ConfirmPageParser.errorKeywords.contains(where: { text.contains($0) })
            }) {
                return .failed("页面显示错误")
            }
            if info.loginButton == nil {
                return .completed
            }
            if info.snapshot.staticTexts.contains(where: {
                $0.contains("成功") || $0.contains("已完成") || $0.contains("已登录")
            }) {
                return .completed
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
        return .timedOut
    }

    public func closeConfirmWindow(windowID: String) -> Bool {
        guard let entry = windowMap[windowID], let closeBtn = entry.closeButton else { return false }
        return AXHelper.performPress(closeBtn) == .success
    }

    public func revealForManualConfirm() {
        stealthGuard?.temporarilyUnhideForSend()
        _ = stealthGuard?.stop()
        stealthGuard = nil
    }

    public func stopStealth() -> StealthReport? {
        restoreScrollIfNeeded()
        defer { stealthGuard = nil }
        if let window = previouslyMinimized {
            previouslyMinimized = nil
            if NSRunningApplication(processIdentifier: pid)?.isActive == false,
               !AXHelper.boolAttribute(window, kAXMinimizedAttribute) {
                _ = AXHelper.setAttribute(kAXMinimizedAttribute, value: kCFBooleanTrue, on: window)
            }
        }
        return stealthGuard?.stop()
    }

    public func sleepInterval(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }
}

public enum WeComDriver {
    // AX can acknowledge focus requests even when no window is accepting keyboard events.
    package static func establishInputFocus(
        windowReady: () -> Bool, selectMain: () -> Void,
        editorReady: () -> Bool, selectEditor: () -> Void, timeout: TimeInterval = 0.3
    ) -> Bool {
        // Fullscreen space switches can silently drop the first request; retry once, never more.
        if !windowReady() {
            for attempt in 0...1 {
                selectMain()
                if waitUntil(timeout: timeout, interval: 0.015, condition: windowReady) { break }
                if attempt == 1 { return false }
            }
        }
        if !editorReady() {
            for attempt in 0...1 {
                // Never refocus the editor after the target window changed underneath us.
                guard windowReady() else { return false }
                selectEditor()
                if waitUntil(timeout: timeout, interval: 0.015, condition: editorReady) { break }
                if attempt == 1 { return false }
            }
        }
        return windowReady() && editorReady()
    }

    public static func findMainWindow() throws -> (pid: pid_t, window: AXUIElement) {
        let windows = WeComInspector.listWindows()
        guard let main = windows.first(where: { !$0.isMinimized && $0.title == "企业微信" }) else {
            throw WeComDriverError.mainWindowNotFound
        }
        return (main.pid, main.element)
    }

    public static func inspectConfirmWindow(
        _ window: AXUIElement,
        policy: ConfirmPagePolicy = ConfirmPagePolicy()
    ) -> (verdict: ConfirmPageVerdict, loginButton: AXUIElement?, closeButton: AXUIElement?, snapshot: ConfirmPageSnapshot)? {
        var webArea: AXUIElement?
        AXHelper.walk(window, maxDepth: 12, maxNodes: 800) { el in
            if AXHelper.stringAttribute(el, kAXRoleAttribute) == "AXWebArea" {
                webArea = el
                return false
            }
            return true
        }
        guard let web = webArea else { return nil }

        let url = AXHelper.stringAttribute(web, "AXURL")
        let desc = AXHelper.stringAttribute(web, kAXDescriptionAttribute)
        let isLoaded = AXHelper.boolAttribute(web, "AXLoaded")

        var staticTexts: [String] = []
        var buttonTitles: [String] = []
        var loginButton: AXUIElement?

        AXHelper.walk(web, maxDepth: 10, maxNodes: 500) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXStaticTextRole {
                let val = AXHelper.stringAttribute(el, kAXValueAttribute)
                if !val.isEmpty { staticTexts.append(val) }
            } else if role == kAXButtonRole {
                let title = AXHelper.stringAttribute(el, kAXTitleAttribute)
                if !title.isEmpty { buttonTitles.append(title) }
                if ConfirmPageParser.confirmButtonTitles.contains(title) && loginButton == nil {
                    loginButton = el
                }
            }
            return true
        }

        let closeButton = AXHelper.attribute(window, kAXCloseButtonAttribute)
            .flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }

        let snapshot = ConfirmPageSnapshot(
            url: url,
            webAreaDescription: desc,
            isLoaded: isLoaded,
            staticTexts: staticTexts,
            buttonTitles: buttonTitles
        )
        return (ConfirmPageParser.evaluate(snapshot, policy: policy), loginButton, closeButton, snapshot)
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

    static func findConversationRows(
        in mainWin: AXUIElement,
        named chatName: String
    ) -> (table: AXUIElement?, rows: [AXUIElement]) {
        guard let winFrame = AXHelper.frame(of: mainWin) else { return (nil, []) }
        let tables = collectTables(in: mainWin)
        let tableFrames = tables.map { AXHelper.frame(of: $0) }
        guard let tableIdx = pickConversationTableIndex(winFrame: winFrame, tableFrames: tableFrames) else {
            return (nil, [])
        }
        let table = tables[tableIdx]

        let rows = (AXHelper.attribute(table, kAXRowsAttribute) as? [AXUIElement]) ?? []
        var matchedRows: [AXUIElement] = []

        for row in rows {
            var texts: [(String, AXUIElement)] = []
            AXHelper.walkRow(row, maxDepth: 4, maxNodes: 25, role: kAXStaticTextRole, attribute: kAXValueAttribute) { el, text in
                if !text.isEmpty { texts.append((text, el)) }
            }
            if primaryTitleMatches(chatName, texts: texts, minY: { AXHelper.frame(of: $0)?.minY }) {
                matchedRows.append(row)
            }
        }
        return (table, matchedRows)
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

    static func selectRow(_ row: AXUIElement, in table: AXUIElement) {
        _ = AXHelper.setAttribute(kAXSelectedAttribute, value: kCFBooleanTrue, on: row)
        _ = AXHelper.setAttribute(kAXSelectedRowsAttribute, value: [row] as CFArray, on: table)
    }

    static func restoreSelection(_ rows: [AXUIElement], in table: AXUIElement) -> Bool {
        guard let first = rows.first else { return false }
        let e1 = AXHelper.setAttribute(kAXSelectedAttribute, value: kCFBooleanTrue, on: first)
        let e2 = AXHelper.setAttribute(kAXSelectedRowsAttribute, value: rows as CFArray, on: table)
        return e1 == .success || e2 == .success
    }

    static func isChatHeaderMatching(_ chatName: String, in mainWin: AXUIElement) -> Bool {
        guard let winFrame = AXHelper.frame(of: mainWin) else { return false }
        var found = false
        AXHelper.walkControl(mainWin, maxDepth: 8, maxNodes: 1000) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXTableRole { return .skipChildren }
            if role == kAXStaticTextRole,
               AXHelper.stringAttribute(el, kAXValueAttribute) == chatName,
               let f = AXHelper.frame(of: el),
               f.minX > winFrame.minX + 300,
               f.minY >= winFrame.minY,
               f.minY < winFrame.minY + 120 {
                found = true
                return .stop
            }
            return .descend
        }
        return found
    }

    static func findComposeInputArea(in mainWin: AXUIElement) -> AXUIElement? {
        var found: AXUIElement?
        AXHelper.walkControl(mainWin, maxDepth: 14, maxNodes: 2000) { el in
            let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
            if role == kAXTableRole { return .skipChildren }
            if role == kAXTextAreaRole,
               AXHelper.isAttributeSettable(el, kAXValueAttribute) {
                found = el
                return .stop
            }
            return .descend
        }
        return found
    }

    package static func composeGrace(since start: ContinuousClock.Instant?, now: ContinuousClock.Instant = .now) -> TimeInterval {
        guard let start else { return 0.25 }
        let remaining = now.duration(to: start + .milliseconds(250))
        return max(0, remaining / .seconds(1))
    }

    static func ensureComposeInputArea(in mainWin: AXUIElement, missingSince: ContinuousClock.Instant?) throws -> AXUIElement {
        if let immediate = findComposeInputArea(in: mainWin) {
            return immediate
        }
        var brief: AXUIElement?
        let grace = composeGrace(since: missingSince)
        if grace > 0, waitUntil(timeout: grace, interval: 0.02, condition: {
            brief = findComposeInputArea(in: mainWin)
            return brief != nil
        }), let area = brief {
            return area
        }

        if let winFrame = AXHelper.frame(of: mainWin) {
            let excludedKeywords = ["快速会议"]
            var candidates: [(el: AXUIElement, maxX: CGFloat, hasTitle: Bool)] = []

            AXHelper.walkControl(mainWin, maxDepth: 14, maxNodes: 2000) { el in
                let role = AXHelper.stringAttribute(el, kAXRoleAttribute)
                if role == kAXTableRole { return .skipChildren }
                let acts = AXHelper.actions(of: el)
                guard acts.contains(kAXPressAction),
                      AXHelper.stringAttribute(el, kAXSubroleAttribute).isEmpty,
                      let f = AXHelper.frame(of: el),
                      f.minX > winFrame.minX + 350,
                      f.maxY >= winFrame.maxY - 90,
                      f.minY >= winFrame.maxY - 130,
                      f.width >= 14 && f.width <= 140,
                      f.height >= 14 && f.height <= 90 else {
                    return .descend
                }

                let title = AXHelper.stringAttribute(el, kAXTitleAttribute)
                let desc = AXHelper.stringAttribute(el, kAXDescriptionAttribute)
                let val = AXHelper.stringAttribute(el, kAXValueAttribute)
                let combined = "\(title) \(desc) \(val)"
                if excludedKeywords.contains(where: { combined.contains($0) }) {
                    return .descend
                }
                candidates.append((el, f.maxX, !title.isEmpty))
                return .descend
            }

            let sorted = candidates.sorted { lhs, rhs in
                if lhs.hasTitle != rhs.hasTitle { return !lhs.hasTitle }
                return lhs.maxX > rhs.maxX
            }
            for (idx, candidate) in sorted.prefix(2).enumerated() {
                if idx == 1 && candidate.hasTitle { continue }
                _ = AXHelper.performPress(candidate.el)
                var appeared: AXUIElement?
                if waitUntil(timeout: 1.5, interval: 0.02, condition: {
                    appeared = findComposeInputArea(in: mainWin)
                    return appeared != nil
                }), let area = appeared {
                    return area
                }
            }
        }

        throw WeComDriverError.inputBoxNotFound("未检测到可编辑输入框")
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

    static func matchingMessageLinks(url: String, inTable msgTable: AXUIElement, exceeding previousCount: Int? = nil,
                                     pollAttempt: Int? = nil) -> [AXUIElement] {
        let rows = (AXHelper.attribute(msgTable, kAXRowsAttribute) as? [AXUIElement]) ?? []
        return recentMatches(in: rows, exceeding: previousCount, pollAttempt: pollAttempt) { row in
            var links: [AXUIElement] = []
            AXHelper.walkRow(row, maxDepth: 6, maxNodes: 40, role: "AXLink", attribute: "AXURL") { el, value in
                if value == url { links.append(el) }
            }
            return links
        }
    }

    static func listWindows(for pid: pid_t) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(pid)
        return (AXHelper.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    static func findWeComMainPID() throws -> pid_t {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: WeComInspector.weComBundleID)
        guard !apps.isEmpty else {
            throw WeComDriverError.weComNotRunning
        }

        // First priority: PID that already owns a window titled "企业微信"
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            let windows = (AXHelper.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            if windows.contains(where: { AXHelper.stringAttribute($0, kAXTitleAttribute) == "企业微信" }) {
                return app.processIdentifier
            }
        }

        // Second priority: PID that owns any window
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            let windows = (AXHelper.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            if !windows.isEmpty {
                return app.processIdentifier
            }
        }

        // Third priority: PID that owns status bar item
        for app in apps {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            if let emb = AXHelper.attribute(axApp, "AXExtrasMenuBar"),
               CFGetTypeID(emb) == AXUIElementGetTypeID(),
               !AXHelper.children(of: emb as! AXUIElement).isEmpty {
                return app.processIdentifier
            }
        }

        return apps[0].processIdentifier
    }

    static func findReadyMainWindow(for pid: pid_t) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(pid)
        let windows = (AXHelper.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if let listed = windows.first(where: { isReadyMainWindow($0) }) {
            return listed
        }
        // Fullscreen spaces can empty AXWindows while the main-window attribute still names the chat window.
        for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            guard let ref = AXHelper.attribute(axApp, name),
                  CFGetTypeID(ref) == AXUIElementGetTypeID() else { continue }
            let win = ref as! AXUIElement
            if isReadyMainWindow(win) { return win }
        }
        return nil
    }

    private static func isReadyMainWindow(_ win: AXUIElement) -> Bool {
        AXHelper.stringAttribute(win, kAXTitleAttribute) == "企业微信"
            && !AXHelper.boolAttribute(win, kAXMinimizedAttribute)
            && AXHelper.children(of: win).count > 3
    }

    static func ensureMainWindow(
        pid: pid_t,
        stealthGuard: StealthGuard?,
        allowRecover: Bool,
        onProgress: ((String) -> Void)?
    ) throws -> AXUIElement {
        if let ready = findReadyMainWindow(for: pid) {
            return ready
        }
        guard allowRecover else {
            throw WeComDriverError.mainWindowNotFound
        }

        let windows = WeComInspector.listWindows().filter { $0.pid == pid }
        if let minimizedMain = windows.first(where: { $0.title == "企业微信" && $0.isMinimized }) {
            stealthGuard?.forceKeepHiddenOnStop()
            onProgress?("[0/6] 检测到企微主窗口已最小化，正在后台恢复...")
            _ = AXHelper.setAttribute(kAXMinimizedAttribute, value: kCFBooleanFalse, on: minimizedMain.element)
            var recovered: AXUIElement?
            if waitUntil(timeout: 1.5, interval: 0.02, condition: {
                recovered = findReadyMainWindow(for: pid)
                return recovered != nil
            }), let ready = recovered {
                stealthGuard?.resumeHiding()
                return ready
            }
            if stealthGuard != nil { throw WeComDriverError.backgroundWindowUnavailable }
        }

        stealthGuard?.forceKeepHiddenOnStop()
        onProgress?("[0/6] 检测到企微主窗口已关闭，正在尝试后台拉起...")

        runOpenBackground(hidden: true)
        var recovered: AXUIElement?
        if waitUntil(timeout: stealthGuard == nil ? 0.12 : 1.5, interval: 0.02, condition: {
            recovered = findReadyMainWindow(for: pid)
            return recovered != nil
        }), let ready = recovered {
            return ready
        }

        // The status item and a normal launch may expose the conversation.
        if stealthGuard != nil { throw WeComDriverError.backgroundWindowUnavailable }
        let axApp = AXUIElementCreateApplication(pid)
        if let emb = AXHelper.attribute(axApp, "AXExtrasMenuBar"),
           CFGetTypeID(emb) == AXUIElementGetTypeID() {
            for item in AXHelper.children(of: emb as! AXUIElement) {
                if AXHelper.actions(of: item).contains(kAXPressAction) {
                    _ = AXHelper.performPress(item)
                    break
                }
            }
            if waitUntil(timeout: 0.15, interval: 0.02, condition: {
                recovered = findReadyMainWindow(for: pid)
                return recovered != nil
            }), let ready = recovered {
                return ready
            }
        }

        usleep(40_000)
        runOpenBackground(hidden: false)
        if waitUntil(timeout: 2.0, interval: 0.02, condition: {
            recovered = findReadyMainWindow(for: pid)
            return recovered != nil
        }), let ready = recovered {
            return ready
        }

        throw WeComDriverError.mainWindowNotFound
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

    static func waitUntil(timeout: TimeInterval, interval: TimeInterval, condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: interval)
        }
        return condition()
    }
}
