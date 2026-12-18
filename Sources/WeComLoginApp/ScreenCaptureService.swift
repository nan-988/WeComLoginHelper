import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct CapturedDisplay: @unchecked Sendable {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let image: CGImage
}

enum ScreenCaptureError: Error, LocalizedError {
    case permissionDenied
    case noDisplays
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得「屏幕录制」权限，请在系统设置中授权后重试。"
        case .noDisplays:
            return "未检测到可用的显示器。"
        case .captureFailed(let detail):
            return "屏幕捕获失败（\(detail)）。"
        }
    }
}

enum ScreenCaptureService {
    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
    }

    @MainActor
    static func captureAllDisplays() async throws -> [CapturedDisplay] {
        guard hasScreenRecordingPermission() else {
            throw ScreenCaptureError.permissionDenied
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let scDisplaysByID = Dictionary(
            uniqueKeysWithValues: content.displays.map { ($0.displayID, $0) }
        )

        let matched: [(screen: NSScreen, displayID: CGDirectDisplayID, scDisplay: SCDisplay)] = NSScreen.screens.compactMap { screen in
            guard let screenNum = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let displayID = CGDirectDisplayID(screenNum.uint32Value)
            guard let scDisplay = scDisplaysByID[displayID] else {
                return nil
            }
            return (screen, displayID, scDisplay)
        }

        guard !matched.isEmpty else {
            throw ScreenCaptureError.noDisplays
        }

        if matched.count == 1 {
            let item = matched[0]
            let image = try await captureSingleDisplay(screen: item.screen, scDisplay: item.scDisplay)
            return [CapturedDisplay(screen: item.screen, displayID: item.displayID, image: image)]
        }

        var indexedResults: [(Int, CapturedDisplay)] = []
        try await withThrowingTaskGroup(of: (Int, CapturedDisplay).self) { group in
            for (idx, item) in matched.enumerated() {
                let width = max(1, Int(round(item.screen.frame.width * item.screen.backingScaleFactor)))
                let height = max(1, Int(round(item.screen.frame.height * item.screen.backingScaleFactor)))
                let screen = item.screen
                let displayID = item.displayID
                let scDisplay = item.scDisplay
                group.addTask {
                    let filter = SCContentFilter(display: scDisplay, excludingApplications: [], exceptingWindows: [])
                    let config = SCStreamConfiguration()
                    config.width = width
                    config.height = height
                    config.showsCursor = false
                    config.scalesToFit = true
                    do {
                        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                        return (idx, CapturedDisplay(screen: screen, displayID: displayID, image: image))
                    } catch {
                        throw ScreenCaptureError.captureFailed(error.localizedDescription)
                    }
                }
            }
            for try await pair in group {
                indexedResults.append(pair)
            }
        }

        return indexedResults.sorted { $0.0 < $1.0 }.map { $0.1 }
    }

    @MainActor
    private static func captureSingleDisplay(screen: NSScreen, scDisplay: SCDisplay) async throws -> CGImage {
        let filter = SCContentFilter(display: scDisplay, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.width = max(1, Int(round(screen.frame.width * screen.backingScaleFactor)))
        config.height = max(1, Int(round(screen.frame.height * screen.backingScaleFactor)))
        config.showsCursor = false
        config.scalesToFit = true

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }
    }
}
