import AppKit
import ApplicationServices
import Foundation

public struct WeComWindowInfo {
    public let pid: pid_t
    public let processName: String
    public let index: Int
    public let title: String
    public let subrole: String
    public let isMain: Bool
    public let isMinimized: Bool
    public let frame: CGRect?
    public let childCount: Int
    public let element: AXUIElement
}

public enum WeComInspector {
    public static let weComBundleID = "com.tencent.WeWorkMac"
    public static let wwmappPathFragment = "/Applications/企业微信.app/Contents/Frameworks/wwmapp.app"

    public static func runningWeComPIDs() -> [(pid: pid_t, name: String)] {
        var result: [(pid: pid_t, name: String)] = []
        var seen = Set<pid_t>()

        for app in NSRunningApplication.runningApplications(withBundleIdentifier: weComBundleID) {
            let pid = app.processIdentifier
            if seen.insert(pid).inserted {
                result.append((pid, app.localizedName ?? "企业微信"))
            }
        }

        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            if seen.contains(pid) { continue }
            if let execPath = app.executableURL?.path, execPath.contains(wwmappPathFragment) {
                seen.insert(pid)
                result.append((pid, app.localizedName ?? "wwmapp"))
            }
        }

        return result
    }

    public static func listWindows() -> [WeComWindowInfo] {
        var result: [WeComWindowInfo] = []
        for proc in runningWeComPIDs() {
            let axApp = AXUIElementCreateApplication(proc.pid)
            AXHelper.setMessagingTimeout(0.8, on: axApp)
            let windows = (AXHelper.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            for (idx, w) in windows.enumerated() {
                let title = URLValidator.redactSensitive(AXHelper.stringAttribute(w, kAXTitleAttribute))
                let subrole = AXHelper.stringAttribute(w, kAXSubroleAttribute)
                let isMain = AXHelper.boolAttribute(w, kAXMainAttribute)
                let isMinimized = AXHelper.boolAttribute(w, kAXMinimizedAttribute)
                let frame = AXHelper.frame(of: w)
                let childCount = AXHelper.children(of: w).count
                result.append(WeComWindowInfo(
                    pid: proc.pid,
                    processName: proc.name,
                    index: idx,
                    title: title,
                    subrole: subrole,
                    isMain: isMain,
                    isMinimized: isMinimized,
                    frame: frame,
                    childCount: childCount,
                    element: w
                ))
            }
        }
        return result
    }

    public static func dumpMainWindow(maxDepth: Int = 10, maxNodes: Int = 350) -> String {
        let windows = listWindows()
        let candidates = windows.filter { !$0.isMinimized }
        guard let target = candidates.first(where: { $0.isMain }) ?? candidates.first(where: { $0.childCount > 3 }) ?? candidates.first else {
            if windows.isEmpty {
                return "No open WeCom windows found. Please open the WeCom main window (it can stay in the background)."
            }
            return "All \(windows.count) WeCom window(s) are currently minimized. Please open the WeCom main window (can stay occluded in background)."
        }

        var output: [String] = []
        output.append("Target window: pid=\(target.pid) (\(target.processName)) title=\"\(target.title)\" subrole=\(target.subrole) main=\(target.isMain) children=\(target.childCount)")
        let tree = AXHelper.dumpTree(target.element, maxDepth: maxDepth, maxNodes: maxNodes)
        output.append(contentsOf: tree)

        let keywords = ["文件传输助手", "AXTable", "AXOutline", "AXList", "AXTextArea", "AXTextField", "AXButton", "AXLink", "AXWebArea"]
        let highlights = tree.filter { line in keywords.contains(where: { line.contains($0) }) }
        output.append("--- Highlights (\(highlights.count)) ---")
        output.append(contentsOf: highlights.prefix(80))
        return output.joined(separator: "\n")
    }

    public static func dumpBuiltInBrowserWindows(maxDepth: Int = 14, maxNodes: Int = 500) -> String {
        let windows = listWindows()
        if windows.isEmpty {
            return "No WeCom or wwmapp windows found."
        }

        var output: [String] = []
        output.append("Inspecting \(windows.count) WeCom/wwmapp window(s) for built-in browser / AXWebArea...")

        for w in windows {
            let tree = AXHelper.dumpTree(w.element, maxDepth: maxDepth, maxNodes: maxNodes)
            let hasWebArea = tree.contains { $0.contains("AXWebArea") }
            let isNonMain = !w.isMain && !w.isMinimized

            if hasWebArea || isNonMain {
                output.append("=== Window pid=\(w.pid) (\(w.processName)) idx=\(w.index) title=\"\(w.title)\" subrole=\(w.subrole) main=\(w.isMain) min=\(w.isMinimized) hasWebArea=\(hasWebArea) ===")
                let interesting = tree.filter { line in
                    line.contains("AXWebArea")
                        || line.contains("AXButton")
                        || line.contains("AXLink")
                        || line.contains("AXStaticText")
                        || line.contains("AXGroup")
                        || line.contains("AXTextField")
                }
                output.append(contentsOf: interesting.prefix(200))
            } else {
                output.append("Skipped window pid=\(w.pid) idx=\(w.index) title=\"\(w.title)\" main=\(w.isMain) min=\(w.isMinimized)")
            }
        }
        return output.joined(separator: "\n")
    }
}
