import Foundation
import WeComLoginCore

struct CLIParseError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func printUsage() {
    print("""
    Usage: wecom-login-cli <subcommand> [options]
      status                             Check TCC permissions, running WeCom PIDs, and open windows
      probe-main                         Read-only dump of WeCom main window AX tree
      probe-locate                       Read-only check of WeCom main window locators
      probe-confirm                      Read-only dump of WeCom built-in browser / AXWebArea windows
      scan-qr [--allow-host <hosts>]
                                         Interactive screen selection to decode & validate auth QR URL
      confirm-current [--confirm-host <hosts>] [--dry-run] [--no-close]
                                         Evaluate (and optionally confirm/close) an open WeCom confirm window
      login-url <url> [--chat <name>] [--allow-host <hosts>] [--confirm-host <hosts>] [--dry-run] [--open-only] [--no-close] [--no-restore] [--no-stealth] [--keep-hidden]
                                         Background WeCom login for a validated auth URL
      login [--chat <name>] [--allow-host <hosts>] [--confirm-host <hosts>] [--dry-run] [--open-only] [--no-close] [--no-restore] [--no-stealth] [--keep-hidden]
                                         Interactive QR selection -> background WeCom login
    """)
}

func parseHostList(_ raw: String) -> Set<String> {
    Set(
        raw.split(whereSeparator: { $0 == "," || $0 == "，" || $0.isWhitespace })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    )
}

func parseLoginOptions(_ args: ArraySlice<String>) throws -> LoginOptions {
    var options = LoginOptions()
    var customAllowHosts: Set<String> = []
    var customConfirmHosts: Set<String> = []
    var i = args.startIndex
    while i < args.endIndex {
        let arg = args[i]
        switch arg {
        case "--dry-run":
            options.dryRun = true
        case "--open-only":
            options.autoConfirm = false
        case "--no-close":
            options.closeConfirmWindow = false
        case "--no-restore":
            options.restoreChat = false
        case "--no-stealth":
            options.stealthHideWeCom = false
        case "--keep-hidden":
            options.keepWeComHiddenAfter = true
        case "--chat":
            let next = args.index(after: i)
            guard next < args.endIndex, !args[next].hasPrefix("--") else {
                throw CLIParseError(message: "--chat requires a conversation name")
            }
            options.targetChat = args[next]
            i = next
        case "--allow-host":
            let next = args.index(after: i)
            guard next < args.endIndex, !args[next].hasPrefix("--") else {
                throw CLIParseError(message: "--allow-host requires comma-separated host(s)")
            }
            customAllowHosts.formUnion(parseHostList(args[next]))
            i = next
        case "--confirm-host":
            let next = args.index(after: i)
            guard next < args.endIndex, !args[next].hasPrefix("--") else {
                throw CLIParseError(message: "--confirm-host requires comma-separated host(s)")
            }
            customConfirmHosts.formUnion(parseHostList(args[next]))
            i = next
        default:
            throw CLIParseError(message: "Unknown option: \(arg)")
        }
        i = args.index(after: i)
    }
    if !customAllowHosts.isEmpty {
        options.allowedQRHosts = URLValidator.defaultAllowedHosts.union(customAllowHosts)
    }
    if !customConfirmHosts.isEmpty {
        options.trustedConfirmHosts = ConfirmPageParser.defaultTrustedHosts.union(customConfirmHosts)
    }
    return options
}

func printFocusDiff(_ diff: FocusGuardDiff) {
    let spaceText = diff.spaceChangeCount.map { String($0) } ?? "unobserved"
    print(String(
        format: "FocusGuard: clean=%@ focusChanged=%@ mouseMoved=%.1fpt pasteboardChanged=%@ spaceChanges=%@",
        diff.isClean ? "true" : "false",
        diff.focusChanged ? "true" : "false",
        diff.mouseMovedDistance,
        diff.pasteboardChanged ? "true" : "false",
        spaceText
    ))
}

func printStealthReport(_ stealth: StealthReport?) {
    guard let s = stealth else { return }
    print("StealthGuard: clean=\(s.isStealthClean) activated=\(s.weComActivatedEvents) shown=\(s.weComShownEvents) winCreated=\(s.windowCreatedEvents) suppressed=\(s.suppressionsApplied) maxOnScreen=\(s.maxOnScreenWindowsDuringHidden)")
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    printUsage()
    exit(1)
}

AXHelper.setDefaultMessagingTimeout(1.0)

