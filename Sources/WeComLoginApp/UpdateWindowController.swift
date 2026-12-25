import AppKit
import SwiftUI
import WeComLoginCore

private struct UpdateSheetView: View {
    @ObservedObject var manager: UpdateManager

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Divider()
            content
            Spacer(minLength: 4)
            Divider()
            footer
        }
        .padding(18)
        .frame(width: 460, height: 380)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(headerTitle)
                    .font(.headline)
                Text("当前版本 v\(manager.currentVersionString)（Build \(manager.currentBuildString)）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var headerTitle: String {
        switch manager.state {
        case .idle, .checking:
            return "正在检查更新…"
        case .upToDate:
            return "当前已是最新版本"
        case .available(let rel):
            return "发现新版本 \(rel.version.displayString)"
        case .downloading(let rel, _, _):
            return "正在下载 \(rel.version.displayString)"
        case .verifying(let rel, _):
            return "正在校验 \(rel.version.displayString)"
        case .installing(let rel):
            return "正在安装 \(rel.version.displayString)"
        case .failed:
            return "更新未完成"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch manager.state {
        case .idle, .checking:
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                Text("正在查询 GitHub Releases 最新版本…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .upToDate(let current, let latest):
            VStack(spacing: 10) {
                Spacer()
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.green)
                Text("你正在使用最新版本 \(current)")
                    .font(.subheadline.weight(.medium))
                Text("GitHub 最新正式版：\(latest)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .available(let rel):
            releaseDetails(rel, notice: availabilityNotice(for: rel))

        case .downloading(let rel, let progress, let detail):
            VStack(alignment: .leading, spacing: 10) {
                Text(rel.title)
                    .font(.subheadline.weight(.semibold))
                ProgressView(value: progress)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                releaseNotesScroll(rel.notes)
            }

        case .verifying(let rel, let detail):
            VStack(alignment: .leading, spacing: 10) {
                Text(rel.title)
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                releaseNotesScroll(rel.notes)
            }

        case .installing(let rel):
            VStack(spacing: 12) {
                Spacer()
                ProgressView()
                Text("即将重启并完成 \(rel.version.displayString) 更新…")
                    .font(.subheadline.weight(.medium))
                Spacer()
            }
            .frame(maxWidth: .infinity)

        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("更新遇到问题")
                        .font(.subheadline.weight(.semibold))
                }
                ScrollView {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func availabilityNotice(for rel: ReleaseInfo) -> String? {
        if !rel.supportsAutoInstall {
            return "该版本未附带自动更新压缩包，点击「打开下载页」前往 GitHub 查看或下载。"
        }
        if !manager.canAutoReplaceCurrentApp {
            return "当前应用位于只读或开发目录，无法直接原地替换，可打开下载页手动安装。"
        }
        return "更新前会自动校验 SHA-256 哈希、Bundle ID、版本号与签名；无 Apple 开发者证书公证的机器更新后可能需要重新勾选系统权限。"
    }

    private func releaseDetails(_ rel: ReleaseInfo, notice: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(rel.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)

            releaseNotesScroll(rel.notes)

            if let notice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func releaseNotesScroll(_ notes: String) -> some View {
        ScrollView {
            Text(notes)
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(10)
        }
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var footer: some View {
        switch manager.state {
        case .available(let rel):
            HStack {
                Button("跳过此版本") {
                    manager.skipRelease(rel)
                }
                Button("稍后提醒") {
                    manager.dismissWindow()
                }
                Spacer()
                if rel.supportsAutoInstall && manager.canAutoReplaceCurrentApp {
                    Button("前往发布页") {
                        manager.openReleasePage(rel)
                    }
                    Button("立即更新并重启") {
                        manager.downloadAndInstall(rel)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("打开下载页") {
                        manager.openReleasePage(rel)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

        case .failed:
            HStack {
                if let rel = manager.availableRelease {
                    Button("前往发布页") {
                        manager.openReleasePage(rel)
                    }
                }
                Spacer()
                Button("关闭") {
                    manager.dismissWindow()
                }
                Button("重试") {
                    manager.checkForUpdates(interactive: true)
                }
                .buttonStyle(.borderedProminent)
            }

        case .downloading, .verifying, .installing:
            HStack {
                Text("请勿强行退出，校验完成将自动重启。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }

        default:
            HStack {
                Spacer()
                Button("关闭") {
                    manager.dismissWindow()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

@MainActor
final class UpdateWindowController: NSWindowController {
    init(manager: UpdateManager) {
        let hosting = NSHostingController(rootView: UpdateSheetView(manager: manager))
        let window = NSWindow(contentViewController: hosting)
        window.title = "软件更新"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showAndFocus() {
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