switch args[1] {
case "status":
    print("TCC Permissions:")
    print("  Accessibility: \(AXHelper.isAccessibilityTrusted())")
    print("  ScreenCapture: \(AXHelper.hasScreenCaptureAccess())")
    print("  PostEvent:     \(AXHelper.hasPostEventAccess())")

    let pids = WeComInspector.runningWeComPIDs()
    print("WeCom PIDs (\(pids.count)):")
    for p in pids {
        print("  pid=\(p.pid) name=\"\(p.name)\"")
    }

    let windows = WeComInspector.listWindows()
    print("WeCom Windows (\(windows.count)):")
    if windows.isEmpty {
        print("  (none - WeCom main chat window may be closed)")
    } else {
        for w in windows {
            let f = w.frame.map { "(\(Int($0.origin.x)),\(Int($0.origin.y)),\(Int($0.width))x\(Int($0.height)))" } ?? "nil"
            print("  [\(w.index)] pid=\(w.pid) (\(w.processName)) title=\"\(w.title)\" subrole=\(w.subrole) main=\(w.isMain) min=\(w.isMinimized) children=\(w.childCount) frame=\(f)")
        }
        if !windows.contains(where: { !$0.isMinimized && $0.childCount > 3 }) {
            print("  Note: No open non-minimized main chat window detected.")
        }
    }

case "probe-main":
    print(WeComInspector.dumpMainWindow())

case "probe-locate":
    print(WeComDriver.diagnoseMainWindowLocators())

case "probe-confirm":
    print(WeComInspector.dumpBuiltInBrowserWindows())

case "scan-qr":
    do {
        let opts = try parseLoginOptions(args.dropFirst(2))
        let raw = try QRScanner.captureAndDecodeInteractive()
        let validation = URLValidator.validate(raw, allowedHosts: opts.allowedQRHosts)
        let redacted = URLValidator.redactSensitive(raw)
        let detectedHost = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "nil"
        let detectedPath = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.path ?? ""
        print("QR Decoded (redacted): \(redacted)")
        print("Detected host: \(detectedHost), path: \(detectedPath)")
        print("Valid: \(validation.isValid), keyLength: \(validation.keyLength), reason: \(validation.reason ?? "ok")")
        exit(validation.isValid ? 0 : 2)
    } catch let err as CLIParseError {
        fputs("Error: \(err.localizedDescription)\n", stderr)
        exit(2)
    } catch {
        fputs("Error: \(URLValidator.redactSensitive(error.localizedDescription))\n", stderr)
        exit(1)
    }

case "confirm-current":
    do {
        let opts = try parseLoginOptions(args.dropFirst(2))
        let res = try WeComDriver.confirmOpenWindow(
            dryRun: opts.dryRun || !opts.autoConfirm,
            closeAfter: opts.closeConfirmWindow,
            policy: opts.confirmPagePolicy
        )
        print("SystemPrompt: \(res.systemPrompt)")
        print("Confirmed: \(res.confirmed), Closed: \(res.closed)")
        printFocusDiff(res.focusDiff)
    } catch let err as CLIParseError {
        fputs("Error: \(err.localizedDescription)\n", stderr)
        exit(2)
    } catch {
        fputs("Error: \(URLValidator.redactSensitive(error.localizedDescription))\n", stderr)
        exit(1)
    }

case "login-url":
    guard args.count >= 3 else {
        fputs("Error: login-url requires <url>\n", stderr)
        exit(2)
    }
    let url = args[2]
    do {
        let opts = try parseLoginOptions(args.dropFirst(3))
        let report = try WeComDriver.executeBackgroundLogin(url: url, options: opts, onProgress: { print($0) })
        print("Chat: \(report.targetChatUsed), Outcome: \(report.outcome.rawValue), SystemPrompt: \(report.systemPrompt)")
        print("Confirmed: \(report.confirmed), ClosedWindow: \(report.closedWindow), RestoredChat: \(report.restoredChat), ConfirmMs: \(report.confirmElapsedMs), TotalMs: \(report.elapsedMs)")
        printFocusDiff(report.focusDiff)
        printStealthReport(report.stealthReport)
    } catch let err as CLIParseError {
        fputs("Error: \(err.localizedDescription)\n", stderr)
        exit(2)
    } catch {
        fputs("Error: \(URLValidator.redactSensitive(error.localizedDescription))\n", stderr)
        exit(1)
    }

case "login":
    do {
        let opts = try parseLoginOptions(args.dropFirst(2))
        let raw = try QRScanner.captureAndDecodeInteractive()
        print("QR Decoded (redacted): \(URLValidator.redactSensitive(raw))")
        let report = try WeComDriver.executeBackgroundLogin(url: raw, options: opts, onProgress: { print($0) })
        print("Chat: \(report.targetChatUsed), Outcome: \(report.outcome.rawValue), SystemPrompt: \(report.systemPrompt)")
        print("Confirmed: \(report.confirmed), ClosedWindow: \(report.closedWindow), RestoredChat: \(report.restoredChat), ConfirmMs: \(report.confirmElapsedMs), TotalMs: \(report.elapsedMs)")
        printFocusDiff(report.focusDiff)
        printStealthReport(report.stealthReport)
    } catch let err as CLIParseError {
        fputs("Error: \(err.localizedDescription)\n", stderr)
        exit(2)
    } catch {
        fputs("Error: \(URLValidator.redactSensitive(error.localizedDescription))\n", stderr)
        exit(1)
    }

default:
    printUsage()
    exit(1)
}
