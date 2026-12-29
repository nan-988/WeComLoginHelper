import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import CoreImage
import CoreText
import Foundation
import WeComLoginCore

struct AssertionFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: Bool, _ message: String) throws {
    if !condition {
        throw AssertionFailure(description: message)
    }
}

var passed = 0
var failed = 0

func runTest(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        passed += 1
        print("PASS: \(name)")
    } catch {
        failed += 1
        fputs("FAIL: \(name) -> \(error)\n", stderr)
    }
}

runTest("appDisplayModeAlwaysProvidesAnEntry") {
    try expect(AppDisplayMode.allCases.count == 3, "unexpected display modes")
    for mode in AppDisplayMode.allCases {
        try expect(mode.showsMenuBar == (mode != .dockOnly), "incorrect menu bar state for \(mode)")
        try expect(mode.showsDock == (mode != .menuBarOnly), "incorrect Dock state for \(mode)")
    }
}

runTest("appDisplayModePersistsNewInstallDefaultAndExplicitChanges") {
    let domain = "WeComLoginTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    defaults.set(true, forKey: "NSWindowShouldDragOnGesture")
    try expect(AppDisplayMode.load(from: defaults, domain: domain) == .menuBarAndDock, "new install needs both entries")
    defaults.set(true, forKey: "WeComLoginHelper.hasShownWelcomeSettings")
    try expect(AppDisplayMode.load(from: defaults, domain: domain) == .menuBarAndDock, "second launch changed the default")
    for mode in AppDisplayMode.allCases {
        mode.save(to: defaults)
        let reopened = UserDefaults(suiteName: domain)!
        try expect(AppDisplayMode.load(from: reopened, domain: domain) == mode, "lost saved mode \(mode)")
    }
}

runTest("appDisplayModeKeepsEarlierInstallationsMenuOnly") {
    let domain = "WeComLoginTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    for key in ["WeComLoginHelper.hasShownWelcomeSettings", "WeComLoginHelper.lastUpdateCheckTimestamp",
                "WeComLoginHelper.hotKeySpec", "NSStatusItem Preferred Position Item-0"] {
        defaults.setPersistentDomain([key: 1], forName: domain)
        try expect(AppDisplayMode.load(from: defaults, domain: domain) == .menuBarOnly, "missed old setting \(key)")
        try expect(defaults.integer(forKey: key) == 1, "migration changed \(key)")
        AppDisplayMode.dockOnly.save(to: defaults)
        try expect(AppDisplayMode.load(from: defaults, domain: domain) == .dockOnly, "upgrade overrode user choice")
    }
}

runTest("appDisplayModeRecoversUnknownValueWithBothEntries") {
    let domain = "WeComLoginTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: domain)!
    defer { defaults.removePersistentDomain(forName: domain) }
    defaults.set("unknown", forKey: "WeComLoginHelper.displayMode")
    defaults.set(true, forKey: "WeComLoginHelper.hasShownWelcomeSettings")
    try expect(AppDisplayMode.load(from: defaults, domain: domain) == .menuBarAndDock, "lost the fallback entry")
}

runTest("loginCapsuleCentersOnScanDisplayAndClearsMenuBar") {
    let screen = CGRect(x: -1920, y: 200, width: 1840, height: 1048)
    for width: CGFloat in [240, 297, 360] {
        let frame = LoginCapsuleLayout.frame(in: screen, preferredWidth: width)
        try expect(frame.midX == screen.midX && frame.maxY == screen.maxY - 14, "wrong external display position")
        try expect(frame.width == width && frame.height == 54, "unexpected capsule size")
    }
}

runTest("loginCapsuleClampsWidthAndFitsSmallVisibleFrames") {
    let normal = CGRect(x: 20, y: -900, width: 1280, height: 860)
    try expect(LoginCapsuleLayout.frame(in: normal, preferredWidth: 0).width == 240, "minimum width")
    try expect(LoginCapsuleLayout.frame(in: normal, preferredWidth: 900).width == 360, "maximum width")
    for height: CGFloat in [42, 60, 70] {
        let small = CGRect(x: 1300, y: -800, width: 220, height: height)
        let frame = LoginCapsuleLayout.frame(in: small, preferredWidth: 360)
        try expect(small.contains(frame) && frame.midX == small.midX, "capsule clipped on small screen")
    }
}

runTest("loginFeedbackHandlesEarlyTakeoverAndFailure") {
    let error = WeComDriverError.userTakeover(stage: "发送前", reason: "目标会话已变化", wroteLink: false,
                                             sent: false, confirmAttempted: false, confirmed: false)
    let result = LoginFeedback(error: error)
    try expect(result == .takeover(message: "目标会话已变化", confirmed: false), "early takeover classified as failure")
    try expect(result.duration == 2.5 && result.shouldNotify, "takeover needs a notification")
    let failure = LoginFeedback(error: WeComDriverError.weComNotRunning)
    try expect(failure == .failed(message: "企业微信未运行") && failure.duration == 3 && failure.shouldNotify, "failure summary")
    try expect(LoginFeedback.loading.duration == nil, "loading must not time out")
}

let examplePolicy = ConfirmPagePolicy(
    trustedHosts: ["sso.example.com", "*.example.com"],
    expectedPathKeywords: ["/scanQRCodeAuthorize", "扫码认证"]
)

runTest("urlValidatorDefaultAndCustomValidAndInvalid") {
    let defaultValid = URLValidator.validate("  https://open.work.weixin.qq.com/wwopen/sso/qrConnect?appid=ww123&key=abc123XYZ  \n")
    try expect(defaultValid.isValid, "default open.work.weixin.qq.com URL should pass")
    try expect(defaultValid.host == "open.work.weixin.qq.com", "host mismatch")
    try expect(defaultValid.keyLength == 9, "keyLength should be 9")
    try expect(defaultValid.reason == nil, "reason should be nil")

    let customHosts: Set<String> = ["sso.example.com"]
    let customValid = URLValidator.validate(
        "https://sso.example.com/scanCallBack?key=abc123XYZ",
        allowedHosts: customHosts,
        requiredPathPrefix: "/scanCallBack",
        requiredQueryParam: "key"
    )
    try expect(customValid.isValid, "custom URL should pass")
    try expect(!URLValidator.validate("https://sso.example.com/scanCallBack", allowedHosts: customHosts, requiredQueryParam: "key").isValid, "missing key should fail")
    try expect(!URLValidator.validate("https://sso.example.com/scanCallBack?key=", allowedHosts: customHosts).isValid, "empty key should fail")
    try expect(!URLValidator.validate("http://sso.example.com/scanCallBack?key=abc123", allowedHosts: customHosts).isValid, "http should fail")
    try expect(!URLValidator.validate("https://evil.other.com/scanCallBack?key=abc123", allowedHosts: customHosts).isValid, "bad host should fail")
    try expect(!URLValidator.validate("https://sso.example.com/other?key=abc123", allowedHosts: customHosts, requiredPathPrefix: "/scanCallBack").isValid, "bad path prefix should fail")
    try expect(!URLValidator.validate("https://sso.example.com/", allowedHosts: customHosts).isValid, "root path should fail")
    try expect(!URLValidator.validate("https://sso.example.com/scanCallBack?key=abc", allowedHosts: []).isValid, "empty allowedHosts should fail")
}

runTest("urlValidatorWildcardHostMatching") {
    let wildcard: Set<String> = ["*.example.com"]
    try expect(URLValidator.hostMatches("auth.example.com", allowedPatterns: wildcard), "*.example.com should match auth.example.com")
    try expect(URLValidator.hostMatches("sub.auth.example.com", allowedPatterns: wildcard), "*.example.com should match nested subdomain")
    try expect(!URLValidator.hostMatches("example.com", allowedPatterns: wildcard), "*.example.com must not match apex domain")
    try expect(!URLValidator.hostMatches("evil-example.com", allowedPatterns: wildcard), "*.example.com must not match suffix spoof")
    try expect(!URLValidator.hostMatches("sso.example.com", allowedPatterns: ["*"]), "bare * must be rejected")
    try expect(!URLValidator.hostMatches("sso.example.com", allowedPatterns: ["*.com"]), "single-label TLD wildcard *.com must be rejected")
}

runTest("urlValidatorRedaction") {
    let rawURL = "https://sso.example.com/scanCallBack?key=SECRET_TOKEN_12345&foo=bar"
    let redacted = URLValidator.redactSensitive(rawURL)
    try expect(
        redacted == "https://sso.example.com/scanCallBack?key=<redacted:len18>&foo=bar",
        "unexpected redaction: \(redacted)"
    )
    try expect(!redacted.contains("SECRET_TOKEN_12345"), "token leaked")

    let embedded = "Link: \"https://sso.example.com/scanCallBack?key=xyz987\""
    try expect(
        URLValidator.redactSensitive(embedded) == "Link: \"https://sso.example.com/scanCallBack?key=<redacted:len6>\"",
        "embedded redaction mismatch"
    )

    let oauth = "https://open.weixin.qq.com/connect/oauth2/authorize?code=SECRET_CODE&state=MYSTATE1&token=TOK123"
    let redactedOAuth = URLValidator.redactSensitive(oauth)
    try expect(
        !redactedOAuth.contains("SECRET_CODE") && !redactedOAuth.contains("MYSTATE1") && !redactedOAuth.contains("TOK123"),
        "OAuth query params leaked: \(redactedOAuth)"
    )
}

runTest("qrScannerSyntheticRoundTrip") {
    let payload = "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=UNIT_TEST_TOKEN_98765"
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
        throw AssertionFailure(description: "CIQRCodeGenerator unavailable")
    }
    filter.setValue(payload.data(using: .utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")

    guard let outputImage = filter.outputImage else {
        throw AssertionFailure(description: "Failed to generate QR CIImage")
    }

    let scale: CGFloat = 10.0
    let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let ciContext = CIContext()
    guard let qrCG = ciContext.createCGImage(scaled, from: scaled.extent) else {
        throw AssertionFailure(description: "Failed to render scaled QR CGImage")
    }

    let quietZone = 40
    let width = qrCG.width + quietZone * 2
    let height = qrCG.height + quietZone * 2
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw AssertionFailure(description: "Failed to create CGContext")
    }

    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.interpolationQuality = .none
    ctx.draw(qrCG, in: CGRect(x: quietZone, y: quietZone, width: qrCG.width, height: qrCG.height))

    guard let paddedCG = ctx.makeImage() else {
        throw AssertionFailure(description: "Failed to create padded CGImage")
    }

    let decoded = try QRScanner.decodeQR(from: paddedCG)
    try expect(decoded.first == payload, "decoded mismatch: \(decoded)")

    let validation = URLValidator.validate(decoded[0])
    try expect(validation.isValid, "decoded URL failed validation")
    try expect(validation.keyLength == "UNIT_TEST_TOKEN_98765".count, "decoded keyLength mismatch")
}

runTest("focusGuardCompare") {
    let base = EnvironmentSnapshot(
        frontmostBundleID: "com.google.Chrome",
        frontmostPID: 100,
        mouseLocation: CGPoint(x: 500, y: 500),
        pasteboardChangeCount: 42
    )

    let clean = FocusGuard.compare(before: base, after: base)
    try expect(clean.isClean, "clean snapshot should be clean")
    try expect(!clean.focusChanged, "focus should not change")
    try expect(!clean.pasteboardChanged, "pasteboard should not change")
    try expect(abs(clean.mouseMovedDistance) < 0.001, "mouse distance should be 0")

    let focusDiff = FocusGuard.compare(
        before: base,
        after: EnvironmentSnapshot(
            frontmostBundleID: "com.tencent.WeWorkMac",
            frontmostPID: 200,
            mouseLocation: CGPoint(x: 500, y: 500),
            pasteboardChangeCount: 42
        )
    )
    try expect(!focusDiff.isClean && focusDiff.focusChanged, "focus change should be detected")

    let mouseDiff = FocusGuard.compare(
        before: base,
        after: EnvironmentSnapshot(
            frontmostBundleID: "com.google.Chrome",
            frontmostPID: 100,
            mouseLocation: CGPoint(x: 505, y: 500),
            pasteboardChangeCount: 42
        )
    )
    try expect(!mouseDiff.isClean && abs(mouseDiff.mouseMovedDistance - 5.0) < 0.001, "mouse move should be detected")

    let pbDiff = FocusGuard.compare(
        before: base,
        after: EnvironmentSnapshot(
            frontmostBundleID: "com.google.Chrome",
            frontmostPID: 100,
            mouseLocation: CGPoint(x: 500, y: 500),
            pasteboardChangeCount: 43
        )
    )
    try expect(!pbDiff.isClean && pbDiff.pasteboardChanged, "pasteboard change should be detected")
}

runTest("focusGuardSpaceChangeObserverAndCompare") {
    let base = EnvironmentSnapshot(frontmostBundleID: "com.google.Chrome", frontmostPID: 100, mouseLocation: CGPoint(x: 500, y: 500), pasteboardChangeCount: 42)
    let center = NotificationCenter()
    func post(_ times: Int = 1) { for _ in 0..<times { center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) } }

    let unobserved = FocusGuard.compare(before: base, after: base)
    try expect(unobserved.isClean && unobserved.spaceChangeCount == nil, "default compare must stay clean with nil spaceChangeCount")

    let obs0 = SpaceChangeObserver(notificationCenter: center)
    let diff0 = FocusGuard.compare(before: base, after: base, spaceChangeCount: obs0.stop())
    try expect(diff0.isClean && diff0.spaceChangeCount == 0, "zero observed space changes should stay clean")

    let obsSwitch = SpaceChangeObserver(notificationCenter: center)
    post()
    center.post(name: Notification.Name("com.local.WeComLoginHelper.unrelated"), object: nil)
    post()
    let countSwitch = obsSwitch.stop()
    post()
    let diffSwitch = FocusGuard.compare(before: base, after: base, spaceChangeCount: countSwitch)
    try expect(countSwitch == 2 && obsSwitch.stop() == 2 && !diffSwitch.isClean && !diffSwitch.focusChanged && !diffSwitch.pasteboardChanged && abs(diffSwitch.mouseMovedDistance) < 0.001 && diffSwitch.spaceChangeCount == 2, "round-trip space switch must dirty diff and freeze after stop")

    let obs1 = SpaceChangeObserver(notificationCenter: center)
    post()
    let first = obs1.stop()
    post()
    let obs2 = SpaceChangeObserver(notificationCenter: center)
    try expect(first == 1 && obs2.stop() == 0, "sequential runs must stay isolated")

    let obsA = SpaceChangeObserver(notificationCenter: center)
    let obsB = SpaceChangeObserver(notificationCenter: center)
    post()
    let countA = obsA.stop()
    post()
    try expect(countA == 1 && obsB.stop() == 2, "stopping one observer must not remove another")
}

runTest("confirmPageParserDefaultWeComOAuth") {
    let loadingPage = ConfirmPageSnapshot(
        url: "https://open.work.weixin.qq.com/wwopen/sso/qrConnect",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: ["企业微信登录"],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(loadingPage) == .loading, "Default WeCom page without confirm button should stay loading")

    let readyPage = ConfirmPageSnapshot(
        url: "https://open.work.weixin.qq.com/wwopen/sso/confirm",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: ["内部门户登录确认", "取消"],
        buttonTitles: ["确认登录"]
    )
    try expect(ConfirmPageParser.evaluate(readyPage) == .valid(systemPrompt: "内部门户登录确认"), "Default WeCom confirm page should be valid")
}

runTest("confirmPageParserValidSystems") {
    let snapOA = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["OA 系统登录确认", "取消登录"],
        buttonTitles: ["登录"]
    )
    try expect(ConfirmPageParser.evaluate(snapOA, policy: examplePolicy) == .valid(systemPrompt: "OA 系统登录确认"), "OA confirm page should be valid")

    let snapBI = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize?from=bi",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["BI 报表系统登录确认", "取消登录"],
        buttonTitles: ["登录"]
    )
    try expect(ConfirmPageParser.evaluate(snapBI, policy: examplePolicy) == .valid(systemPrompt: "BI 报表系统登录确认"), "Other internal system should be valid")
}

runTest("confirmPageParserErrorPages") {
    let err1 = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["参数错误"],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(err1, policy: examplePolicy) == .errorPage(message: "参数错误"), "参数错误 should return errorPage")

    let err2 = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["二维码已过期，请刷新重试"],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(err2, policy: examplePolicy) == .errorPage(message: "二维码已过期，请刷新重试"), "已过期 should return errorPage")
}

runTest("confirmPageParserErrorOrderAndOAuthHost") {
    let oauthUnloadedError = ConfirmPageSnapshot(
        url: "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?state=abc",
        webAreaDescription: "",
        isLoaded: false,
        staticTexts: ["  二维码已过期，请刷新重试  "],
        buttonTitles: []
    )
    try expect(
        ConfirmPageParser.evaluate(oauthUnloadedError, policy: examplePolicy) == .errorPage(message: "二维码已过期，请刷新重试"),
        "WeCom OAuth host error should return errorPage even when not trusted and unloaded"
    )

    let trustedUnloadedError = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: false,
        staticTexts: ["授权失败"],
        buttonTitles: []
    )
    try expect(
        ConfirmPageParser.evaluate(trustedUnloadedError, policy: examplePolicy) == .errorPage(message: "授权失败"),
        "Trusted host error should return errorPage even when unloaded"
    )

    let untrustedError = ConfirmPageSnapshot(
        url: "https://evil.other.com/page",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: ["参数错误"],
        buttonTitles: []
    )
    if case .unrecognized = ConfirmPageParser.evaluate(untrustedError, policy: examplePolicy) {
        // expected
    } else {
        throw AssertionFailure(description: "Untrusted non-OAuth host with error keyword must be unrecognized, not errorPage")
    }

    let emptyUrlError = ConfirmPageSnapshot(
        url: "",
        webAreaDescription: "",
        isLoaded: false,
        staticTexts: ["参数错误"],
        buttonTitles: []
    )
    try expect(
        ConfirmPageParser.evaluate(emptyUrlError, policy: examplePolicy) == .loading,
        "Empty URL with error keyword must stay loading"
    )

    let aboutBlankError = ConfirmPageSnapshot(
        url: "about:blank",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: ["参数错误"],
        buttonTitles: []
    )
    try expect(
        ConfirmPageParser.evaluate(aboutBlankError, policy: examplePolicy) == .loading,
        "about:blank with error keyword must stay loading"
    )
}

runTest("confirmPageParserUntrustedURL") {
    let snap = ConfirmPageSnapshot(
        url: "https://evil.other.com/phish",
        webAreaDescription: "登录",
        isLoaded: true,
        staticTexts: ["OA 系统登录确认", "取消登录"],
        buttonTitles: ["登录"]
    )
    if case .unrecognized = ConfirmPageParser.evaluate(snap, policy: examplePolicy) {
        // expected
    } else {
        throw AssertionFailure(description: "Untrusted URL must be unrecognized")
    }
}

runTest("confirmPageParserLoadingAndTransientStates") {
    let snap = ConfirmPageSnapshot(
        url: "",
        webAreaDescription: "",
        isLoaded: false,
        staticTexts: [],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(snap, policy: examplePolicy) == .loading, "Empty unloaded snapshot should be loading")

    let aboutBlank = ConfirmPageSnapshot(
        url: "about:blank",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: [],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(aboutBlank, policy: examplePolicy) == .loading, "about:blank should be loading")

    let callbackRedirect = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanCallBack?key=UNIT_TEST",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: [],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(callbackRedirect, policy: examplePolicy) == .loading, "Callback redirect should be loading")

    let domPending = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["OA 系统登录确认"],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(domPending, policy: examplePolicy) == .loading, "Auth page without buttons yet should be loading")

    let callbackError = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanCallBack?key=UNIT_TEST",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: ["参数错误"],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(callbackError, policy: examplePolicy) == .errorPage(message: "参数错误"), "Error on callback should return errorPage")
}

runTest("stealthReportIsStealthClean") {
    let clean = StealthReport(
        weComActivatedEvents: 0,
        weComShownEvents: 0,
        windowCreatedEvents: 1,
        suppressionsApplied: 1,
        maxOnScreenWindowsDuringHidden: 0
    )
    try expect(clean.isStealthClean, "Zero activations and zero on-screen windows should be stealth clean")

    let flashed = StealthReport(
        weComActivatedEvents: 1,
        weComShownEvents: 1,
        windowCreatedEvents: 1,
        suppressionsApplied: 1,
        maxOnScreenWindowsDuringHidden: 1
    )
    try expect(!flashed.isStealthClean, "Activation or on-screen window should mark stealth dirty")
}

runTest("confirmPageParserOAuthRedirectAndVariants") {
    let weixinHop = ConfirmPageSnapshot(
        url: "https://open.weixin.qq.com/connect/oauth2/authorize?appid=ww123&code=abc",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: [],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(weixinHop, policy: examplePolicy) == .loading, "Weixin OAuth hop should be loading")

    let workHop = ConfirmPageSnapshot(
        url: "https://open.work.weixin.qq.com/wwopen/sso/3rd_qrConnect?state=xyz",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: [],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(workHop, policy: examplePolicy) == .loading, "Work Weixin OAuth hop should be loading")

    let portalIntermediate = ConfirmPageSnapshot(
        url: "https://portal.example.com/auth/callback",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: [],
        buttonTitles: []
    )
    try expect(ConfirmPageParser.evaluate(portalIntermediate, policy: examplePolicy) == .loading, "Intermediate *.example.com hop should be loading")

    let variantConfirm = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["内部工作台授权确认", "取消"],
        buttonTitles: ["确认登录"]
    )
    try expect(
        ConfirmPageParser.evaluate(variantConfirm, policy: examplePolicy) == .valid(systemPrompt: "内部工作台授权确认"),
        "Variant confirm button should be valid"
    )
}

runTest("confirmPageParserConfirmButtonWithoutCancel") {
    let assistantConfirm = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["内部审批助手"],
        buttonTitles: ["确认"]
    )
    try expect(
        ConfirmPageParser.evaluate(assistantConfirm, policy: examplePolicy) == .valid(systemPrompt: "内部审批助手"),
        "System-name-only confirm page on trusted confirm path should be valid"
    )

    let corpPolicy = ConfirmPagePolicy(trustedHosts: ["auth.corp.example"])
    let realPage = ConfirmPageSnapshot(
        url: "https://auth.corp.example/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["内部管理助手"],
        buttonTitles: ["确认"]
    )
    try expect(
        ConfirmPageParser.evaluate(realPage, policy: corpPolicy) == .valid(systemPrompt: "内部管理助手"),
        "Real scanQRCodeAuthorize page with system name only should be valid"
    )

    let explicitAssistantConfirm = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["内部审批助手登录确认"],
        buttonTitles: ["确认"]
    )
    try expect(
        ConfirmPageParser.evaluate(explicitAssistantConfirm, policy: examplePolicy) == .valid(systemPrompt: "内部审批助手登录确认"),
        "Explicit login prompt with single confirm button and no cancel should be valid"
    )
}

runTest("hotKeySpecDisplayAndValidation") {
    let def = HotKeySpec.defaultShortcut
    try expect(def.displayString == "⌥⇧L", "default displayString should be ⌥⇧L, got \(def.displayString)")
    try expect(def.validationError() == nil, "default shortcut should be valid")
    try expect(def.cautionHint == nil, "default shortcut should not have caution hint")

    let ctrlOptA = HotKeySpec(keyCode: 0, carbonModifiers: 0x1800)
    try expect(ctrlOptA.displayString == "⌃⌥A", "expected ⌃⌥A, got \(ctrlOptA.displayString)")
    try expect(ctrlOptA.validationError() == nil, "⌃⌥A should be valid")

    // Snipaste-style permissive rules: bare keys, Shift+key, and Cmd+letter are allowed
    let bareKey = HotKeySpec(keyCode: 0, carbonModifiers: 0)
    try expect(bareKey.validationError() == nil, "bare key should be allowed in Snipaste style")
    try expect(bareKey.cautionHint != nil, "bare printable key should carry non-blocking caution hint")

    let shiftA = HotKeySpec(keyCode: 0, carbonModifiers: UInt32(shiftKey))
    try expect(shiftA.validationError() == nil, "Shift+A should be allowed")

    let cmdQ = HotKeySpec(keyCode: 12, carbonModifiers: 0x0100)
    try expect(cmdQ.validationError() == nil, "⌘Q should be allowed")
    try expect(cmdQ.cautionHint != nil, "⌘Q should carry non-blocking caution hint")

    let cmdShiftQ = HotKeySpec(keyCode: 12, carbonModifiers: 0x0300)
    try expect(cmdShiftQ.validationError() == nil, "⌘⇧Q should be allowed")

    let cmdC = HotKeySpec(keyCode: 8, carbonModifiers: 0x0100)
    try expect(cmdC.validationError() == nil, "⌘C should be allowed")

    let cmdShiftK = HotKeySpec(keyCode: 40, carbonModifiers: 0x0300)
    try expect(cmdShiftK.displayString == "⇧⌘K", "expected ⇧⌘K, got \(cmdShiftK.displayString)")
    try expect(cmdShiftK.validationError() == nil, "⇧⌘K should be valid")

    // Only bare Escape is reserved for cancel
    let bareEsc = HotKeySpec(keyCode: UInt32(kVK_Escape), carbonModifiers: 0)
    try expect(bareEsc.validationError() != nil, "bare Esc must remain reserved")

    // Extended keyboard labels
    try expect(HotKeySpec.keyLabel(for: UInt32(kVK_F19)) == "F19", "F19 label mismatch")
    try expect(HotKeySpec.keyLabel(for: UInt32(kVK_ANSI_Keypad5)) == "Num5", "Keypad5 label mismatch")
    try expect(HotKeySpec.keyLabel(for: UInt32(kVK_LeftArrow)) == "←", "Left arrow label mismatch")

    // Double-tap modifier Codable round-trip & legacy JSON backward compatibility
    let dt = HotKeySpec(doubleTapModifier: .option)
    try expect(dt.isDoubleTapModifier && dt.displayString == "双击 ⌥", "double tap display mismatch")
    try expect(dt.validationError() == nil && dt.cautionHint == nil, "double tap should be valid with no caution hint")
    let encoded = try JSONEncoder().encode(dt)
    let decoded = try JSONDecoder().decode(HotKeySpec.self, from: encoded)
    try expect(decoded == dt, "double tap Codable round-trip failed")

    let legacyJSON = #"{"keyCode":37,"carbonModifiers":2560}"#.data(using: .utf8)!
    let legacyDecoded = try JSONDecoder().decode(HotKeySpec.self, from: legacyJSON)
    try expect(legacyDecoded == HotKeySpec.defaultShortcut && !legacyDecoded.isDoubleTapModifier, "legacy JSON decode failed")
}

runTest("customAllowedHostsSeparationFromConfirmPolicy") {
    let customHosts: Set<String> = ["sso.custom.local"]
    let ok = URLValidator.validate("https://sso.custom.local/scanCallBack?key=CUSTOM123", allowedHosts: customHosts)
    try expect(ok.isValid, "Custom allowed host should pass URLValidator")

    let bad = URLValidator.validate("https://evil.other.com/scanCallBack?key=CUSTOM123", allowedHosts: customHosts)
    try expect(!bad.isValid, "Unlisted host should still be rejected")

    // Custom QR callback host must NOT automatically widen default ConfirmPageParser trust
    let untrustedConfirm = ConfirmPageSnapshot(
        url: "https://sso.custom.local/authorize",
        webAreaDescription: "",
        isLoaded: true,
        staticTexts: ["内部系统登录确认"],
        buttonTitles: ["确认"]
    )
    if case .unrecognized = ConfirmPageParser.evaluate(untrustedConfirm) {
        // expected
    } else {
        throw AssertionFailure(description: "Default ConfirmPageParser must reject unlisted custom host")
    }
}

runTest("urlValidatorStrictBoundaries") {
    let hosts: Set<String> = ["sso.example.com"]
    try expect(!URLValidator.validate("https://sso.example.com/scanCallBack?key=a&key=b", allowedHosts: hosts).isValid, "duplicate key must fail")
    try expect(!URLValidator.validate("https://sso.example.com/scanCallBack?key=%20%20", allowedHosts: hosts).isValid, "whitespace key must fail")
    try expect(!URLValidator.validate("https://user@sso.example.com/scanCallBack?key=abc", allowedHosts: hosts).isValid, "userinfo must fail")
    try expect(!URLValidator.validate("https://sso.example.com:8443/scanCallBack?key=abc", allowedHosts: hosts).isValid, "non-443 port must fail")
}

runTest("qrScannerRejectsMultipleQRCodes") {
    func renderQR(_ text: String) throws -> CGImage {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            throw AssertionFailure(description: "CIQRCodeGenerator unavailable")
        }
        filter.setValue(text.data(using: .utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage else { throw AssertionFailure(description: "no outputImage") }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else {
            throw AssertionFailure(description: "createCGImage failed")
        }
        return cg
    }

    let qr1 = try renderQR("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=QR_ONE_11111")
    let qr2 = try renderQR("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=QR_TWO_22222")
    let pad = 40
    let gap = 60
    let totalW = pad * 2 + qr1.width + gap + qr2.width
    let totalH = pad * 2 + max(qr1.height, qr2.height)
    guard let ctx = CGContext(
        data: nil,
        width: totalW,
        height: totalH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw AssertionFailure(description: "CGContext failed")
    }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
    ctx.interpolationQuality = .none
    ctx.draw(qr1, in: CGRect(x: pad, y: pad, width: qr1.width, height: qr1.height))
    ctx.draw(qr2, in: CGRect(x: pad + qr1.width + gap, y: pad, width: qr2.width, height: qr2.height))
    guard let combined = ctx.makeImage() else { throw AssertionFailure(description: "makeImage failed") }

    do {
        _ = try QRScanner.decodeSingleQR(from: combined)
        throw AssertionFailure(description: "decodeSingleQR must reject 2 QR codes")
    } catch let err as QRScannerError {
        try expect(err == .multipleQRCodesFound(2), "expected multipleQRCodesFound(2), got \(err)")
    }
}

runTest("confirmPageParserStrictGuards") {
    let notLoaded = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: false,
        staticTexts: ["OA 系统登录确认"],
        buttonTitles: ["登录"]
    )
    try expect(ConfirmPageParser.evaluate(notLoaded, policy: examplePolicy) == .loading, "Unloaded page must stay loading")

    let multiBtn = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["OA 系统登录确认"],
        buttonTitles: ["登录", "确认"]
    )
    if case .ambiguous = ConfirmPageParser.evaluate(multiBtn, policy: examplePolicy) {
        // expected
    } else {
        throw AssertionFailure(description: "Multiple confirm buttons must be ambiguous")
    }

    let missingPrompt = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["取消登录"],
        buttonTitles: ["登录"]
    )
    try expect(
        ConfirmPageParser.evaluate(missingPrompt, policy: examplePolicy) == .valid(systemPrompt: "扫码认证"),
        "Trusted confirm page with cancel label only should fall back to webAreaDescription"
    )

    let negativeWarning = ConfirmPageSnapshot(
        url: "https://sso.example.com/scanQRCodeAuthorize",
        webAreaDescription: "扫码认证",
        isLoaded: true,
        staticTexts: ["内部管理助手", "请勿确认"],
        buttonTitles: ["确认"]
    )
    if case .unrecognized = ConfirmPageParser.evaluate(negativeWarning, policy: examplePolicy) {
        // expected
    } else {
        throw AssertionFailure(description: "Page containing negative warning phrase must be unrecognized")
    }
}

func makeQRImage(_ payloads: [String]) throws -> CGImage {
    let pad = 40
    let gap = 50
    var qrs: [CGImage] = []
    let ciContext = CIContext()
    for p in payloads {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else {
            throw AssertionFailure(description: "CIQRCodeGenerator unavailable")
        }
        filter.setValue(p.data(using: .utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage else { throw AssertionFailure(description: "no outputImage") }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent) else {
            throw AssertionFailure(description: "createCGImage failed")
        }
        qrs.append(cg)
    }

    let totalW = max(200, pad * 2 + qrs.reduce(0) { $0 + $1.width } + max(0, qrs.count - 1) * gap)
    let totalH = max(200, pad * 2 + (qrs.map(\.height).max() ?? 100))
    guard let ctx = CGContext(
        data: nil,
        width: totalW,
        height: totalH,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw AssertionFailure(description: "CGContext failed")
    }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
    ctx.interpolationQuality = .none
    var curX = pad
    for cg in qrs {
        ctx.draw(cg, in: CGRect(x: curX, y: pad, width: cg.width, height: cg.height))
        curX += cg.width + gap
    }
    guard let img = ctx.makeImage() else { throw AssertionFailure(description: "makeImage failed") }
    return img
}

runTest("urlValidatorKnownLoginPathsAndStrictParams") {
    let weCom: Set<String> = ["open.work.weixin.qq.com"]
    let sso: Set<String> = ["sso.example.com"]
    let validCases: [(String, Set<String>, Int)] = [
        ("https://sso.example.com/oa/scanCallBack?b=2&key=SELF_KEY_123&a=1", sso, 12),
        ("https://sso.example.com/corp/v2/scanCallBack?key=NESTED_KEY", sso, 10),
        ("https://sso.example.com/corp/login?token=TOK_123456", sso, 10),
        ("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?appid=ww123&key=WK_987", weCom, 6)
    ]
    for (raw, hosts, len) in validCases {
        let res = URLValidator.validate(raw, allowedHosts: hosts)
        try expect(res.isValid && res.keyLength == len && res.url?.absoluteString == raw, "valid URL rejected or rewritten: \(raw)")
    }
    let badURLs: [(String, Set<String>)] = [
        ("https://open.work.weixin.qq.com/news/42", weCom),
        ("https://open.work.weixin.qq.com/news?key=abc", weCom),
        ("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?code=abc", weCom),
        ("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?state=abc", weCom),
        ("https://open.work.weixin.qq.com/prefix/wwopen/sso/qrConnect?key=abc", weCom),
        ("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=a&KEY=b", weCom),
        ("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?KEY=abc", weCom),
        ("https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=a%20b", weCom),
        ("https://sso.example.com/scanCallBack?code=abc", sso),
        ("https://sso.example.com/scanCallBack/extra?key=abc", sso),
        ("https://sso.example.com/my-scanCallBack?key=abc", sso),
        ("https://sso.example.com/news/../scanCallBack?key=abc", sso),
        ("https://sso.example.com/oa%2F..%2FscanCallBack?key=abc", sso),
        ("https://sso.example.com/oa//scanCallBack?key=abc", sso),
        ("https://sso.example.com/scanCallBack/?key=abc", sso),
        ("https://sso.example.com/login?key=abc", sso),
        ("https://*.example.com/login?token=abc", ["*.example.com"])
    ]
    for (raw, hosts) in badURLs {
        try expect(!URLValidator.validate(raw, allowedHosts: hosts).isValid, "must reject: \(raw)")
    }
    try expect(!URLValidator.validate("https://sso.example.com/scanCallBack?key=abc", allowedHosts: sso, requiredPathPrefix: "/scanCall").isValid, "prefix must match whole segment")
    try expect(!URLValidator.hostMatches("*.example.com", allowedPatterns: ["*.example.com"]), "must reject literal wildcard host")
}

runTest("selectionRouterRejectsNonLoginQRCodesAndProtectsTrustEntry") {
    let allowed: Set<String> = ["open.work.weixin.qq.com", "sso.example.com"]
    let normal = [
        "https://open.work.weixin.qq.com/news/42",
        "https://open.work.weixin.qq.com/news?key=S1",
        "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?code=S2",
        "https://other.example.org/news/42",
        "https://other.example.org/docs?code=S3&state=OK",
        "https://other.example.org/scanCallBack?key=a&key=b"
    ]
    for p in normal {
        let route = SelectionRouter.classify(cgImage: try makeQRImage([p]), allowedHosts: allowed)
        try expect(route == .normalImage, "non-login QR must be normalImage: \(p), got \(route)")
    }
    let unlisted = "https://other.example.org/oa/scanCallBack?b=2&key=SECRET_6&a=1"
    if case .unlistedQR(let url, let host, let redacted) = SelectionRouter.classify(cgImage: try makeQRImage([unlisted]), allowedHosts: allowed) {
        try expect(url == unlisted && host == "other.example.org" && !redacted.contains("SECRET_6"), "unlistedQR mismatch")
    } else {
        throw AssertionFailure(description: "valid unlisted login QR should route to unlistedQR")
    }
    let selfHosted = "https://sso.example.com/oa/scanCallBack?b=2&key=SELF_7&a=1"
    try expect(SelectionRouter.classify(cgImage: try makeQRImage([selfHosted]), allowedHosts: allowed) == .weComLogin(url: selfHosted, host: "sso.example.com"), "self-hosted QR should route to weComLogin")
}

runTest("confirmPageParserRejectsSettingsAndSpoofingAndKeepsValidConfirm") {
    let mock = MockWeComBackend()
    do {
        _ = try WeComFlowEngine.execute(url: "https://open.work.weixin.qq.com/news/42", options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "engine must reject /news/42")
    } catch WeComDriverError.invalidURL {
        try expect(mock.selectCount == 0 && mock.writeCount == 0 && mock.returnCount == 0 && mock.linkPressCount == 0 && mock.confirmPressCount == 0, "engine must not touch WeCom")
    }
    func snap(_ url: String, desc: String = "", texts: [String], buttons: [String]) -> ConfirmPageSnapshot {
        ConfirmPageSnapshot(url: url, webAreaDescription: desc, isLoaded: true, staticTexts: texts, buttonTitles: buttons)
    }
    let ssoPolicy = ConfirmPagePolicy(trustedHosts: ["sso.example.com"])
    let rejects: [(String, ConfirmPageSnapshot, ConfirmPagePolicy)] = [
        ("preferences save", snap("https://sso.example.com/preferences", texts: ["是否保存设置"], buttons: ["确认", "取消"]), ssoPolicy),
        ("preferences spoofed desc", snap("https://sso.example.com/preferences", desc: "扫码认证", texts: ["是否保存设置"], buttons: ["确认", "取消"]), examplePolicy),
        ("query+desc spoof", snap("https://sso.example.com/preferences?next=/scanQRCodeAuthorize", desc: "扫码认证", texts: ["OA 系统登录确认"], buttons: ["确认登录"]), examplePolicy),
        ("save on confirm path", snap("https://sso.example.com/scanQRCodeAuthorize", texts: ["是否保存设置"], buttons: ["确认", "取消"]), ssoPolicy),
        ("conflict prompt", snap("https://sso.example.com/scanQRCodeAuthorize", texts: ["OA 系统登录确认", "是否保存设置"], buttons: ["确认"]), ssoPolicy),
        ("conflict button", snap("https://sso.example.com/scanQRCodeAuthorize", texts: ["OA 系统登录确认"], buttons: ["确认", "保存"]), ssoPolicy),
        ("negated prompt", snap("https://sso.example.com/scanQRCodeAuthorize", texts: ["请勿确认登录"], buttons: ["确认登录"]), ssoPolicy),
        ("do not login prompt", snap("https://sso.example.com/scanQRCodeAuthorize", texts: ["内部管理助手", "不要登录"], buttons: ["确认"]), ssoPolicy),
        ("suffix path", snap("https://sso.example.com/scanQRCodeAuthorize/extra", texts: ["OA 系统登录确认"], buttons: ["确认登录"]), ssoPolicy),
        ("prefix path", snap("https://sso.example.com/oa/scanQRCodeAuthorize", texts: ["OA 系统登录确认"], buttons: ["确认登录"]), ssoPolicy),
        ("traversal path", snap("https://sso.example.com/news/../scanQRCodeAuthorize", texts: ["OA 系统登录确认"], buttons: ["确认登录"]), ssoPolicy),
        ("wwopen prefix", snap("https://open.work.weixin.qq.com/p/wwopen/sso/confirm", texts: ["内部门户登录确认"], buttons: ["确认登录"]), ConfirmPagePolicy()),
        ("button on callback", snap("https://sso.example.com/scanCallBack?key=U", texts: ["OA 系统登录确认"], buttons: ["确认"]), ssoPolicy)
    ]
    for (name, s, p) in rejects {
        let v = ConfirmPageParser.evaluate(s, policy: p)
        if case .unrecognized = v { } else { throw AssertionFailure(description: "\(name) must be unrecognized, got \(v)") }
    }
    if case .ambiguous = ConfirmPageParser.evaluate(snap("https://sso.example.com/scanQRCodeAuthorize", texts: ["请确认登录 OA 系统"], buttons: ["  确认  ", "确认登录"]), policy: ssoPolicy) { } else {
        throw AssertionFailure(description: "trimmed duplicate buttons must be ambiguous")
    }
    try expect(ConfirmPageParser.evaluate(snap("https://open.work.weixin.qq.com/wwopen/sso/confirm", texts: ["请确认登录内部系统", "取消"], buttons: ["允许登录"])) == .valid(systemPrompt: "请确认登录内部系统"), "valid wwopen confirm failed")
    try expect(ConfirmPageParser.evaluate(snap("https://sso.example.com/scanQRCodeAuthorize?from=oa", texts: ["内部系统授权确认", "取消"], buttons: ["确认授权"]), policy: ssoPolicy) == .valid(systemPrompt: "内部系统授权确认"), "valid scanQRCodeAuthorize failed")
    try expect(ConfirmPageParser.evaluate(snap("https://sso.example.com/preferences", texts: ["参数错误"], buttons: []), policy: ssoPolicy) == .errorPage(message: "参数错误"), "error page must stay errorPage")
}

final class MockWeComBackend: WeComFlowBackend {
    var chatMatches: (Int, Bool) = (1, false)
    var selectSucceeds = true
    var focusAvailable = true
    var visibilityConfirmed = true
    var currentHeader = "其他同事"
    var composeText = ""
    var composeHasAttachments = false
    var preExistingLinks = 0
    var baselineReadFails = false
    var linkAppearsAfterReturn = true
    var confirmCandidates: [ConfirmWindowCandidate] = [
        ConfirmWindowCandidate(id: "win-1", verdict: .valid(systemPrompt: "OA 系统登录确认"), hasLoginButton: true)
    ]
    var pendingPolls: [[ConfirmWindowCandidate]] = []
    var pollCount = 0
    var completionResult: ConfirmCompletionResult = .completed
    var simulateUserSwitchedChatDuringRun = false

    var selectCount = 0
    var writeCount = 0
    var returnCount = 0
    var linkPressCount = 0
    var confirmPressCount = 0
    var closeCount = 0
    var restoreCount = 0
    var revealCount = 0
    var bubbleDiagCount = 0
    var stopStealthCount = 0
    var restoredHeader: String?
    var headerCheckCount = 0
    var lifecycleEvents: [String] = []
    var simulatedTakeoverReason: UserTakeoverReason?
    var markedTakeoverReasons: [UserTakeoverReason] = []
    var onWriteCompose: (() throws -> Void)?
    var onHasNewMessageLink: (() -> Void)?
    var onPollConfirm: ((Int) -> Void)?
    var onWaitCompletion: (() -> Void)?
    var onCloseConfirmWindow: (() -> Void)?
    var onBeforeReveal: (() -> Void)?
    var onPostReturnFail: (() -> Void)?
    var postReturnSucceeds = true

    func prepareMainWindow(onProgress: ((String) -> Void)?) throws {
        guard visibilityConfirmed else { throw WeComDriverError.windowVisibilityUnconfirmed }
    }
    func locateChat(named: String) -> (matchCount: Int, currentHeaderMatches: Bool) { chatMatches }
    func selectChatAndVerifyHeader(named: String) -> Bool {
        selectCount += 1
        if selectSucceeds { currentHeader = named }
        return selectSucceeds
    }
    func isChatHeaderMatching(_ name: String) -> Bool {
        headerCheckCount += 1
        return currentHeader == name
    }
    func restorePreviousChatIfStillOn(expectedChat: String) -> Bool {
        guard currentHeader == expectedChat else { return false }
        restoreCount += 1
        lifecycleEvents.append("restore")
        if let restoredHeader { currentHeader = restoredHeader }
        return true
    }
    func inspectComposeBoxIfVisible() -> (text: String, hasAttachments: Bool)? { (composeText, composeHasAttachments) }
    func ensureComposeInputReady() throws -> (text: String, hasAttachments: Bool) { (composeText, composeHasAttachments) }
    func writeComposeTextAndVerify(_ text: String, expectedChat: String) throws {
        guard focusAvailable else { throw WeComDriverError.inputFocusUnavailable }
        writeCount += 1
        composeText = text
        try onWriteCompose?()
    }
    func countMatchingMessageLinks(url: String) -> Int? { baselineReadFails ? nil : preExistingLinks }
    func postReturnOnce() -> Bool {
        returnCount += 1
        guard postReturnSucceeds else {
            onPostReturnFail?()
            return false
        }
        if linkAppearsAfterReturn { preExistingLinks += 1 }
        return true
    }
    func hasNewMatchingMessageLink(url: String, previousCount: Int) -> Bool {
        onHasNewMessageLink?()
        return preExistingLinks > previousCount
    }
    func logMessageNotDetectedDiagnostics(expectedURL: String, preSendCount: Int) { bubbleDiagCount += 1 }
    func pressNewMessageLink(url: String, previousCount: Int) throws { linkPressCount += 1 }
    func pollNewConfirmWindows() -> [ConfirmWindowCandidate] {
        pollCount += 1
        onPollConfirm?(pollCount)
        return pendingPolls.isEmpty ? confirmCandidates : pendingPolls.removeFirst()
    }
    func pressConfirmButton(windowID: String) -> Bool {
        confirmPressCount += 1
        if simulateUserSwitchedChatDuringRun { currentHeader = "用户新切的群" }
        return true
    }
    func waitForConfirmCompletion(windowID: String) -> ConfirmCompletionResult {
        onWaitCompletion?()
        return completionResult
    }
    func closeConfirmWindow(windowID: String) -> Bool {
        closeCount += 1
        onCloseConfirmWindow?()
        return true
    }
    func revealForManualConfirm() {
        onBeforeReveal?()
        revealCount += 1
        lifecycleEvents.append("reveal")
    }
    func takeoverReason() -> UserTakeoverReason? { simulatedTakeoverReason }
    func markUserTakeover(_ reason: UserTakeoverReason) {
        markedTakeoverReasons.append(reason)
        lifecycleEvents.append("markTakeover")
        simulatedTakeoverReason = reason
    }
    func stopStealth() -> StealthReport? {
        stopStealthCount += 1
        lifecycleEvents.append("stopStealth")
        return nil
    }
    func sleepInterval(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: min(seconds, 0.005)) }
}

let validTestURL = "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=TEST_KEY_123456"

runTest("foregroundWeComUsesConfiguredHidingMode") {
    let app = NSRunningApplication.current
    for observeOnly in [false, true] {
        let guardObj = StealthGuard(weComPID: app.processIdentifier, previousFrontApp: app, observeOnly: observeOnly)
        try expect(guardObj.isHidingEnabled == !observeOnly, "starting in the foreground must not disable hiding")
    }
}

runTest("liveBackendAndGuardIgnoreActivityButKeepFirstTargetMismatch") {
    let app = NSRunningApplication.current
    let guardObj = StealthGuard(weComPID: app.processIdentifier, previousFrontApp: app)
    let backend = LiveWeComBackend(options: LoginOptions())
    for event: UserTakeoverReason in [.appActivated, .appUnhidden, .userInteracted, .windowSwitched] {
        guardObj.markUserTakeover(event)
        backend.markUserTakeover(event)
        try expect(!guardObj.hasUserTakenOver && backend.takeoverReason() == nil, "ignore \(event)")
    }
    for change: UserTakeoverReason in [.composeChanged, .chatSwitched] {
        guardObj.markUserTakeover(change)
        backend.markUserTakeover(change)
    }
    try expect(guardObj.userTakeoverReason == .composeChanged && backend.takeoverReason() == .composeChanged,
               "record the first actual change")
}

runTest("windowActivityDoesNotCancelOrRepeatLogin") {
    let mock = MockWeComBackend()
    mock.simulatedTakeoverReason = .appActivated
    mock.onWriteCompose = { [weak mock] in mock?.simulatedTakeoverReason = .userInteracted }
    mock.onHasNewMessageLink = { [weak mock] in mock?.simulatedTakeoverReason = .appUnhidden }
    mock.onPollConfirm = { [weak mock] _ in mock?.simulatedTakeoverReason = .windowSwitched }
    let report = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
    try expect(report.confirmed && !report.takeoverDetected && mock.markedTakeoverReasons.isEmpty,
               "window events alone must not interrupt login")
    try expect(mock.writeCount == 1 && mock.returnCount == 1 && mock.confirmPressCount == 1 &&
               mock.restoreCount == 1 && mock.stopStealthCount == 1, "complete each step once")
}

runTest("windowActivityCannotMaskWrongChatBeforeReturn") {
    let mock = MockWeComBackend()
    mock.onWriteCompose = { [weak mock] in
        mock?.simulatedTakeoverReason = .userInteracted
        mock?.currentHeader = "另一会话"
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "wrong chat must stop the send")
    } catch WeComDriverError.userTakeover {
        try expect(mock.markedTakeoverReasons == [.chatSwitched] && mock.returnCount == 0 &&
                   mock.restoreCount == 0, "use the actual header mismatch to stop before Return")
    }
}

runTest("recentLinksPreserveBaselineAndNewestOrder") {
    var visited: [Int] = []
    func links(_ row: Int) -> [Int] {
        visited.append(row)
        return row == 15 ? [150, 151] : [row]
    }
    let rows = Array(1...15)
    let all = WeComDriver.recentMatches(in: rows, matches: links)
    try expect(all == Array(4...14) + [150, 151], "baseline must count every link in the last 12 rows")
    visited = []
    let fresh = WeComDriver.recentMatches(in: rows, exceeding: 0, matches: links)
    try expect(visited == [15] && fresh.last == 151, "newest matching row should end the search")
    visited = []
    let repeated = WeComDriver.recentMatches(in: rows, exceeding: 2, matches: links)
    try expect(visited == [15, 14] && repeated.count == 3 && repeated.last == 151, "must exceed baseline and keep newest match")
    visited = []
    let unchanged = WeComDriver.recentMatches(in: rows, exceeding: 13, matches: links)
    try expect(visited.count == 12 && unchanged.count == 13, "unchanged links must not qualify as new")
    let absent = WeComDriver.recentMatches(in: rows, exceeding: 0) { $0 < 4 ? [$0] : [] }
    try expect(absent.isEmpty, "older matches outside the window must be ignored")
}

runTest("composeGraceOnlyCreditsStableMissingInput") {
    let start = ContinuousClock.now
    let partial = WeComDriver.composeGrace(since: start, now: start + .milliseconds(100))
    try expect(abs(partial - 0.15) < 0.0001, "lookup time must count toward the input grace period")
    try expect(WeComDriver.composeGrace(since: start, now: start + .milliseconds(300)) == 0, "do not wait twice")
    try expect(WeComDriver.composeGrace(since: nil, now: start + .seconds(1)) == 0.25, "fresh chat must keep the full wait")
}

runTest("menuCanArriveAfterChatHeaderWithoutPressingTwice") {
    var reads = 0
    let result: MenuModeToggleMatch<Int> = WeComDriver.waitForMenuModeToggle(
        find: { reads += 1; return reads == 3 ? .found(7) : .notFound },
        stop: { false }
    )
    try expect(result == .found(7) && reads == 3, "a loading chat can initially expose neither editor nor button")
}

runTest("menuRetryStopsOnEditorTakeoverOrUnsafeButton") {
    for state in [MenuModeToggleMatch<Int>.disabled, .ambiguous(2), .found(1)] {
        var reads = 0
        let result = WeComDriver.waitForMenuModeToggle(find: { reads += 1; return state }, stop: { false })
        try expect(result == state && reads == 1, "only a missing button may be polled")
    }
    var reads = 0
    let result: MenuModeToggleMatch<Int> = WeComDriver.waitForMenuModeToggle(
        find: { reads += 1; return .notFound }, stop: { reads > 0 }
    )
    try expect(result == .notFound && reads == 1, "stop polling if an editor appears or control passes to the user")
}

runTest("newMessagePollSkipsHistoryOnlyForFirstTwoMisses") {
    let rows = Array(1...15)
    var visited: [Int] = []
    func check(_ previous: Int, _ attempt: Int, _ hit: Int) -> [Int] {
        visited = []
        return WeComDriver.recentMatches(in: rows, exceeding: previous, pollAttempt: attempt) { row in
            visited.append(row)
            return row == hit ? [row] : []
        }
    }
    try expect(check(0, 0, 14).isEmpty && visited == [15], "first poll checks only newest row")
    try expect(check(0, 1, 15) == [15] && visited == [15], "new link should appear without scanning old rows")
    try expect(check(0, 2, 14) == [14] && visited == [15, 14], "fall back when another message arrives")
    try expect(check(0, 2, -1).isEmpty && visited.count == 12, "fallback must retain full search window")
    try expect(check(1, 0, 15).count == 1 && visited.count == 12, "old matching links require the full check")
}

runTest("conversationFastPathRequiresKnownTitleGeometry") {
    let cell = CGRect(x: 100, y: -900, width: 260, height: 64)
    let title = CGRect(x: 169, y: -888, width: 80, height: 20)
    func known(_ rect: CGRect, _ count: Int) -> Bool {
        WeComDriver.isStandardTitle(cell: cell, childCount: count, title: rect)
    }
    try expect(known(title, 5) && known(title, 7), "known offscreen rows should qualify")
    try expect(!known(title.offsetBy(dx: 0, dy: 20), 5), "preview is not a title")
    try expect(!known(title.offsetBy(dx: 100, dy: 0), 5), "time label is not a title")
    try expect(!known(title, 2) && !known(title, 8) && !known(.zero, 5), "unfamiliar rows must fall back")
}

runTest("conversationFastPathChecksEveryRowAndVerifiesCandidates") {
    var checked: [Int] = []
    let titles: [Int: String] = [0: "target", 1: "other", 3: "", 668: "target"]
    let matches = (0...668).filter { row in
        WeComDriver.matchesConversation("target", title: titles[row] ?? (row == 2 ? nil : "other")) {
            checked.append(row)
            return row == 0 || row == 668
        }
    }
    try expect(matches == [0, 668], "last offscreen duplicate must block sending")
    try expect(checked == [0, 2, 3, 668], "verify candidates, empty titles and unknown layouts")
    try expect(!WeComDriver.matchesConversation("target", title: "target") { false }, "candidate must survive full check")
}

runTest("scrollWaitDoesNotPollFullConversationList") {
    var scans = 0
    var reads = 0
    func scan() -> [Int] { scans += 1; return [] }
    let missed = WeComDriver.afterScroll(atTop: { reads += 1; return reads >= 2 }, stop: { false }, scan: scan)
    try expect(missed == [] && scans == 1 && reads >= 2, "a miss must not cause a second scan")
    let stopped = WeComDriver.afterScroll(atTop: { true }, stop: { true }, scan: scan)
    try expect(stopped == nil && scans == 1, "stop before scanning if interrupted")
}

runTest("scrollTimeoutScansOnceAndPreservesDuplicates") {
    var scans = 0
    let result = WeComDriver.afterScroll(atTop: { false }, stop: { false }) {
        scans += 1
        return [1, 669]
    }
    try expect(scans == 1 && result == [1, 669], "a delayed scrollbar must not repeat or truncate the scan")
}

runTest("controlPathRevalidatesLiveTreeAndSkipsTables") {
    var path: [Int]?
    var tree = [0: [1, 2], 1: [3], 2: [4]]
    var visited: [Int] = []
    func find() -> Int? {
        visited = []
        return AXHelper.findControl(0, maxDepth: 3, maxNodes: 10, path: &path, children: { tree[$0] ?? [] }) { node in
            visited.append(node)
            if node == 5 { return .skipChildren }
            return node == 4 ? .stop : .descend
        }
    }
    try expect(find() == 4 && path == [1, 0], "remember the matching path")
    try expect(find() == 4 && visited == [0, 2, 4], "revalidate each ancestor and the current leaf")
    tree[0] = [2, 5]
    tree[5] = [4]
    try expect(find() == 4 && path == [0, 0], "skip new table and rediscover a moved control")
    tree[2] = []
    try expect(find() == nil && path == nil, "detached controls cannot satisfy a guard")
}

runTest("conversationTitleIgnoresPreviewAndSkipsUnrelatedGeometry") {
    var reads = 0
    func y(_ index: Int) -> CGFloat? { reads += 1; return CGFloat(index) }
    let texts = [("preview", 20), ("title", 10)]
    try expect(!WeComDriver.primaryTitleMatches("absent", texts: texts, minY: y) && reads == 0, "unrelated rows must not query frames")
    try expect(!WeComDriver.primaryTitleMatches("preview", texts: texts, minY: y), "preview text must not select a chat")
    try expect(WeComDriver.primaryTitleMatches("title", texts: texts, minY: y), "topmost text must win regardless of traversal order")
}

runTest("primaryTitleMatchesNilFrameSafety") {
    let items: [(String, CGFloat?)] = [("title", 220), ("preview", nil), ("10:00", 245)]
    try expect(
        WeComDriver.primaryTitleMatches("title", texts: items, minY: { $0 }),
        "nil preview frame must not outrank title at positive y"
    )
    try expect(
        !WeComDriver.primaryTitleMatches("preview", texts: items, minY: { $0 }),
        "preview with nil frame must not be selected"
    )

    let allNil: [(String, CGFloat?)] = [("title", nil), ("preview", nil)]
    try expect(
        WeComDriver.primaryTitleMatches("title", texts: allNil, minY: { $0 }),
        "first text should match when all frames are nil"
    )
    try expect(
        !WeComDriver.primaryTitleMatches("preview", texts: allNil, minY: { $0 }),
        "second text must not match when all frames are nil"
    )
}

runTest("pickConversationTableIgnoresRightSidebarAndSupportsNarrowRail") {
    let win = CGRect(x: 454, y: 151, width: 1060, height: 640)
    let frames: [CGRect?] = [
        CGRect(x: 453, y: 224, width: 58, height: 524),  // narrow sidebar dx=-1
        CGRect(x: 514, y: 151, width: 252, height: 640), // conversation table dx=60
        CGRect(x: 766, y: 151, width: 450, height: 640), // message table width=450
        CGRect(x: 1313, y: 214, width: 202, height: 640) // right group member panel dx=859
    ]
    let picked = WeComDriver.pickConversationTableIndex(winFrame: win, tableFrames: frames)
    try expect(picked == 1, "must pick left conversation table at index 1, got \(String(describing: picked))")
}

runTest("flowEngineProceedsWhenHeaderAlreadyMatchesAndLeftListEmpty") {
    let mock = MockWeComBackend()
    mock.chatMatches = (0, true)
    mock.currentHeader = "文件传输助手"
    let report = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
    try expect(report.outcome == .submittedConfirmed && report.confirmed, "header-matched chat should succeed even when scrolled out of left list")
    try expect(mock.selectCount == 0 && mock.restoreCount == 0, "must not select or restore when already on target chat")

    let mockMissing = MockWeComBackend()
    mockMissing.chatMatches = (0, false)
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockMissing)
        throw AssertionFailure(description: "Expected conversationNotFound")
    } catch let err as WeComDriverError {
        try expect(err == .conversationNotFound("文件传输助手"), "unexpected error: \(err)")
    }
}

runTest("flowTimingContainsOnlyStageNamesAndNumbers") {
    let mock = MockWeComBackend()
    var lines: [String] = []
    _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock, onTiming: { lines.append($0) })
    let fields = lines.first?.split(separator: " ") ?? []
    try expect(lines.count == 1 && fields.map { $0.split(separator: "=").first! } ==
        ["prepare", "locate", "switchChat", "compose", "baseline", "send", "bubble", "open", "page", "confirm", "cleanup", "total", "spaceChanges"], "missing or unexpected timing fields")
    try expect(fields.dropLast().allSatisfy { Int($0.split(separator: "=").last ?? "") != nil }, "timings must contain only milliseconds")
    guard let spaceField = fields.last,
          let spaceValue = Int(spaceField.split(separator: "=").last ?? ""),
          spaceValue >= 0 else {
        throw AssertionFailure(description: "spaceChanges must be a non-negative integer count")
    }
    mock.composeText = "private draft"
    lines = []
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock, onTiming: { lines.append($0) })
        throw AssertionFailure(description: "expected draft refusal")
    } catch WeComDriverError.composeBoxNotEmpty {
        let failFields = lines.first?.split(separator: " ") ?? []
        try expect(
            lines.count == 1
                && failFields.contains(where: { $0.hasPrefix("compose=") })
                && failFields.contains(where: { $0.hasPrefix("total=") })
                && failFields.last.map { $0.hasPrefix("spaceChanges=") && Int($0.split(separator: "=").last ?? "") != nil } == true
                && !lines[0].contains("private")
                && !lines[0].contains("TEST_KEY"),
            "failed stage and spaceChanges must be recorded without sensitive values"
        )
    }
}

runTest("flowEngineSpaceChangeWiringAndDryRun") {
    let center = NotificationCenter()
    var lastTiming = ""
    func run(_ opts: LoginOptions = LoginOptions(), mock: MockWeComBackend = MockWeComBackend(), trigger: String? = nil, posts: Int = 0) throws -> LoginRunReport {
        var lines: [String] = []
        var posted = false
        defer { lastTiming = lines.count == 1 ? lines[0] : "" }
        return try WeComFlowEngine.execute(
            url: validTestURL, options: opts, backend: mock, onTiming: { lines.append($0) },
            onProgress: { msg in
                if !posted, let trigger, msg.contains(trigger) {
                    posted = true
                    for _ in 0..<posts { center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) }
                }
            }, spaceNotificationCenter: center
        )
    }
    let r0 = try run()
    try expect(r0.focusDiff.spaceChangeCount == 0 && lastTiming.hasSuffix(" spaceChanges=0"), "expected 0 space changes")
    let r2 = try run(trigger: "[1/6]", posts: 2)
    try expect(r2.focusDiff.spaceChangeCount == 2 && !r2.focusDiff.isClean && lastTiming.hasSuffix(" spaceChanges=2"), "mid-run changes must dirty report")
    center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    let rNext = try run()
    try expect(rNext.focusDiff.spaceChangeCount == 0 && lastTiming.hasSuffix(" spaceChanges=0"), "second run must start at 0")
    var manual = LoginOptions(); manual.autoConfirm = false
    let rManual = try run(manual, trigger: "[1/6]", posts: 1)
    try expect(rManual.outcome == .openedForManualConfirm && rManual.focusDiff.spaceChangeCount == 1 && !rManual.focusDiff.isClean && lastTiming.hasSuffix(" spaceChanges=1"), "manual confirm must report count")
    let failMock = MockWeComBackend(); failMock.composeText = "draft"
    do {
        _ = try run(mock: failMock, trigger: "[2/6]", posts: 1)
        throw AssertionFailure(description: "expected composeBoxNotEmpty")
    } catch WeComDriverError.composeBoxNotEmpty {
        try expect(lastTiming.hasSuffix(" spaceChanges=1"), "failure timing must report spaceChanges=1")
    }
    var dry = LoginOptions(); dry.dryRun = true
    let rDry = try run(dry, trigger: "[预览]", posts: 1)
    try expect(rDry.focusDiff.spaceChangeCount == nil && lastTiming.hasSuffix(" spaceChanges=unobserved"), "dryRun must report unobserved")
}

runTest("windowVisibilityTimeoutStopsBeforeChatSelection") {
    let mock = MockWeComBackend()
    mock.visibilityConfirmed = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "unverified visibility must stop the login")
    } catch WeComDriverError.windowVisibilityUnconfirmed {
        try expect(mock.selectCount == 0 && mock.writeCount == 0 && mock.returnCount == 0 &&
                   mock.linkPressCount == 0 && mock.confirmPressCount == 0, "timeout must not operate on any chat")
    }
}

runTest("windowHideCoalescesTimerAndObserverRequests") {
    let start = ContinuousClock.now
    var cycle = WindowHideCycle()
    var requests: [Int] = []
    for ms in stride(from: 0, through: 900, by: 30) {
        for _ in 0..<2 where cycle.request(visible: true, now: start + .milliseconds(ms)) {
            requests.append(ms)
        }
    }
    try expect(requests == [0, 300], "one initial hide and only one retry per continuous appearance")
}

runTest("windowHideStopsRetryAfterClearAndHandlesNewWindow") {
    let start = ContinuousClock.now
    var cycle = WindowHideCycle()
    let events = [(0, false), (1, true), (45, true), (95, false), (110, true), (200, false), (500, false)]
    let requests = events.compactMap { ms, visible in
        cycle.request(visible: visible, now: start + .milliseconds(ms)) ? ms : nil
    }
    try expect(requests == [1, 110], "skip hidden windows and react immediately to a new appearance")
}

runTest("minimizedWindowGetsMainFocusBeforeFirstHide") {
    for initiallyHidden in [false, true] {
        var hidden = initiallyHidden
        var main = false
        var sequence: [String] = []
        let ok = StealthGuard.restoreBeforeHiding(
            hiddenWhileSafelyMinimized: { hidden },
            clearHidden: { sequence.append("clear"); hidden = false },
            restore: { sequence.append("restore"); return !hidden },
            prepareFocus: { sequence.append("focus"); main = !hidden },
            hide: { sequence.append("hide"); hidden = true }
        )
        let expected = (initiallyHidden ? ["clear"] : []) + ["restore", "focus", "hide"]
        try expect(ok && sequence == expected && main && hidden, "a hidden restored window cannot become main without resurfacing")
    }
}

runTest("pictureViewerMustYieldFocusBeforeHiding") {
    for order in [[1, 2], [2, 1]] {
        let chat = StealthGuard.focusTarget(windows: order, isChat: { $0 == 1 }, isModal: { _ in false })
        try expect(chat == 1, "select the chat even when the picture viewer is the first window")
    }
}

runTest("focusBeforeHideRejectsAmbiguityAndSheets") {
    func target(_ windows: [Int], modal: Int? = nil) -> Int? {
        StealthGuard.focusTarget(windows: windows, isChat: { $0 < 3 }, isModal: { $0 == modal })
    }
    try expect(target([1, 2]) == nil && target([3]) == nil, "require a unique chat window")
    try expect(target([1, 3], modal: 3) == nil && target([1], modal: 1) == nil, "do not refocus through a modal window")
}

runTest("preChatRecoveryRequiresAConfirmedBlocker") {
    func action(_ clear: Bool, _ hidden: Bool?, _ requests: Int, _ picture: Bool, _ chatFocused: Bool = true) -> StealthGuard.WindowRecovery? {
        StealthGuard.windowRecovery(offscreen: clear, hidden: hidden, hideRequests: requests, pictureFocused: picture, chatFocused: chatFocused)
    }
    try expect(action(true, true, 0, true, true) == .raiseChat, "a hidden picture viewer can hold focus indefinitely")
    try expect(action(true, true, 0, false, false) == .raiseChat, "a hidden unfocused chat window should trigger recovery")
    try expect(action(false, false, 3, false, true) == .activate, "a visible window may recover after all three hide requests")
    try expect(action(true, true, 3, false, true) == nil && action(false, false, 2, true, true) == nil && action(false, false, 2, false, false) == nil, "never show on the normal path or before hide retries complete")
    try expect(action(false, nil, 3, true, false) == nil && action(false, true, 3, true, false) == nil &&
               action(true, false, 3, true, false) == nil && action(true, nil, 0, false, false) == nil &&
               action(true, false, 0, false, false) == nil, "unknown and conflicting states must not trigger a show")
}

runTest("focusDiagnosticsFormatContainsOnlyStructuredFields") {
    let hiddenTrue = FocusDiagnostics.format(
        stage: "establish",
        mainWindowPresent: true,
        mainMatches: true,
        focusedWindowNil: true,
        focusedWindowMatches: false,
        editorOwnedByMain: true,
        focusedElementNil: true,
        editorFocused: false,
        axHidden: true,
        weComFront: false
    )
    try expect(
        hiddenTrue == "stage=establish mainPresent=true mainMatch=true focusedWinNil=true focusedWinMatch=false editorInMain=true focusedUINil=true editorFocused=false axHidden=true weComFront=false",
        "unexpected hidden=true format: \(hiddenTrue)"
    )

    let hiddenFalse = FocusDiagnostics.format(
        stage: "beforeReturn",
        mainWindowPresent: true,
        mainMatches: false,
        focusedWindowNil: false,
        focusedWindowMatches: false,
        editorOwnedByMain: false,
        focusedElementNil: false,
        editorFocused: false,
        axHidden: false,
        weComFront: true
    )
    try expect(
        hiddenFalse == "stage=beforeReturn mainPresent=true mainMatch=false focusedWinNil=false focusedWinMatch=false editorInMain=false focusedUINil=false editorFocused=false axHidden=false weComFront=true",
        "unexpected hidden=false format: \(hiddenFalse)"
    )

    let hiddenUnknown = FocusDiagnostics.format(
        stage: "postReturn",
        mainWindowPresent: false,
        mainMatches: false,
        focusedWindowNil: true,
        focusedWindowMatches: false,
        editorOwnedByMain: false,
        focusedElementNil: true,
        editorFocused: false,
        axHidden: nil,
        weComFront: false
    )
    try expect(
        hiddenUnknown == "stage=postReturn mainPresent=false mainMatch=false focusedWinNil=true focusedWinMatch=false editorInMain=false focusedUINil=true editorFocused=false axHidden=unknown weComFront=false",
        "unexpected hidden=nil format: \(hiddenUnknown)"
    )
}

runTest("switchChatDiagnosticsFormatContainsOnlyStructuredFields") {
    let failed = SwitchChatDiagnostics.format(
        outcome: "failed",
        attempts: 2,
        fallback: .retrySelect,
        rowSelectError: 0,
        tableSelectError: -25204,
        pressError: nil,
        rowSelected: false,
        selectedCount: 1,
        selectedTarget: false,
        headerMatched: false,
        headerCount: 3,
        windowCount: 0,
        mainMatches: true,
        focusedMatches: true,
        axHidden: true,
        weComFront: false,
        takeover: false
    )
    try expect(
        failed == "outcome=failed attempts=2 fallback=retrySelect rowSelErr=0 tableSelErr=-25204 pressErr=none rowSelected=false selectedCount=1 selectedTarget=false headerMatched=false headerCount=3 winCount=0 mainMatch=true focusedMatch=true axHidden=true weComFront=false takeover=false",
        "unexpected failed SwitchChatDiag format: \(failed)"
    )

    let recovered = SwitchChatDiagnostics.format(
        outcome: "recovered",
        attempts: 2,
        fallback: .pressRow,
        rowSelectError: 0,
        tableSelectError: 0,
        pressError: 0,
        rowSelected: true,
        selectedCount: 1,
        selectedTarget: true,
        headerMatched: true,
        headerCount: 1,
        windowCount: 1,
        mainMatches: true,
        focusedMatches: true,
        axHidden: false,
        weComFront: false,
        takeover: false
    )
    try expect(
        recovered == "outcome=recovered attempts=2 fallback=pressRow rowSelErr=0 tableSelErr=0 pressErr=0 rowSelected=true selectedCount=1 selectedTarget=true headerMatched=true headerCount=1 winCount=1 mainMatch=true focusedMatch=true axHidden=false weComFront=false takeover=false",
        "unexpected recovered SwitchChatDiag format: \(recovered)"
    )

    let precheck = SwitchChatDiagnostics.format(
        outcome: "precheckFailed",
        attempts: 0,
        fallback: .none,
        rowSelectError: nil,
        tableSelectError: nil,
        pressError: nil,
        rowSelected: nil,
        selectedCount: 0,
        selectedTarget: false,
        headerMatched: false,
        headerCount: 0,
        windowCount: 0,
        mainMatches: false,
        focusedMatches: false,
        axHidden: nil,
        weComFront: false,
        takeover: false
    )
    try expect(
        precheck == "outcome=precheckFailed attempts=0 fallback=none rowSelErr=none tableSelErr=none pressErr=none rowSelected=unknown selectedCount=0 selectedTarget=false headerMatched=false headerCount=0 winCount=0 mainMatch=false focusedMatch=false axHidden=unknown weComFront=false takeover=false",
        "unexpected precheck SwitchChatDiag format: \(precheck)"
    )
}

runTest("switchChatWithRetrySkipsFallbackOnFirstAttemptSuccess") {
    var initialCalls = 0
    var fallbackCalls = 0
    var matched = false
    let res = WeComDriver.switchChatWithRetry(
        initialTimeout: 0.05,
        retryTimeout: 0.05,
        pollInterval: 0.01,
        shouldAbort: { false },
        headerReady: { matched },
        rowStillValid: { true },
        selectInitial: {
            initialCalls += 1
            matched = true
            return SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0)
        },
        selectFallback: { _ in
            fallbackCalls += 1
            return (.retrySelect, SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0))
        }
    )
    try expect(
        res.succeeded && res.outcome == "ok" && res.attempts == 1 && res.fallback == .none && initialCalls == 1 && fallbackCalls == 0,
        "first attempt success must not trigger fallback"
    )
}

runTest("switchChatWithRetryRecoversViaFallbackAndRelocatesStaleRow") {
    var relocateFlags: [Bool] = []
    var matched = false
    let recovered = WeComDriver.switchChatWithRetry(
        initialTimeout: 0.02,
        retryTimeout: 0.05,
        pollInterval: 0.01,
        shouldAbort: { false },
        headerReady: { matched },
        rowStillValid: { true },
        selectInitial: { SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0) },
        selectFallback: { needsRelocate in
            relocateFlags.append(needsRelocate)
            matched = true
            return (.retrySelect, SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0))
        }
    )
    try expect(
        recovered.succeeded && recovered.outcome == "recovered" && recovered.attempts == 2 &&
        recovered.fallback == .retrySelect && relocateFlags == [false],
        "valid row timeout should trigger in-place retry fallback"
    )

    var staleRelocateFlags: [Bool] = []
    var staleMatched = false
    let relocated = WeComDriver.switchChatWithRetry(
        initialTimeout: 0.02,
        retryTimeout: 0.05,
        pollInterval: 0.01,
        shouldAbort: { false },
        headerReady: { staleMatched },
        rowStillValid: { true },
        selectInitial: { SwitchChatAttemptResult(rowSelectError: AXError.invalidUIElement.rawValue, tableSelectError: 0) },
        selectFallback: { needsRelocate in
            staleRelocateFlags.append(needsRelocate)
            staleMatched = true
            return (.relocateAndSelect, SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0))
        }
    )
    try expect(
        relocated.succeeded && relocated.outcome == "recovered" && relocated.attempts == 2 &&
        relocated.fallback == .relocateAndSelect && staleRelocateFlags == [true],
        "invalidUIElement on row should trigger relocate fallback"
    )

    var mismatchedRelocateFlags: [Bool] = []
    let blocked = WeComDriver.switchChatWithRetry(
        initialTimeout: 0.02,
        retryTimeout: 0.05,
        pollInterval: 0.01,
        shouldAbort: { false },
        headerReady: { false },
        rowStillValid: { false },
        selectInitial: { SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0) },
        selectFallback: { needsRelocate in
            mismatchedRelocateFlags.append(needsRelocate)
            return nil
        }
    )
    try expect(
        !blocked.succeeded && blocked.outcome == "failed" && blocked.attempts == 1 &&
        blocked.fallback == .none && mismatchedRelocateFlags == [true],
        "refused relocate must stop cleanly after attempt 1"
    )
}

runTest("switchChatWithRetryAbortsImmediatelyOnTakeover") {
    var calls = 0
    let preTakeover = WeComDriver.switchChatWithRetry(
        initialTimeout: 0.05,
        retryTimeout: 0.05,
        pollInterval: 0.01,
        shouldAbort: { true },
        headerReady: { false },
        rowStillValid: { true },
        selectInitial: { calls += 1; return SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0) },
        selectFallback: { _ in calls += 1; return (.retrySelect, SwitchChatAttemptResult()) }
    )
    try expect(
        !preTakeover.succeeded && preTakeover.outcome == "takeover" && preTakeover.attempts == 0 && calls == 0,
        "takeover before attempt 1 must abort with zero AX writes"
    )

    var aborted = false
    var fallbackCalls = 0
    let midTakeover = WeComDriver.switchChatWithRetry(
        initialTimeout: 0.05,
        retryTimeout: 0.05,
        pollInterval: 0.01,
        shouldAbort: { aborted },
        headerReady: { false },
        rowStillValid: { true },
        selectInitial: {
            aborted = true
            return SwitchChatAttemptResult(rowSelectError: 0, tableSelectError: 0)
        },
        selectFallback: { _ in
            fallbackCalls += 1
            return (.retrySelect, SwitchChatAttemptResult())
        }
    )
    try expect(
        !midTakeover.succeeded && midTakeover.outcome == "takeover" && midTakeover.attempts == 1 && fallbackCalls == 0,
        "takeover during attempt 1 must never run fallback"
    )
}

runTest("minimizedRestoreRejectsAmbiguousOrChangedWindowState") {
    for state: Bool? in [nil, true] {
        var actions: [String] = []
        let ok = StealthGuard.restoreBeforeHiding(
            hiddenWhileSafelyMinimized: { state },
            clearHidden: { actions.append("clear") },
            restore: { actions.append("restore"); return true },
            prepareFocus: { actions.append("focus") },
            hide: { actions.append("hide") }
        )
        try expect(!ok && actions == (state == nil ? [] : ["clear"]), "skip restore on unreadable or still hidden app")
    }
    var valid = true
    var restored = false
    let ok = StealthGuard.restoreBeforeHiding(
        hiddenWhileSafelyMinimized: { valid ? true : nil },
        clearHidden: { valid = false },
        restore: { restored = true; return true },
        prepareFocus: { restored = true },
        hide: {}
    )
    try expect(!ok && !restored, "validate minimized window again after clearing hidden state")
}

runTest("minimizedRestoreDoesNotHideBeforeReadback") {
    var hidden = false
    let ok = StealthGuard.restoreBeforeHiding(
        hiddenWhileSafelyMinimized: { false },
        clearHidden: { hidden = true },
        restore: { false },
        prepareFocus: { hidden = true },
        hide: { hidden = true }
    )
    try expect(!ok && !hidden, "an unconfirmed restore must not focus or hide a window")
}

runTest("shouldReMinimizeOnStopSkipsDockWhenKeepingHidden") {
    try expect(
        !WeComDriver.shouldReMinimizeOnStop(wasPreviouslyMinimized: true, hideEnabled: true, keepHiddenAfter: true),
        "when keeping WeCom hidden after login, keep it hidden instead of re-minimizing to Dock"
    )
    try expect(
        WeComDriver.shouldReMinimizeOnStop(wasPreviouslyMinimized: true, hideEnabled: true, keepHiddenAfter: false),
        "restore minimized Dock state when keepHiddenAfter is disabled"
    )
    try expect(
        !WeComDriver.shouldReMinimizeOnStop(wasPreviouslyMinimized: false, hideEnabled: true, keepHiddenAfter: false) &&
        !WeComDriver.shouldReMinimizeOnStop(wasPreviouslyMinimized: true, hideEnabled: false, keepHiddenAfter: false),
        "never re-minimize unless previously minimized with hiding enabled"
    )
}

runTest("menuHideOnlyAfterTwoUnsuccessfulRequests") {
    var cycle = WindowHideCycle()
    let start = ContinuousClock.now
    let deadline = start + .milliseconds(900)
    let windows: [CGSize?] = [CGSize(width: 1710, height: 975)]
    func recover(_ ms: Int, _ sample: [CGSize?]?) -> Bool {
        cycle.requestMenuRecovery(windows: sample, deadline: deadline, now: start + .milliseconds(ms))
    }
    try expect(cycle.request(visible: true, now: start), "first request")
    try expect(!recover(300, windows), "never replace the ordinary retry")
    try expect(cycle.request(visible: true, now: start + .milliseconds(325)), "AppKit retry")
    try expect(!recover(500, windows), "give the retry time to take effect")
    try expect(!recover(600, nil) && !recover(610, []) && !recover(620, [nil]), "unknown or absent windows must not trigger a menu action")
    try expect(recover(630, windows) && !recover(800, windows), "try the verified command once")
    try expect(!cycle.request(visible: true, now: deadline), "menu recovery cannot restart the hide loop")
    _ = cycle.request(visible: false, now: deadline)
    _ = cycle.request(visible: true, now: deadline + .milliseconds(10))
    _ = cycle.request(visible: true, now: deadline + .milliseconds(310))
    try expect(!cycle.requestMenuRecovery(windows: windows, deadline: deadline + .milliseconds(900),
                                          now: deadline + .milliseconds(600)), "no second menu action before writing")
}

runTest("menuHideCancelledOnClearOrDeadline") {
    let start = ContinuousClock.now
    let deadline = start + .milliseconds(900)
    for cleared in [false, true] {
        var cycle = WindowHideCycle()
        _ = cycle.request(visible: true, now: start)
        _ = cycle.request(visible: true, now: start + .milliseconds(300))
        if cleared { _ = cycle.request(visible: false, now: start + .milliseconds(400)) }
        let now = cleared ? start + .milliseconds(600) : deadline
        try expect(!cycle.requestMenuRecovery(windows: [CGSize(width: 100, height: 100)], deadline: deadline, now: now),
                   "a new appearance or an expired wait must not inherit a pending recovery")
    }
}

runTest("hideCommandRejectsOtherAppsAndModifiedShortcuts") {
    func matches(_ title: String, _ key: String? = "H", _ modifiers: Int? = 0) -> Bool {
        StealthGuard.matchesHideCommand(title: title, appName: "企业微信", key: key, modifiers: modifiers)
    }
    try expect(matches("隐藏企业微信") && matches("Hide 企业微信", "h"), "exact app hide command")
    try expect(!matches("隐藏其他", "H", 2) && !matches("隐藏其他") && !matches("显示全部"), "never hide others or show apps")
    try expect(!matches("隐藏企业微信", "H", 2) && !matches("隐藏企业微信", "H", nil) &&
               !matches("隐藏企业微信", nil) && !matches("隐藏企业微信", "Q"), "require unmodified Command-H")
}

runTest("windowCoverageIsDiagnosticOnly") {
    func window(_ pid: Int32, width: Double = 1710, alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0, kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: ["X": 0.0, "Y": 38.0, "Width": width, "Height": 975.0]]
    }
    let main = window(42), browser = window(99)
    try expect(StealthGuard.frameCoverage(in: [browser, main], for: 42) == "contained", "covering window above")
    for list in [[main, browser], [window(99, width: 850), main], [window(99, alpha: 0.5), main]] {
        try expect(StealthGuard.frameCoverage(in: list, for: 42) == "notContained", "order, size and opacity matter")
    }
    try expect(StealthGuard.frameCoverage(in: nil, for: 42) == "unknown" &&
               StealthGuard.frameCoverage(in: [browser], for: 42) == "absent", "failed query is distinct from no window")
    try expect(StealthGuard.visibleWindows(in: [browser, main], for: 42)?.count == 1, "coverage alone cannot authorize sending")
}

runTest("windowVisibilityRejectsUnknownAndIgnoresOnlyInvisibleSurfaces") {
    let pid: Int32 = 42
    let base: [String: Any] = [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: 0]
    func window(_ props: [String: Any]) -> [String: Any] { base.merging(props) { _, new in new } }
    let visible = window([kCGWindowBounds as String: ["Width": 480.0, "Height": 500.0]])
    let ignored = [window([kCGWindowAlpha as String: 0.0]),
                   window([kCGWindowBounds as String: ["Width": 0.0, "Height": 10.0]]),
                   window([kCGWindowOwnerPID as String: Int32(77)]), window([kCGWindowLayer as String: 3])]
    try expect(StealthGuard.visibleWindows(in: nil, for: pid) == nil, "a failed window query is not a clear screen")
    try expect(StealthGuard.visibleWindows(in: ignored, for: pid)?.isEmpty == true, "irrelevant windows must not block")
    let sizes = StealthGuard.visibleWindows(in: ignored + [visible, base], for: pid)
    try expect(sizes == [CGSize(width: 480, height: 500), nil], "keep visible auxiliary windows and missing bounds")
}

runTest("focusRequiresMainWindowBeforeEditor") {
    var main = false
    var editor = false
    var sequence: [String] = []
    let ok = WeComDriver.establishInputFocus(
        windowReady: { main }, selectMain: { sequence.append("main"); main = true },
        editorReady: { editor }, selectEditor: { sequence.append("editor"); editor = main },
        timeout: 0
    )
    try expect(ok && sequence == ["main", "editor"], "establish the window before targeting the editor")
    let failed = WeComDriver.establishInputFocus(
        windowReady: { false }, selectMain: {}, editorReady: { true },
        selectEditor: { sequence.append("unexpected") }, timeout: 0
    )
    try expect(!failed && sequence.count == 2, "do not touch an editor in the wrong window")
    let ignored = WeComDriver.establishInputFocus(
        windowReady: { true }, selectMain: {}, editorReady: { false }, selectEditor: {}, timeout: 0
    )
    try expect(!ignored, "a successful AX request does not prove the responder changed")
}

runTest("focusRecoversIgnoredWindowAndEditorRequestsOnce") {
    var windows = 0, editors = 0
    let ok = WeComDriver.establishInputFocus(
        windowReady: { windows == 2 }, selectMain: { windows += 1 },
        editorReady: { editors == 2 }, selectEditor: { editors += 1 }, timeout: 0
    )
    try expect(ok && windows == 2 && editors == 2, "recover an ignored focus request before any write")
}

runTest("focusStopsBeforeRetryOnTakeover") {
    var attempts = 0, editorRequests = 0
    let ok = WeComDriver.establishInputFocus(
        windowReady: { false }, selectMain: { attempts += 1 },
        editorReady: { false }, selectEditor: { editorRequests += 1 }, timeout: 0,
        shouldAbort: { attempts > 0 }
    )
    try expect(!ok && attempts == 1 && editorRequests == 0, "takeover prevents any retry or editor focus")
}

runTest("focusStopsIfWindowChangesWhileEditorSettles") {
    var active = true, editors = 0
    let ok = WeComDriver.establishInputFocus(
        windowReady: { active }, selectMain: { active = true },
        editorReady: { false }, selectEditor: { active = false; editors += 1 }, timeout: 0
    )
    try expect(!ok && editors == 1, "do not refocus after the target window changes")
}

runTest("focusReadySkipsWindowAndEditorRequests") {
    var requests = 0
    let ok = WeComDriver.establishInputFocus(
        windowReady: { true }, selectMain: { requests += 1 },
        editorReady: { true }, selectEditor: { requests += 1 }, timeout: 0
    )
    try expect(ok && requests == 0, "an already focused chat needs no extra requests")
}

runTest("returnEventsHaveNoShortcutModifiers") {
    guard let (down, up) = AXHelper.returnEvents() else {
        throw AssertionFailure(description: "events unavailable")
    }
    try expect(down.flags.isEmpty && up.flags.isEmpty, "do not inherit held screenshot hotkey modifiers")
    try expect(down.type == .keyDown && up.type == .keyUp, "expected one Return pair")
    try expect([down, up].allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 36 }, "wrong key")
}

runTest("takeoverAfterWriteKeepsDraftWarning") {
    let mock = MockWeComBackend()
    mock.onWriteCompose = { [weak mock] in
        mock?.simulatedTakeoverReason = .composeChanged
        throw WeComDriverError.userTakeover(stage: "写入后", reason: UserTakeoverReason.composeChanged.rawValue, wroteLink: true,
                                            sent: false, confirmAttempted: false, confirmed: false)
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "must stop on takeover inside the write")
    } catch WeComDriverError.userTakeover(_, _, let wrote, let sent, _, _) {
        try expect(wrote && !sent && mock.returnCount == 0 && mock.restoreCount == 0,
                   "a link may remain in the editor even when verification was interrupted")
    }
}

runTest("flowEngineMissingFocusNeverPostsReturn") {
    let mock = MockWeComBackend()
    mock.focusAvailable = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "must stop if focus is unavailable")
    } catch WeComDriverError.inputFocusUnavailable {
        try expect(mock.writeCount == 0 && mock.returnCount == 0 && mock.linkPressCount == 0, "must not write, submit or open")
        try expect(mock.restoreCount == 1, "original chat must be restored once")
    }
}

runTest("flowEngineChatSwitchFailureZeroSend") {
    let mock = MockWeComBackend()
    mock.selectSucceeds = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "Expected chatSwitchFailed")
    } catch let err as WeComDriverError {
        try expect(err == .chatSwitchFailed("文件传输助手"), "unexpected error: \(err)")
        try expect(mock.writeCount == 0 && mock.returnCount == 0, "must have 0 writes and 0 returns")
    }
}

runTest("flowEngineNonEmptyDraftZeroSend") {
    let mock = MockWeComBackend()
    mock.composeText = "重要草稿不要覆盖"
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "Expected composeBoxNotEmpty")
    } catch let err as WeComDriverError {
        try expect(err == .composeBoxNotEmpty, "expected composeBoxNotEmpty, got \(err)")
        try expect(mock.writeCount == 0 && mock.returnCount == 0, "must have 0 writes and 0 returns")
        try expect(mock.composeText == "重要草稿不要覆盖", "draft must remain untouched")
    }
}

runTest("flowEngineAmbiguousChatZeroSend") {
    let mock = MockWeComBackend()
    mock.chatMatches = (2, false)
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "Expected ambiguousConversation")
    } catch let err as WeComDriverError {
        try expect(err == .ambiguousConversation("文件传输助手", 2), "unexpected error: \(err)")
        try expect(mock.selectCount == 0 && mock.returnCount == 0, "must have 0 selects and 0 returns")
    }
}

runTest("flowEngineSingleSubmitNoResend") {
    let mock = MockWeComBackend()
    mock.linkAppearsAfterReturn = false
    do {
        _ = try WeComFlowEngine.execute(
            url: validTestURL,
            options: LoginOptions(),
            backend: mock,
            messageWaitTimeout: 0.03
        )
        throw AssertionFailure(description: "Expected messageNotDetected")
    } catch let err as WeComDriverError {
        try expect(err == .messageNotDetected, "expected messageNotDetected, got \(err)")
        try expect(mock.returnCount == 1, "must post Return at most once, got \(mock.returnCount)")
    }
}

runTest("crossSpaceWindowCreationWhileListIsEmpty") {
    var lookup = ConfirmWindowLookup(listed: [1, 2], direct: [1, 3], chat: 1)!
    let result = lookup.candidates(listed: [], direct: [4, 4], created: [2, 3, 4, 4])
    try expect(result == [4], "exclude pre-existing list and focus windows, deduplicate created window")
    try expect(lookup.candidates(listed: [], direct: [], created: []) == [4], "retain new window across AX gaps")
}

runTest("crossSpaceNeverUseFocusAloneAsProof") {
    var lookup = ConfirmWindowLookup(listed: [], direct: [1], chat: 1)!
    try expect(lookup.candidates(listed: [], direct: [9], created: []).isEmpty, "focus could be an old page")
    try expect(lookup.candidates(listed: [1, 9], direct: [9], created: []).isEmpty, "incomplete baseline needs creation evidence")
    try expect(lookup.candidates(listed: [], direct: [4], created: [4]) == [4], "creation can recover incomplete baseline")
    try expect(ConfirmWindowLookup(listed: [2], direct: [2], chat: 1) == nil, "unverified chat must stop")
}

runTest("crossSpaceRetainListedWindowAndDetectSecond") {
    var lookup = ConfirmWindowLookup(listed: [1], direct: [1], chat: 1)!
    try expect(lookup.candidates(listed: [1, 5], direct: [], created: []) == [5], "ordinary list path")
    try expect(lookup.candidates(listed: [], direct: [5], created: []) == [5], "same window via direct path")
    let both = lookup.candidates(listed: [], direct: [6], created: [6])
    try expect(Set(both) == [5, 6], "never discard the first candidate for a newer one")
}

runTest("confirmationCompletionRequiresEvidence") {
    try expect(!WeComDriver.windowWasDestroyed(.cannotComplete), "an AX timeout is not a receipt")
    try expect(!WeComDriver.windowWasDestroyed(.noValue), "missing attributes are not a receipt")
    try expect(!WeComDriver.windowWasDestroyed(.success), "an existing window is not a receipt")
    try expect(WeComDriver.windowWasDestroyed(.invalidUIElement), "a destroyed window invalidates its handle")
}

runTest("crossSpaceMissingButtonIsNotAReceipt") {
    func completed(_ url: String, _ text: String, loaded: Bool = true) -> Bool {
        let snapshot = ConfirmPageSnapshot(url: url, webAreaDescription: "", isLoaded: loaded,
                                           staticTexts: [text], buttonTitles: [])
        return WeComDriver.hasConfirmationReceipt(snapshot, trustedHosts: ["example.invalid"])
    }
    let url = "https://example.invalid/confirm"
    try expect(!completed(url, "内部系统登录确认"), "a missing button alone does not prove completion")
    try expect(!completed(url, "登录成功", loaded: false), "unfinished navigation")
    try expect(!completed("https://other.invalid/", "登录成功"), "foreign page")
    try expect(completed(url, "登录成功"), "loaded trusted receipt")
}

runTest("confirmationReadStatesDoNotExposePageData") {
    func state(_ url: String, loaded: Bool, texts: [String] = ["Private prompt"], buttons: [String]) -> ConfirmReadState {
        let page = ConfirmPageSnapshot(url: url, webAreaDescription: "private data", isLoaded: loaded,
                                       staticTexts: texts, buttonTitles: buttons)
        return .classify(page, verdict: ConfirmPageParser.evaluate(page))
    }
    let confirmURL = "https://open.work.weixin.qq.com/wwopen/sso/confirm"
    try expect(state("about:blank", loaded: false, buttons: []) == .redirecting, "redirect")
    try expect(state(validTestURL, loaded: false, buttons: ["确认"]) == .notLoaded, "unloaded")
    try expect(state(validTestURL, loaded: true, buttons: []) == .noButton, "no button")
    try expect(state(validTestURL, loaded: true, buttons: ["确认"]) == .checking, "non-confirm path with generic prompt must not be ready")
    let readyState = state(confirmURL, loaded: true, texts: ["门户登录确认"], buttons: ["确认"])
    try expect(readyState == .ready, "ready")
    try expect(!readyState.rawValue.contains("private data") && !readyState.rawValue.contains("Private prompt") && !readyState.rawValue.contains("门户登录确认"), "read state must not expose page data")
    try expect(state(validTestURL, loaded: true, buttons: ["确认", "登录"]) == .checking, "ambiguous")
    try expect(state("https://untrusted.invalid/", loaded: true, buttons: ["确认"]) == .checking, "untrusted")
}

let pendingPage = ConfirmWindowCandidate(id: "win-1", verdict: .loading, hasLoginButton: false)

runTest("confirmationFinalReadAtDeadline") {
    let mock = MockWeComBackend()
    let report = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock,
                                             confirmPollTimeout: 0)
    try expect(report.confirmed && mock.pollCount == 1 && mock.confirmPressCount == 1,
               "even an expired wait budget must perform one last read")
}

runTest("confirmationDelayedControlsNeverResend") {
    let mock = MockWeComBackend()
    mock.pendingPolls = [[], [pendingPage], [], [pendingPage]]
    let report = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
    try expect(report.confirmed && mock.returnCount == 1 && mock.linkPressCount == 1 &&
               mock.confirmPressCount == 1, "delayed controls must not cause a resend or reopen")
}

runTest("confirmationReplacedWindowStops") {
    let mock = MockWeComBackend()
    mock.pendingPolls = [[pendingPage], []]
    mock.confirmCandidates = [.init(id: "other", verdict: .valid(systemPrompt: "Other"), hasLoginButton: true)]
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "must not switch to another page")
    } catch WeComDriverError.ambiguousConfirmWindow(2) {
        try expect(mock.confirmPressCount == 0 && mock.closeCount == 0, "leave both windows untouched")
    }
}

runTest("confirmationTimeoutDoesNotResubmit") {
    let mock = MockWeComBackend()
    mock.confirmCandidates = [pendingPage]
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock,
                                       confirmPollTimeout: 0.02)
        throw AssertionFailure(description: "must time out")
    } catch WeComDriverError.confirmWindowTimeout(let detail) {
        try expect(detail != "页面未在超时前就绪" && !detail.isEmpty, "timeout should identify the pending stage")
        try expect(mock.returnCount == 1 && mock.linkPressCount == 1 && mock.confirmPressCount == 0 &&
                   mock.closeCount == 1 && mock.restoreCount == 1, "no retry, close tracked window on timeout")
    }

    let mockKeepOpen = MockWeComBackend()
    mockKeepOpen.confirmCandidates = [pendingPage]
    var keepOpts = LoginOptions()
    keepOpts.closeConfirmWindow = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: keepOpts, backend: mockKeepOpen,
                                       confirmPollTimeout: 0.02)
        throw AssertionFailure(description: "must time out")
    } catch WeComDriverError.confirmWindowTimeout {
        try expect(mockKeepOpen.closeCount == 0 && mockKeepOpen.restoreCount == 1, "respect closeConfirmWindow=false on timeout")
    }
}

runTest("flowEngineMultipleConfirmWindowsNoClickNoClose") {
    let mock = MockWeComBackend()
    mock.confirmCandidates = [
        ConfirmWindowCandidate(id: "w1", verdict: .valid(systemPrompt: "A"), hasLoginButton: true),
        ConfirmWindowCandidate(id: "w2", verdict: .valid(systemPrompt: "B"), hasLoginButton: true)
    ]
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "Expected ambiguousConfirmWindow")
    } catch let err as WeComDriverError {
        try expect(err == .ambiguousConfirmWindow(2), "expected ambiguousConfirmWindow(2), got \(err)")
        try expect(mock.confirmPressCount == 0 && mock.closeCount == 0, "must not click or close")
    }
}

runTest("flowEngineConfirmFailureAndTimeoutNeverReportSuccess") {
    let mockFail = MockWeComBackend()
    mockFail.completionResult = .failed("登录失败")
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockFail)
        throw AssertionFailure(description: "Expected confirmSubmitFailed")
    } catch let err as WeComDriverError {
        try expect(err == .confirmSubmitFailed("登录失败"), "unexpected error: \(err)")
        try expect(mockFail.closeCount == 1, "should close tracked window on failure")
    }

    let mockTimeout = MockWeComBackend()
    mockTimeout.completionResult = .timedOut
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockTimeout)
        throw AssertionFailure(description: "Expected confirmResultUnknown")
    } catch let err as WeComDriverError {
        try expect(err == .confirmResultUnknown, "unexpected error: \(err)")
        try expect(mockTimeout.closeCount == 1, "should close tracked window on timeout")
    }
}

runTest("flowEngineRejectedConfirmPageClosesTrackedWindow") {
    let mockErr = MockWeComBackend()
    mockErr.confirmCandidates = [ConfirmWindowCandidate(id: "w-err", verdict: .errorPage(message: "二维码已过期"), hasLoginButton: false)]
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockErr)
        throw AssertionFailure(description: "Expected confirmPageRejected for errorPage")
    } catch WeComDriverError.confirmPageRejected {
        try expect(mockErr.confirmPressCount == 0 && mockErr.closeCount == 1 && mockErr.restoreCount == 1,
                   "errorPage must close tracked window and restore chat without clicking")
    }

    let mockUnrec = MockWeComBackend()
    mockUnrec.confirmCandidates = [ConfirmWindowCandidate(id: "w-unrec", verdict: .unrecognized(reason: "Unexpected path"), hasLoginButton: false)]
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockUnrec,
                                        confirmPollTimeout: 0.2, unrecognizedGracePeriod: 0.01)
        throw AssertionFailure(description: "Expected confirmPageRejected for unrecognized")
    } catch WeComDriverError.confirmPageRejected {
        try expect(mockUnrec.confirmPressCount == 0 && mockUnrec.closeCount == 1 && mockUnrec.restoreCount == 1,
                   "unrecognized past grace period must close tracked window and restore chat without clicking")
    }

    let mockKeepOpen = MockWeComBackend()
    mockKeepOpen.confirmCandidates = [ConfirmWindowCandidate(id: "w-err", verdict: .errorPage(message: "二维码已过期"), hasLoginButton: false)]
    var keepOpts = LoginOptions()
    keepOpts.closeConfirmWindow = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: keepOpts, backend: mockKeepOpen)
        throw AssertionFailure(description: "Expected confirmPageRejected")
    } catch WeComDriverError.confirmPageRejected {
        try expect(mockKeepOpen.closeCount == 0 && mockKeepOpen.restoreCount == 1,
                   "closeConfirmWindow=false must keep rejected window open")
    }
}

runTest("confirmPageUntrustedHostExtractionAndMerge") {
    let snapshot = ConfirmPageSnapshot(
        url: "https://auth.corp.example/scanQRCodeAuthorize",
        webAreaDescription: "企业统一认证",
        isLoaded: true,
        staticTexts: ["登录确认"],
        buttonTitles: ["确认登录"]
    )
    let defaultVerdict = ConfirmPageParser.evaluate(snapshot)
    try expect(defaultVerdict == .unrecognized(reason: "Untrusted host: auth.corp.example"),
               "expected untrusted host verdict, got \(defaultVerdict)")

    try expect(ConfirmPageParser.extractUntrustedHost(from: "Untrusted host:  AUTH.CORP.EXAMPLE ") == "auth.corp.example",
               "should normalize extracted host")
    try expect(ConfirmPageParser.extractUntrustedHost(from: "Unexpected confirmation path") == nil,
               "non-host reason must return nil")
    try expect(ConfirmPageParser.extractUntrustedHost(from: "Untrusted host: ") == nil,
               "empty host must return nil")
    try expect(ConfirmPageParser.extractUntrustedHost(from: "Untrusted host: *.corp.example") == nil,
               "wildcard host must return nil")
    try expect(ConfirmPageParser.extractUntrustedHost(from: "Untrusted host: evil.com/path") == nil,
               "malformed host must return nil")

    try expect(WeComDriverError.confirmPageRejected("Untrusted host: auth.corp.example").untrustedConfirmHost == "auth.corp.example",
               "error should expose untrusted host")
    try expect(WeComDriverError.confirmPageRejected("Unexpected confirmation path").untrustedConfirmHost == nil,
               "unrelated rejection must not expose host")
    try expect(WeComDriverError.confirmResultUnknown.untrustedConfirmHost == nil,
               "other errors must not expose host")

    let mergedFromEmpty = ConfirmPageParser.mergingTrustedHost("auth.corp.example", into: [])
    try expect(mergedFromEmpty == ["open.work.weixin.qq.com", "auth.corp.example"],
               "merging into empty set must preserve default host")

    let mergedCustom = ConfirmPageParser.mergingTrustedHost("sso.other.example", into: ["open.work.weixin.qq.com", "auth.corp.example"])
    try expect(mergedCustom == ["open.work.weixin.qq.com", "auth.corp.example", "sso.other.example"],
               "merging should append to existing custom set")

    try expect(ConfirmPageParser.mergingTrustedHost("auth.corp.example", into: ["open.work.weixin.qq.com", "auth.corp.example"]) == nil,
               "duplicate host should return nil")
    try expect(ConfirmPageParser.mergingTrustedHost("auth.corp.example", into: ["*.corp.example"]) == nil,
               "host already matched by wildcard should return nil")
    try expect(ConfirmPageParser.mergingTrustedHost("*.corp.example", into: []) == nil,
               "wildcard input should return nil")
    try expect(ConfirmPageParser.mergingTrustedHost("bad/host", into: []) == nil,
               "invalid input should return nil")

    let mockUntrusted = MockWeComBackend()
    mockUntrusted.confirmCandidates = [
        ConfirmWindowCandidate(id: "w-untrusted", verdict: defaultVerdict, hasLoginButton: true)
    ]
    do {
        _ = try WeComFlowEngine.execute(
            url: validTestURL,
            options: LoginOptions(),
            backend: mockUntrusted,
            confirmPollTimeout: 0.2,
            unrecognizedGracePeriod: 0.01
        )
        throw AssertionFailure(description: "Expected confirmPageRejected for untrusted host")
    } catch let err as WeComDriverError {
        try expect(err.untrustedConfirmHost == "auth.corp.example",
                   "flow engine error should expose untrusted host: \(err)")
        try expect(mockUntrusted.confirmPressCount == 0 && mockUntrusted.closeCount == 1,
                   "untrusted host must close window without clicking confirm")
    }

    if let trusted = mergedFromEmpty {
        let retryVerdict = ConfirmPageParser.evaluate(snapshot, policy: ConfirmPagePolicy(trustedHosts: trusted))
        try expect(retryVerdict == .valid(systemPrompt: "登录确认"),
                   "merged policy should allow confirmation page, got \(retryVerdict)")
    } else {
        throw AssertionFailure(description: "mergedFromEmpty should not be nil")
    }
}

runTest("flowEngineDryRunZeroSideEffects") {
    let mock = MockWeComBackend()
    var opts = LoginOptions()
    opts.dryRun = true
    let report = try WeComFlowEngine.execute(url: validTestURL, options: opts, backend: mock)
    try expect(report.outcome == .dryRunPassed && !report.confirmed, "dryRun should pass without confirming")
    try expect(mock.selectCount == 0 && mock.writeCount == 0 && mock.returnCount == 0 && mock.linkPressCount == 0, "dryRun must have zero side effects")
}

runTest("flowEngineRestoreCalledOnceAndRespectsUserSwitch") {
    let mockNormal = MockWeComBackend()
    let rep = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockNormal)
    try expect(rep.outcome == .submittedConfirmed && rep.confirmed && rep.closedWindow, "normal flow should succeed")
    try expect(mockNormal.restoreCount == 1, "restore must be called at most once, got \(mockNormal.restoreCount)")

    let mockUserTookOver = MockWeComBackend()
    mockUserTookOver.simulateUserSwitchedChatDuringRun = true
    let takeoverRep = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockUserTookOver)
    try expect(takeoverRep.confirmed && !takeoverRep.closedWindow && !takeoverRep.restoredChat && takeoverRep.takeoverDetected,
               "post-confirm user switch must report takeover without closing or restoring")
    try expect(mockUserTookOver.closeCount == 0 && mockUserTookOver.restoreCount == 0 && mockUserTookOver.markedTakeoverReasons == [.chatSwitched],
               "must not close window or restore chat after user's chat switch, close=\(mockUserTookOver.closeCount) restore=\(mockUserTookOver.restoreCount)")
}

runTest("selectionRouterClassification") {
    let allowed: Set<String> = ["open.work.weixin.qq.com"]
    let loginImg = try makeQRImage(["https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=ROUTE_KEY_1"])
    try expect(
        SelectionRouter.classify(cgImage: loginImg, allowedHosts: allowed)
            == .weComLogin(url: "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=ROUTE_KEY_1", host: "open.work.weixin.qq.com"),
        "whitelisted QR should route to weComLogin"
    )

    let unlistedImg = try makeQRImage(["https://other.example.org/login?token=SECRET_999"])
    let unlistedRoute = SelectionRouter.classify(cgImage: unlistedImg, allowedHosts: allowed)
    if case .unlistedQR(let url, let host, let redactedURL) = unlistedRoute {
        try expect(url == "https://other.example.org/login?token=SECRET_999", "unlistedQR should keep raw URL for 1-click trust")
        try expect(host == "other.example.org", "host mismatch: \(host)")
        try expect(!redactedURL.contains("SECRET_999"), "unlistedQR must redact token: \(redactedURL)")
    } else {
        throw AssertionFailure(description: "unlisted HTTPS QR should route to unlistedQR, got \(unlistedRoute)")
    }

    let rootOnlyImg = try makeQRImage(["https://other.example.org/"])
    try expect(
        SelectionRouter.classify(cgImage: rootOnlyImg, allowedHosts: allowed) == .normalImage,
        "root-only HTTPS URL should route to normalImage"
    )

    let multiImg = try makeQRImage([
        "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=ONE",
        "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=TWO"
    ])
    try expect(
        SelectionRouter.classify(cgImage: multiImg, allowedHosts: allowed) == .multipleQRCodes(count: 2),
        "2 QR codes should route to multipleQRCodes(2)"
    )

    let blankImg = try makeQRImage([])
    try expect(
        SelectionRouter.classify(cgImage: blankImg, allowedHosts: allowed) == .normalImage,
        "plain image without QR should route to normalImage"
    )
}

runTest("selectionRouterCropImageCoordinateFlip") {
    let width = 200
    let height = 100
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw AssertionFailure(description: "CGContext failed")
    }
    // CGContext origin is bottom-left: y=50..100 is visual top, y=0..50 is visual bottom
    ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1) // visual bottom-right blue
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1) // visual top-left red
    ctx.fill(CGRect(x: 0, y: 50, width: 100, height: 50))

    guard let fullImage = ctx.makeImage() else { throw AssertionFailure(description: "makeImage failed") }

    // 2x Retina view (100x50 pt): AppKit bottom-left rect (0, 25, 50, 25) is visual top-left
    guard let cropped = SelectionRouter.cropImage(
        fullImage,
        selectionInView: CGRect(x: 0, y: 25, width: 50, height: 25),
        viewSize: CGSize(width: 100, height: 50)
    ) else {
        throw AssertionFailure(description: "cropImage returned nil")
    }
    try expect(cropped.width == 100 && cropped.height == 50, "expected 100x50 crop, got \(cropped.width)x\(cropped.height)")

    guard let data = cropped.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
        throw AssertionFailure(description: "Failed to read cropped pixel bytes")
    }
    let r = ptr[0]
    let g = ptr[1]
    let b = ptr[2]
    try expect(r > 200 && g < 30 && b < 30, "expected pure red top-left pixel, got R=\(r) G=\(g) B=\(b)")
}

runTest("textRecognizerSyntheticImage") {
    let width = 600
    let height = 160
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw AssertionFailure(description: "CGContext failed")
    }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 42, nil)
    let attrStr = CFAttributedStringCreate(
        kCFAllocatorDefault,
        "WeCom Helper 2026" as CFString,
        [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)
        ] as CFDictionary
    )!
    let line = CTLineCreateWithAttributedString(attrStr)
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: 40, y: 60)
    CTLineDraw(line, ctx)

    guard let textImage = ctx.makeImage() else { throw AssertionFailure(description: "makeImage failed") }
    let recognized = try TextRecognizer.recognizeText(from: textImage)
    try expect(recognized.contains("WeCom") && recognized.contains("2026"), "unexpected OCR output: \(recognized)")
}

runTest("trafficLightLogicInterceptionBoundaries") {
    let winFrame = CGRect(x: 454, y: 151, width: 1060, height: 640)
    let closeFrame = CGRect(x: 460, y: 156, width: 12, height: 14)
    let minFrame = CGRect(x: 478, y: 156, width: 12, height: 14)

    try expect(
        TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 466, y: 163),
            windowTitle: "企业微信",
            isMinimized: false,
            childCount: 4,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: false
        ),
        "red close button on main window should be intercepted"
    )
    try expect(
        TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 484, y: 163),
            windowTitle: "企业微信",
            isMinimized: false,
            childCount: 4,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: false
        ),
        "yellow minimize button on main window should be intercepted"
    )
    try expect(
        !TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 502, y: 163),
            windowTitle: "企业微信",
            isMinimized: false,
            childCount: 4,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: false
        ),
        "green zoom button must not be intercepted"
    )
    try expect(
        !TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 700, y: 400),
            windowTitle: "企业微信",
            isMinimized: false,
            childCount: 4,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: false
        ),
        "click elsewhere in main window must not be intercepted"
    )
    try expect(
        !TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 466, y: 163),
            windowTitle: "扫码认证",
            isMinimized: false,
            childCount: 4,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: false
        ),
        "sub-window close button must not be intercepted"
    )
    try expect(
        !TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 466, y: 163),
            windowTitle: "企业微信",
            isMinimized: false,
            childCount: 2,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: false
        ),
        "window with childCount <= 3 must not be intercepted"
    )
    try expect(
        !TrafficLightLogic.shouldInterceptClick(
            clickPoint: CGPoint(x: 466, y: 163),
            windowTitle: "企业微信",
            isMinimized: false,
            childCount: 4,
            windowFrame: winFrame,
            closeButtonFrame: closeFrame,
            minimizeButtonFrame: minFrame,
            optionKeyHeld: true
        ),
        "Option-click escape hatch must not be intercepted"
    )
}

runTest("trafficLightWindowSnapshotAndZOrder") {
    let winFrame = CGRect(x: 454, y: 151, width: 1060, height: 640)
    let closeFrame = CGRect(x: 460, y: 156, width: 12, height: 14)
    let minFrame = CGRect(x: 478, y: 156, width: 12, height: 14)

    let mainSnapshot = TrafficLightLogic.WindowSnapshot(
        pid: 1234,
        windowTitle: "企业微信",
        isMinimized: false,
        childCount: 4,
        windowFrame: winFrame,
        closeButtonFrame: closeFrame,
        minimizeButtonFrame: minFrame
    )
    try expect(
        mainSnapshot.shouldIntercept(clickPoint: CGPoint(x: 466, y: 163), optionKeyHeld: false),
        "snapshot should intercept red close button"
    )
    try expect(
        mainSnapshot.shouldIntercept(clickPoint: CGPoint(x: 484, y: 163), optionKeyHeld: false),
        "snapshot should intercept yellow minimize button"
    )
    try expect(
        !mainSnapshot.shouldIntercept(clickPoint: CGPoint(x: 700, y: 400), optionKeyHeld: false),
        "snapshot must not intercept clicks outside top-left strip"
    )
    try expect(
        !mainSnapshot.shouldIntercept(clickPoint: CGPoint(x: 466, y: 163), optionKeyHeld: true),
        "snapshot must honor Option-click escape hatch"
    )

    let subSnapshot = TrafficLightLogic.WindowSnapshot(
        pid: 1234,
        windowTitle: "扫码认证",
        isMinimized: false,
        childCount: 4,
        windowFrame: winFrame,
        closeButtonFrame: closeFrame,
        minimizeButtonFrame: minFrame
    )
    try expect(
        !subSnapshot.shouldIntercept(clickPoint: CGPoint(x: 466, y: 163), optionKeyHeld: false),
        "non-main window snapshot must not intercept"
    )

    let closeCenter = CGPoint(x: 466, y: 163)
    let overlayEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 99, layer: 25, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080)
    )
    let transparentEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 88, layer: 0, alpha: 0.0, bounds: winFrame
    )
    let mainEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 0, alpha: 1.0, bounds: winFrame
    )
    let roundedEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234,
        layer: 0,
        alpha: 1.0,
        bounds: CGRect(x: 455, y: 150, width: 1061, height: 639)
    )
    let shiftedEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234,
        layer: 0,
        alpha: 1.0,
        bounds: CGRect(x: 458, y: 151, width: 1060, height: 640)
    )
    let pinEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 5678, layer: 3, alpha: 1.0, bounds: CGRect(x: 400, y: 100, width: 200, height: 200)
    )
    let subWinEntry = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 0, alpha: 1.0, bounds: CGRect(x: 420, y: 120, width: 420, height: 500)
    )

    try expect(
        TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [overlayEntry, transparentEntry, mainEntry],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame
        ),
        "should match main window ignoring high-layer and transparent overlays"
    )
    try expect(
        TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [roundedEntry],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame,
            tolerance: 2.0
        ),
        "should tolerate 1-2pt frame rounding"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [shiftedEntry],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame,
            tolerance: 2.0
        ),
        "should reject frames shifted more than tolerance"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [pinEntry, mainEntry],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame
        ),
        "should reject click occluded by floating pin panel"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [subWinEntry, mainEntry],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame
        ),
        "should reject click occluded by WeCom sub-window"
    )

    try expect(
        TrafficLightLogic.topmostAppWindowBounds(
            windows: [overlayEntry, transparentEntry, mainEntry],
            clickPoint: closeCenter,
            ownerPID: 1234
        ) == winFrame,
        "topmostAppWindowBounds should return main window frame"
    )
    try expect(
        TrafficLightLogic.topmostAppWindowBounds(
            windows: [pinEntry, mainEntry],
            clickPoint: closeCenter,
            ownerPID: 1234
        ) == nil,
        "topmostAppWindowBounds should return nil when occluded by another app"
    )
}

runTest("trafficLightMainWindowCandidateRules") {
    try expect(
        TrafficLightLogic.isMainWindowCandidate(
            title: "企业微信",
            subrole: "AXStandardWindow",
            isMinimized: false,
            isModal: false,
            hasMinimizeButton: true
        ),
        "standard WeCom main window should pass"
    )
    try expect(
        TrafficLightLogic.isMainWindowCandidate(
            title: "企业微信",
            subrole: "AXDialog",
            isMinimized: false,
            isModal: false,
            hasMinimizeButton: true
        ),
        "non-modal AXDialog main window with minimize button (WeCom 5.x transition state) should pass"
    )
    try expect(
        !TrafficLightLogic.isMainWindowCandidate(
            title: "企业微信",
            subrole: "AXDialog",
            isMinimized: false,
            isModal: false,
            hasMinimizeButton: false
        ),
        "close-only AXDialog popup must be rejected"
    )
    try expect(
        !TrafficLightLogic.isMainWindowCandidate(
            title: "企业微信",
            subrole: "AXDialog",
            isMinimized: false,
            isModal: true,
            hasMinimizeButton: true
        ),
        "modal AXDialog must be rejected"
    )
    try expect(
        !TrafficLightLogic.isMainWindowCandidate(
            title: "企业微信",
            subrole: "AXSheet",
            isMinimized: false,
            isModal: false,
            hasMinimizeButton: true
        ) && !TrafficLightLogic.isMainWindowCandidate(
            title: "扫码认证",
            subrole: "AXStandardWindow",
            isMinimized: false,
            isModal: false,
            hasMinimizeButton: true
        ) && !TrafficLightLogic.isMainWindowCandidate(
            title: "企业微信",
            subrole: "AXStandardWindow",
            isMinimized: true,
            isModal: false,
            hasMinimizeButton: true
        ),
        "sheets, non-main titles, and minimized windows must be rejected"
    )
}

runTest("trafficLightFullDisplayWatermarkOverlayIgnoredWithoutWeakeningOcclusion") {
    let display = CGRect(x: 0, y: 0, width: 1710, height: 1112)
    let secondDisplay = CGRect(x: 1710, y: 0, width: 1920, height: 1080)
    let mainFrame = CGRect(x: 0, y: 38, width: 1710, height: 976)
    let minCenter = CGPoint(x: 30, y: 50)
    let selfPID: pid_t = 9999

    let mainWin = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 0, alpha: 1.0, bounds: mainFrame, windowID: 10998, title: nil
    )
    let yunshuWatermark = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 745, layer: 7, alpha: 1.0, bounds: display, windowID: 12055, title: nil
    )
    let spanningWatermark = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 745, layer: 7, alpha: 1.0, bounds: CGRect(x: 0, y: 0, width: 3630, height: 1112), windowID: 12056, title: ""
    )
    let floatingPin = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 5678, layer: 3, alpha: 1.0, bounds: CGRect(x: 0, y: 20, width: 200, height: 200), windowID: 200, title: ""
    )
    let selfFullOverlay = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: selfPID, layer: 3, alpha: 1.0, bounds: display, windowID: 201, title: ""
    )
    let weComOwnFloatingOverlay = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 7, alpha: 1.0, bounds: display, windowID: 202, title: nil
    )
    let titledFullOverlay = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 745, layer: 7, alpha: 1.0, bounds: display, windowID: 203, title: "HUD"
    )
    let frontNormalApp = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 90281, layer: 0, alpha: 1.0, bounds: CGRect(x: 0, y: 38, width: 1710, height: 975), windowID: 6736, title: nil
    )

    try expect(
        TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [yunshuWatermark, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display]
        ),
        "full-display untitled click-through watermark at layer 7 must not block WeCom traffic light"
    )
    try expect(
        TrafficLightLogic.topmostAppWindowBounds(
            windows: [yunshuWatermark, mainWin],
            clickPoint: minCenter,
            ownerPID: 1234,
            selfPID: selfPID,
            displayBounds: [display]
        ) == mainFrame,
        "topmostAppWindowBounds should also ignore full-display watermark overlay"
    )
    try expect(
        TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [spanningWatermark, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display, secondDisplay]
        ),
        "multi-display spanning watermark should also be ignored"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [floatingPin, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display]
        ),
        "smaller floating pin panel must still block"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [selfFullOverlay, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display]
        ),
        "our own app full-display overlay must never be bypassed"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [weComOwnFloatingOverlay, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display]
        ),
        "WeCom's own floating overlay must still block"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [titledFullOverlay, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display]
        ),
        "titled floating overlay must still block"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [yunshuWatermark, frontNormalApp, mainWin],
            clickPoint: minCenter,
            expectedPID: 1234,
            expectedFrame: mainFrame,
            expectedWindowID: 10998,
            requireUniqueWindowID: true,
            selfPID: selfPID,
            displayBounds: [display]
        ),
        "normal layer-0 app in front of WeCom under watermark must still block"
    )
}

runTest("bubbleTimeoutDiagnosticsPrivacyAndTrigger") {
    let secretURL = "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=SECRET_TOKEN_987654"
    let secretDraft = "机密草稿X"

    try expect(
        BubbleTimeoutDiagnostics.classifyCompose(rawText: nil, attachmentCount: 0, expectedURL: secretURL) == "missing",
        "nil compose text should classify as missing"
    )
    try expect(
        BubbleTimeoutDiagnostics.classifyCompose(rawText: "  \n ", attachmentCount: 0, expectedURL: secretURL) == "empty",
        "whitespace compose text should classify as empty"
    )
    try expect(
        BubbleTimeoutDiagnostics.classifyCompose(rawText: secretURL, attachmentCount: 0, expectedURL: secretURL) == "stillTargetURL",
        "unchanged target URL should classify as stillTargetURL"
    )
    try expect(
        BubbleTimeoutDiagnostics.classifyCompose(rawText: "", attachmentCount: 1, expectedURL: secretURL) == "attachments(count=1)",
        "empty text with attachment should report attachment count"
    )
    let draftClass = BubbleTimeoutDiagnostics.classifyCompose(rawText: secretDraft, attachmentCount: 0, expectedURL: secretURL)
    try expect(draftClass == "otherText(len=5,att=0)", "unexpected draft classification: \(draftClass)")
    try expect(!draftClass.contains(secretDraft), "classification must never leak draft text")

    let line = BubbleTimeoutDiagnostics.formatLogLine(
        polls: 42,
        composeState: draftClass,
        headerMatch: true,
        hasMsgTable: true,
        rowsPre: 26,
        rowsNow: 27,
        scrollY: 1.0,
        preMatches: 0,
        tailMatches: 0,
        tailLinks: 1,
        tailSameHostLinks: 1,
        lastRowRoles: ["AXRow", "AXCell", "AXStaticText"],
        weComFront: false,
        axHidden: true
    )
    try expect(
        line == "polls=42 compose=otherText(len=5,att=0) headerMatch=true msgTable=found rowsPre=26 rowsNow=27 scrollY=1.00 preMatches=0 tailMatches=0 tailLinks=1 tailSameHostLinks=1 lastRowRoles=AXRow,AXCell,AXStaticText weComFront=false axHidden=true",
        "unexpected log line format: \(line)"
    )
    try expect(!line.contains("SECRET_TOKEN") && !line.contains(secretDraft), "log line must not contain sensitive text")

    let emptyLine = BubbleTimeoutDiagnostics.formatLogLine(
        polls: 0,
        composeState: "missing",
        headerMatch: false,
        hasMsgTable: false,
        rowsPre: nil,
        rowsNow: nil,
        scrollY: nil,
        preMatches: 0,
        tailMatches: 0,
        tailLinks: 0,
        tailSameHostLinks: 0,
        lastRowRoles: [],
        weComFront: false,
        axHidden: nil
    )
    try expect(
        emptyLine.contains("rowsPre=-1 rowsNow=-1 scrollY=none") && emptyLine.contains("lastRowRoles=none") &&
            emptyLine.hasSuffix("axHidden=unknown"),
        "nil/empty diagnostic fields should format cleanly: \(emptyLine)"
    )

    let failMock = MockWeComBackend()
    failMock.linkAppearsAfterReturn = false
    var threwExpected = false
    do {
        _ = try WeComFlowEngine.execute(
            url: secretURL,
            options: LoginOptions(),
            backend: failMock,
            messageWaitTimeout: 0.03
        )
    } catch let err as WeComDriverError {
        threwExpected = (err == .messageNotDetected)
    }
    try expect(threwExpected, "expected messageNotDetected on timeout")
    try expect(failMock.bubbleDiagCount == 1, "expected exactly 1 diagnostic call on timeout, got \(failMock.bubbleDiagCount)")

    let okMock = MockWeComBackend()
    okMock.linkAppearsAfterReturn = true
    _ = try WeComFlowEngine.execute(
        url: secretURL,
        options: LoginOptions(),
        backend: okMock,
        messageWaitTimeout: 0.1
    )
    try expect(okMock.bubbleDiagCount == 0, "diagnostic hook must not run on success")
}

runTest("trafficLightRefreshThrottleBackoffAndCooldown") {
    var throttle = TrafficLightLogic.RefreshThrottle()
    let t0 = ContinuousClock.now

    try expect(throttle.shouldAllow(now: t0), "initial refresh must be allowed")

    throttle.recordResult(succeeded: true, now: t0)
    try expect(!throttle.shouldAllow(now: t0 + .milliseconds(100)), "must throttle rapid refresh after success")
    try expect(throttle.shouldAllow(now: t0 + .milliseconds(300)), "must allow refresh after min interval")
    try expect(throttle.shouldAllow(force: true, now: t0 + .milliseconds(10)), "force must bypass throttle")

    let t1 = t0 + .seconds(1)
    throttle.recordResult(succeeded: false, now: t1)
    try expect(!throttle.shouldAllow(now: t1 + .milliseconds(500)), "1st failure cooldown must block at 500ms")
    try expect(throttle.shouldAllow(now: t1 + .milliseconds(1000)), "1st failure cooldown must expire at 1s")

    let t2 = t1 + .seconds(2)
    throttle.recordResult(succeeded: false, now: t2)
    try expect(!throttle.shouldAllow(now: t2 + .milliseconds(1500)), "2nd failure cooldown must block at 1.5s")
    try expect(throttle.shouldAllow(now: t2 + .milliseconds(2000)), "2nd failure cooldown must expire at 2s")

    let t3 = t2 + .seconds(3)
    throttle.recordResult(succeeded: false, now: t3)
    try expect(!throttle.shouldAllow(now: t3 + .milliseconds(3500)), "3rd failure cooldown must block at 3.5s")
    try expect(throttle.shouldAllow(now: t3 + .milliseconds(4000)), "3rd failure cooldown must cap at 4s")

    let t4 = t3 + .seconds(5)
    throttle.recordResult(succeeded: false, now: t4)
    try expect(!throttle.shouldAllow(now: t4 + .milliseconds(3500)), "4th failure cooldown must remain capped at 4s")
    try expect(throttle.shouldAllow(now: t4 + .milliseconds(4000)), "4th failure cooldown must expire at 4s")

    throttle.reset()
    try expect(throttle.shouldAllow(now: t4 + .milliseconds(10)), "reset must clear failure backoff immediately")
}

runTest("trafficLightTapTimeoutCircuitBreaker") {
    var breaker = TrafficLightLogic.TapTimeoutCircuitBreaker()
    let t0 = ContinuousClock.now

    try expect(!breaker.isOpen(now: t0), "breaker must start closed")
    try expect(breaker.recordTimeout(now: t0), "1st timeout must allow re-enable")
    try expect(!breaker.isOpen(now: t0), "breaker must stay closed after 1st timeout")
    try expect(breaker.recordTimeout(now: t0 + .seconds(2)), "2nd timeout must allow re-enable")
    try expect(!breaker.isOpen(now: t0 + .seconds(2)), "breaker must stay closed after 2nd timeout")
    try expect(!breaker.recordTimeout(now: t0 + .seconds(4)), "3rd timeout in window must trip breaker")
    try expect(breaker.isOpen(now: t0 + .seconds(4)), "breaker must be open right after tripping")

    let tripTime = t0 + .seconds(4)
    try expect(breaker.isOpen(now: tripTime + .seconds(14)), "breaker must stay open at +14s")
    try expect(!breaker.isOpen(now: tripTime + .seconds(15)), "breaker must close at +15s")
    try expect(breaker.recordTimeout(now: tripTime + .seconds(15)), "breaker must allow timeout again after cooldown")

    var agingBreaker = TrafficLightLogic.TapTimeoutCircuitBreaker()
    try expect(agingBreaker.recordTimeout(now: t0), "aging test 1st timeout")
    try expect(agingBreaker.recordTimeout(now: t0 + .seconds(1)), "aging test 2nd timeout")
    try expect(agingBreaker.recordTimeout(now: t0 + .seconds(12)), "timeouts older than 10s must age out")
    try expect(!agingBreaker.isOpen(now: t0 + .seconds(12)), "aging breaker must remain closed")
}

runTest("trafficLightClickStateMachineDroppedUpAndReentry") {
    let winFrame = CGRect(x: 454, y: 151, width: 1060, height: 640)
    let closeRect = CGRect(x: 458, y: 154, width: 16, height: 18)
    let center = CGPoint(x: closeRect.midX, y: closeRect.midY)
    let snap = TrafficLightLogic.WindowSnapshot(
        pid: 1234,
        windowTitle: "企业微信",
        isMinimized: false,
        childCount: 4,
        windowFrame: winFrame,
        closeButtonFrame: CGRect(x: 460, y: 156, width: 12, height: 14),
        minimizeButtonFrame: CGRect(x: 478, y: 156, width: 12, height: 14),
        windowID: 101,
        generation: 1
    )
    let target = TrafficLightLogic.TargetButtonHit(
        button: .close,
        hitRect: closeRect,
        pid: 1234,
        windowID: 101,
        windowFrame: winFrame,
        snapshotGeneration: 1,
        activationGeneration: 1
    )

    var sm = TrafficLightLogic.ClickStateMachine(pendingTimeout: .milliseconds(350), hideValidityWindow: .milliseconds(300))
    let t0 = ContinuousClock.now

    // Arm down(10), drop up(10), then normal non-hit click down(11)/up(11).
    let (d10, _) = sm.beginMouseDown(now: t0)
    let p10 = sm.armPendingClick(expectedGeneration: d10, eventNumber: 10, buttonNumber: 0, target: target, now: t0)
    try expect(p10 != nil, "down(10) should arm pending click")

    let (d11, cancelledOld) = sm.beginMouseDown(now: t0 + .milliseconds(20))
    try expect(cancelledOld && d11 != p10!.generation && !sm.hasPendingClick, "new down(11) must invalidate dropped click(10)")

    let up11 = sm.handleMouseUp(
        eventNumber: 11,
        buttonNumber: 0,
        location: CGPoint(x: 700, y: 400),
        optionKeyHeld: false,
        frontmostPID: 1234,
        activationGeneration: 1,
        activeSnapshot: snap,
        now: t0 + .milliseconds(40)
    )
    try expect(up11 == .passThrough, "next normal click up(11) must never be swallowed")

    // Mismatched mouseEventNumber / buttonNumber must not be swallowed.
    let (d20, _) = sm.beginMouseDown(now: t0 + .milliseconds(60))
    let p20 = sm.armPendingClick(expectedGeneration: d20, eventNumber: 20, buttonNumber: 0, target: target, now: t0 + .milliseconds(60))
    try expect(p20 != nil, "down(20) should arm")
    let strayUp = sm.handleMouseUp(
        eventNumber: 19,
        buttonNumber: 0,
        location: center,
        optionKeyHeld: false,
        frontmostPID: 1234,
        activationGeneration: 1,
        activeSnapshot: snap,
        now: t0 + .milliseconds(70)
    )
    let wrongBtnUp = sm.handleMouseUp(
        eventNumber: 20,
        buttonNumber: 1,
        location: center,
        optionKeyHeld: false,
        frontmostPID: 1234,
        activationGeneration: 1,
        activeSnapshot: snap,
        now: t0 + .milliseconds(75)
    )
    try expect(strayUp == .passThrough && wrongBtnUp == .passThrough, "mismatched eventNumber/buttonNumber up must pass through")

    // Stale timer for p20 must not affect newly armed p21.
    let (d21, _) = sm.beginMouseDown(now: t0 + .milliseconds(80))
    let p21 = sm.armPendingClick(expectedGeneration: d21, eventNumber: 21, buttonNumber: 0, target: target, now: t0 + .milliseconds(80))
    try expect(!sm.expirePendingClick(generation: p20!.generation), "old timer must not clear new click")
    try expect(sm.hasPendingClick && sm.pendingClick?.generation == p21!.generation, "new click must remain active")

    // Option invalidation clears old pending click and timeout clears expired click.
    try expect(sm.invalidate(reason: .optionKey), "option click must clear pending state")
    let up21 = sm.handleMouseUp(
        eventNumber: 21,
        buttonNumber: 0,
        location: center,
        optionKeyHeld: false,
        frontmostPID: 1234,
        activationGeneration: 1,
        activeSnapshot: snap,
        now: t0 + .milliseconds(90)
    )
    try expect(up21 == .passThrough, "up(21) after Option invalidation must pass through")

    let (d30, _) = sm.beginMouseDown(now: t0 + .milliseconds(100))
    _ = sm.armPendingClick(expectedGeneration: d30, eventNumber: 30, buttonNumber: 0, target: target, now: t0 + .milliseconds(100))
    let expiredUp = sm.handleMouseUp(
        eventNumber: 30,
        buttonNumber: 0,
        location: center,
        optionKeyHeld: false,
        frontmostPID: 1234,
        activationGeneration: 1,
        activeSnapshot: snap,
        now: t0 + .milliseconds(460)
    )
    try expect(expiredUp == .passThrough && !sm.hasPendingClick, "expired click must clear and pass through")
}

runTest("trafficLightClickStateMachineDragOptionDelayedHideAndInvalidation") {
    let winFrame = CGRect(x: 454, y: 151, width: 1060, height: 640)
    let closeRect = CGRect(x: 458, y: 154, width: 16, height: 18)
    let center = CGPoint(x: closeRect.midX, y: closeRect.midY)
    let snap = TrafficLightLogic.WindowSnapshot(
        pid: 1234,
        windowTitle: "企业微信",
        isMinimized: false,
        childCount: 4,
        windowFrame: winFrame,
        closeButtonFrame: CGRect(x: 460, y: 156, width: 12, height: 14),
        minimizeButtonFrame: CGRect(x: 478, y: 156, width: 12, height: 14),
        windowID: 101,
        generation: 1
    )
    let target = TrafficLightLogic.TargetButtonHit(
        button: .close,
        hitRect: closeRect,
        pid: 1234,
        windowID: 101,
        windowFrame: winFrame,
        snapshotGeneration: 1,
        activationGeneration: 1
    )

    var sm = TrafficLightLogic.ClickStateMachine(pendingTimeout: .milliseconds(350), hideValidityWindow: .milliseconds(300))
    let t0 = ContinuousClock.now

    // Drag inside keeps click armed; drag outside cancels click.
    let (d1, _) = sm.beginMouseDown(now: t0)
    _ = sm.armPendingClick(expectedGeneration: d1, eventNumber: 1, buttonNumber: 0, target: target, now: t0)
    try expect(!sm.handleMouseDragged(eventNumber: 1, buttonNumber: 0, location: CGPoint(x: center.x + 2, y: center.y + 1), now: t0 + .milliseconds(10)),
               "jitter inside button must keep click armed")
    try expect(sm.handleMouseDragged(eventNumber: 1, buttonNumber: 0, location: CGPoint(x: center.x + 30, y: center.y), now: t0 + .milliseconds(20)),
               "drag out of button must cancel click")
    try expect(sm.handleMouseUp(eventNumber: 1, buttonNumber: 0, location: center, optionKeyHeld: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(30)) == .passThrough,
               "dragging back in after drag-out must not hide")

    // Option held on up or releasing outside rect swallows paired up without hiding.
    let (d2, _) = sm.beginMouseDown(now: t0 + .milliseconds(50))
    _ = sm.armPendingClick(expectedGeneration: d2, eventNumber: 2, buttonNumber: 0, target: target, now: t0 + .milliseconds(50))
    try expect(sm.handleMouseUp(eventNumber: 2, buttonNumber: 0, location: center, optionKeyHeld: true, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(60)) == .swallowNoHide,
               "Option held on release must not request hide")

    let (d3, _) = sm.beginMouseDown(now: t0 + .milliseconds(70))
    _ = sm.armPendingClick(expectedGeneration: d3, eventNumber: 3, buttonNumber: 0, target: target, now: t0 + .milliseconds(70))
    try expect(sm.handleMouseUp(eventNumber: 3, buttonNumber: 0, location: CGPoint(x: 900, y: 500), optionKeyHeld: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(80)) == .swallowNoHide,
               "release outside button must not request hide")

    // Valid pair requests hide; consume succeeds only when unchanged and fresh.
    let (d4, _) = sm.beginMouseDown(now: t0 + .milliseconds(100))
    _ = sm.armPendingClick(expectedGeneration: d4, eventNumber: 4, buttonNumber: 0, target: target, now: t0 + .milliseconds(100))
    let up4 = sm.handleMouseUp(eventNumber: 4, buttonNumber: 0, location: center, optionKeyHeld: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(120))
    guard case .swallowAndHide(let req4) = up4 else {
        throw AssertionFailure(description: "valid paired click must request hide, got \(up4)")
    }
    try expect(sm.consumeHideRequest(req4, shouldStop: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(150)),
               "fresh matching hide request must succeed")
    try expect(!sm.consumeHideRequest(req4, shouldStop: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(160)),
               "hide request must be single-use")

    // Delayed hide cancelled by reactivation, window change, new down, tapDisabled, or expiry.
    func issueHide(eventNumber: Int64, at time: ContinuousClock.Instant) throws -> TrafficLightLogic.HideRequest {
        let (dg, _) = sm.beginMouseDown(now: time)
        _ = sm.armPendingClick(expectedGeneration: dg, eventNumber: eventNumber, buttonNumber: 0, target: target, now: time)
        let outcome = sm.handleMouseUp(eventNumber: eventNumber, buttonNumber: 0, location: center, optionKeyHeld: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: time + .milliseconds(10))
        guard case .swallowAndHide(let req) = outcome else {
            throw AssertionFailure(description: "expected swallowAndHide")
        }
        return req
    }

    let rReactivate = try issueHide(eventNumber: 5, at: t0 + .milliseconds(200))
    try expect(!sm.consumeHideRequest(rReactivate, shouldStop: false, frontmostPID: 1234, activationGeneration: 2, activeSnapshot: snap, now: t0 + .milliseconds(220)),
               "reactivation must cancel stale hide")

    let rWinMoved = try issueHide(eventNumber: 6, at: t0 + .milliseconds(300))
    let movedSnap = TrafficLightLogic.WindowSnapshot(
        pid: 1234,
        windowTitle: "企业微信",
        isMinimized: false,
        childCount: 4,
        windowFrame: winFrame.offsetBy(dx: 20, dy: 0),
        closeButtonFrame: CGRect(x: 480, y: 156, width: 12, height: 14),
        minimizeButtonFrame: CGRect(x: 498, y: 156, width: 12, height: 14),
        windowID: 101,
        generation: 2
    )
    try expect(sm.handleSnapshotUpdated(movedSnap), "moved window snapshot must invalidate pending hide")
    try expect(!sm.consumeHideRequest(rWinMoved, shouldStop: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: movedSnap, now: t0 + .milliseconds(320)),
               "moved window must cancel stale hide")

    let rNewDown = try issueHide(eventNumber: 7, at: t0 + .milliseconds(400))
    _ = sm.beginMouseDown(now: t0 + .milliseconds(415))
    try expect(!sm.consumeHideRequest(rNewDown, shouldStop: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(420)),
               "new click must cancel stale hide")

    let rTapDisabled = try issueHide(eventNumber: 8, at: t0 + .milliseconds(500))
    try expect(sm.invalidate(reason: .tapDisabled), "tapDisabled must clear pending hide")
    try expect(!sm.consumeHideRequest(rTapDisabled, shouldStop: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(520)),
               "tapDisabled must cancel stale hide")

    let rExpired = try issueHide(eventNumber: 9, at: t0 + .milliseconds(600))
    try expect(!sm.consumeHideRequest(rExpired, shouldStop: false, frontmostPID: 1234, activationGeneration: 1, activeSnapshot: snap, now: t0 + .milliseconds(950)),
               "expired delayed hide must be cancelled")
}

runTest("trafficLightSameFrameSubWindowOverlapAndUniqueIdentity") {
    let winFrame = CGRect(x: 454, y: 151, width: 1060, height: 640)
    let closeCenter = CGPoint(x: 466, y: 163)

    let sameFrameSub = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 0, alpha: 1.0, bounds: winFrame, windowID: 202, title: ""
    )
    let mainWin = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 0, alpha: 1.0, bounds: winFrame, windowID: 101, title: ""
    )

    try expect(
        TrafficLightLogic.resolveUniqueMainWindowID(windows: [mainWin], expectedPID: 1234, expectedFrame: winFrame) == 101,
        "unique main window should resolve its windowID"
    )
    try expect(
        TrafficLightLogic.resolveUniqueMainWindowID(windows: [sameFrameSub, mainWin], expectedPID: 1234, expectedFrame: winFrame) == nil,
        "two same-PID same-frame windows must be treated as ambiguous"
    )
    let titledSub = TrafficLightLogic.ScreenWindowEntry(
        ownerPID: 1234, layer: 0, alpha: 1.0, bounds: winFrame, windowID: 303, title: "扫码认证"
    )
    try expect(
        TrafficLightLogic.resolveUniqueMainWindowID(windows: [titledSub], expectedPID: 1234, expectedFrame: winFrame) == nil,
        "non-empty mismatched title must not resolve as main window"
    )

    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [sameFrameSub, mainWin],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame,
            expectedWindowID: 101,
            requireUniqueWindowID: true
        ),
        "same-frame sub-window in front of main window must fail identity check"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [mainWin],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame,
            expectedWindowID: nil,
            requireUniqueWindowID: true
        ),
        "missing expected windowID must fail open when unique identity is required"
    )
    try expect(
        !TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [sameFrameSub, mainWin],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame
        ),
        "duplicate same-PID same-frame windows must be rejected even without windowID"
    )
    try expect(
        TrafficLightLogic.topmostWindowMatchesMainFrame(
            windows: [mainWin],
            clickPoint: closeCenter,
            expectedPID: 1234,
            expectedFrame: winFrame,
            expectedWindowID: 101,
            requireUniqueWindowID: true
        ),
        "unique matching main window must pass"
    )
}

runTest("flowEngineTakeoverWhileWaitingForConfirmPageStopsEverything") {
    let mock = MockWeComBackend()
    mock.pendingPolls = [[pendingPage]]
    mock.onPollConfirm = { poll in
        if poll == 1 {
            mock.currentHeader = "用户切走的群"
        }
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
        throw AssertionFailure(description: "Expected userTakeover during confirm page wait")
    } catch let err as WeComDriverError {
        if case .userTakeover(_, _, let wroteLink, let sent, let confirmAttempted, let confirmed) = err {
            try expect(wroteLink && sent && !confirmAttempted && !confirmed, "stage flags mismatch: \(err)")
        } else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(mock.returnCount == 1 && mock.linkPressCount == 1 && mock.confirmPressCount == 0 && mock.closeCount == 0 && mock.restoreCount == 0,
                   "must stop before confirm/close/restore and never resend")
        try expect(mock.markedTakeoverReasons == [.chatSwitched] && mock.stopStealthCount >= 1,
                   "must notify backend takeover and detach listeners")
    }
}

runTest("flowEngineTakeoverBeforeReturnOpenRevealAndOnCompletionFailureOrTimeout") {
    // Takeover after write and before Return: must NOT post Return.
    let preReturn = MockWeComBackend()
    preReturn.onWriteCompose = {
        preReturn.simulatedTakeoverReason = .composeChanged
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: preReturn)
        throw AssertionFailure(description: "Expected userTakeover before Return")
    } catch let err as WeComDriverError {
        if case .userTakeover(_, _, let wroteLink, let sent, _, let confirmed) = err {
            try expect(wroteLink && !sent && !confirmed, "must report wroteLink=true, sent=false: \(err)")
        } else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(preReturn.writeCount == 1 && preReturn.returnCount == 0 && preReturn.restoreCount == 0,
                   "must not post Return or restore after pre-Return takeover")
    }

    // Takeover during bubble wait: must NOT resend or open link.
    let bubbleMock = MockWeComBackend()
    bubbleMock.linkAppearsAfterReturn = false
    bubbleMock.onHasNewMessageLink = {
        bubbleMock.simulatedTakeoverReason = .chatSwitched
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: bubbleMock, messageWaitTimeout: 0.05)
        throw AssertionFailure(description: "Expected userTakeover during bubble wait")
    } catch let err as WeComDriverError {
        if case .userTakeover(_, _, _, let sent, _, let confirmed) = err {
            try expect(sent && !confirmed, "bubble takeover must report sent=true, confirmed=false")
        } else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(bubbleMock.returnCount == 1 && bubbleMock.linkPressCount == 0 && bubbleMock.restoreCount == 0,
                   "must not resend, open link, or restore after bubble takeover")
    }

    // Takeover on open-only manual confirm before reveal: must NOT reveal or restore.
    let manualMock = MockWeComBackend()
    manualMock.onPollConfirm = { _ in
        manualMock.simulatedTakeoverReason = .chatSwitched
    }
    var manualOpts = LoginOptions()
    manualOpts.autoConfirm = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: manualOpts, backend: manualMock)
        throw AssertionFailure(description: "Expected userTakeover before manual reveal")
    } catch let err as WeComDriverError {
        guard case .userTakeover = err else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(manualMock.revealCount == 0 && manualMock.confirmPressCount == 0 && manualMock.restoreCount == 0,
                   "must not reveal or restore after takeover in manual mode")
    }

    // Takeover during waitForConfirmCompletion returning .failed: must report takeover, no close, no restore.
    let failMock = MockWeComBackend()
    failMock.completionResult = .failed("网络错误")
    failMock.onWaitCompletion = {
        failMock.simulatedTakeoverReason = .chatSwitched
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: failMock)
        throw AssertionFailure(description: "Expected userTakeover on post-submit failure")
    } catch let err as WeComDriverError {
        if case .userTakeover(_, _, _, let sent, let confirmAttempted, let confirmed) = err {
            try expect(sent && confirmAttempted && !confirmed, "post-submit failure takeover flags mismatch: \(err)")
        } else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(failMock.closeCount == 0 && failMock.restoreCount == 0, "must keep window and skip restore on failure+takeover")
    }

    // Takeover during waitForConfirmCompletion returning .timedOut: must report takeover, no close, no restore.
    let timeoutMock = MockWeComBackend()
    timeoutMock.completionResult = .timedOut
    timeoutMock.onWaitCompletion = {
        timeoutMock.currentHeader = "其他会话"
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: timeoutMock)
        throw AssertionFailure(description: "Expected userTakeover on post-submit timeout")
    } catch let err as WeComDriverError {
        if case .userTakeover(_, _, _, let sent, let confirmAttempted, let confirmed) = err {
            try expect(sent && confirmAttempted && !confirmed, "post-submit timeout takeover flags mismatch: \(err)")
        } else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(timeoutMock.closeCount == 0 && timeoutMock.restoreCount == 0, "must keep window and skip restore on timeout+takeover")
    }

    // Post-return failure caused by takeover must report takeover and skip restore.
    let postFailMock = MockWeComBackend()
    postFailMock.postReturnSucceeds = false
    postFailMock.onPostReturnFail = {
        postFailMock.simulatedTakeoverReason = .composeChanged
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: postFailMock)
        throw AssertionFailure(description: "Expected userTakeover when postReturnOnce aborts due to takeover")
    } catch let err as WeComDriverError {
        if case .userTakeover(_, _, let wroteLink, let sent, _, _) = err {
            try expect(wroteLink && !sent, "expected wroteLink=true, sent=false on aborted return: \(err)")
        } else {
            throw AssertionFailure(description: "expected userTakeover, got \(err)")
        }
        try expect(postFailMock.returnCount == 1 && postFailMock.restoreCount == 0, "must not resend or restore")
    }
}

runTest("flowEngineRealRestoreNeverMisreportsTakeoverAndStopsStealthOnce") {
    // Auto-confirm success with genuine chat restoration must not misreport takeover or double-stop stealth.
    let successMock = MockWeComBackend()
    successMock.restoredHeader = "其他同事"
    let successReport = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: successMock)
    try expect(
        successReport.outcome == .submittedConfirmed
            && successReport.confirmed
            && successReport.closedWindow
            && successReport.restoredChat
            && !successReport.takeoverDetected
            && successReport.takeoverNotice == nil,
        "real restore on success must not report takeover"
    )
    let successFeedback = LoginFeedback(report: successReport)
    guard successFeedback == .succeeded(systemPrompt: successReport.systemPrompt) else { throw AssertionFailure(description: "wrong succeeded feedback") }
    try expect(successFeedback.duration == 1.8 && !successFeedback.shouldNotify, "wrong succeeded notice policy")
    try expect(
        successMock.currentHeader == "其他同事"
            && successMock.markedTakeoverReasons.isEmpty
            && successMock.restoreCount == 1
            && successMock.stopStealthCount == 1
            && successMock.lifecycleEvents == ["restore", "stopStealth"],
        "unexpected success cleanup sequence: \(successMock.lifecycleEvents), marked=\(successMock.markedTakeoverReasons)"
    )

    // Failure cleanup with genuine chat restoration (pre-send focus failure).
    let focusFailMock = MockWeComBackend()
    focusFailMock.restoredHeader = "其他同事"
    focusFailMock.focusAvailable = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: focusFailMock)
        throw AssertionFailure(description: "Expected inputFocusUnavailable")
    } catch WeComDriverError.inputFocusUnavailable {
        try expect(
            focusFailMock.currentHeader == "其他同事"
                && focusFailMock.markedTakeoverReasons.isEmpty
                && focusFailMock.restoreCount == 1
                && focusFailMock.stopStealthCount == 1
                && focusFailMock.lifecycleEvents == ["restore", "stopStealth"],
            "unexpected failure cleanup sequence: \(focusFailMock.lifecycleEvents), marked=\(focusFailMock.markedTakeoverReasons)"
        )
    }

    // Failure cleanup with genuine chat restoration (confirm page timeout).
    let timeoutFailMock = MockWeComBackend()
    timeoutFailMock.restoredHeader = "其他同事"
    timeoutFailMock.confirmCandidates = [pendingPage]
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: timeoutFailMock, confirmPollTimeout: 0.02)
        throw AssertionFailure(description: "Expected confirmWindowTimeout")
    } catch WeComDriverError.confirmWindowTimeout {
        try expect(
            timeoutFailMock.currentHeader == "其他同事"
                && timeoutFailMock.markedTakeoverReasons.isEmpty
                && timeoutFailMock.restoreCount == 1
                && timeoutFailMock.stopStealthCount == 1
                && timeoutFailMock.lifecycleEvents == ["restore", "stopStealth"],
            "unexpected timeout cleanup sequence: \(timeoutFailMock.lifecycleEvents), marked=\(timeoutFailMock.markedTakeoverReasons)"
        )
    }

    // Manual confirm must restore before revealing/stopping stealth, report restoredChat, and stop stealth once.
    let manualMock = MockWeComBackend()
    manualMock.restoredHeader = "其他同事"
    var manualOpts = LoginOptions()
    manualOpts.autoConfirm = false
    let manualReport = try WeComFlowEngine.execute(url: validTestURL, options: manualOpts, backend: manualMock)
    try expect(
        manualReport.outcome == .openedForManualConfirm
            && !manualReport.confirmed
            && !manualReport.closedWindow
            && manualReport.restoredChat
            && !manualReport.takeoverDetected
            && manualReport.takeoverNotice == nil,
        "manual confirm must report restoredChat without takeover"
    )
    let manualFeedback = LoginFeedback(report: manualReport)
    guard manualFeedback == .manualConfirm(systemPrompt: manualReport.systemPrompt) else { throw AssertionFailure(description: "wrong manualConfirm feedback") }
    try expect(manualFeedback.duration == 2.5 && manualFeedback.shouldNotify, "wrong manualConfirm notice policy")
    try expect(
        manualMock.currentHeader == "其他同事"
            && manualMock.markedTakeoverReasons.isEmpty
            && manualMock.revealCount == 1
            && manualMock.restoreCount == 1
            && manualMock.stopStealthCount == 1
            && manualMock.lifecycleEvents == ["restore", "reveal", "stopStealth"],
        "unexpected manual cleanup sequence: \(manualMock.lifecycleEvents), marked=\(manualMock.markedTakeoverReasons)"
    )

    // Dry-run must stop stealth only once without restoring.
    let dryMock = MockWeComBackend()
    dryMock.restoredHeader = "其他同事"
    var dryOpts = LoginOptions()
    dryOpts.dryRun = true
    let dryReport = try WeComFlowEngine.execute(url: validTestURL, options: dryOpts, backend: dryMock)
    try expect(
        dryReport.outcome == .dryRunPassed
            && !dryReport.restoredChat
            && !dryReport.takeoverDetected
            && dryMock.restoreCount == 0
            && dryMock.stopStealthCount == 1
            && dryMock.lifecycleEvents == ["stopStealth"],
        "dryRun must stop stealth once without restoring: \(dryMock.lifecycleEvents)"
    )

    // User switch after closeConfirmWindow and before restore must still yield.
    let postCloseTakeover = MockWeComBackend()
    postCloseTakeover.restoredHeader = "其他同事"
    postCloseTakeover.onCloseConfirmWindow = {
        postCloseTakeover.currentHeader = "用户新切的群"
    }
    let postCloseReport = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: postCloseTakeover)
    try expect(
        postCloseReport.confirmed
            && postCloseReport.closedWindow
            && !postCloseReport.restoredChat
            && postCloseReport.takeoverDetected
            && postCloseReport.takeoverNotice != nil,
        "user switch before restore after closing window must yield"
    )
    let postCloseFeedback = LoginFeedback(report: postCloseReport)
    guard case .takeover(_, true) = postCloseFeedback else { throw AssertionFailure(description: "wrong takeover feedback") }
    try expect(postCloseFeedback.duration == 2.5 && postCloseFeedback.shouldNotify, "wrong takeover notice policy")
    try expect(
        postCloseTakeover.restoreCount == 0
            && postCloseTakeover.stopStealthCount == 1
            && postCloseTakeover.markedTakeoverReasons == [.chatSwitched]
            && postCloseTakeover.lifecycleEvents == ["markTakeover", "stopStealth"],
        "unexpected post-close takeover sequence: \(postCloseTakeover.lifecycleEvents)"
    )

    // User switch before restore on failure path must still report takeover and skip restore.
    let failTakeover = MockWeComBackend()
    failTakeover.restoredHeader = "其他同事"
    failTakeover.completionResult = .failed("网络错误")
    failTakeover.onWaitCompletion = {
        failTakeover.currentHeader = "用户新切的群"
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: failTakeover)
        throw AssertionFailure(description: "Expected userTakeover before failure cleanup restore")
    } catch WeComDriverError.userTakeover {
        try expect(
            failTakeover.restoreCount == 0
                && failTakeover.stopStealthCount == 1
                && failTakeover.markedTakeoverReasons == [.chatSwitched],
            "failure path must yield to user takeover before restore"
        )
    }

    // User switch before manual confirm reveal/restore must still yield.
    let manualTakeover = MockWeComBackend()
    manualTakeover.restoredHeader = "其他同事"
    manualTakeover.onPollConfirm = { _ in
        manualTakeover.currentHeader = "用户新切的群"
    }
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: manualOpts, backend: manualTakeover)
        throw AssertionFailure(description: "Expected userTakeover before manual reveal/restore")
    } catch WeComDriverError.userTakeover {
        try expect(
            manualTakeover.revealCount == 0
                && manualTakeover.restoreCount == 0
                && manualTakeover.stopStealthCount == 1
                && manualTakeover.markedTakeoverReasons == [.chatSwitched],
            "manual path must yield to user takeover before reveal/restore"
        )
    }
}

runTest("flowEngineAvoidsDuplicateHeaderChecksDuringPollingAndCleanup") {
    let mock = MockWeComBackend()
    mock.restoredHeader = "其他同事"
    mock.linkAppearsAfterReturn = false
    mock.pendingPolls = [[pendingPage], [pendingPage]]

    var bubblePolls = 0
    var bubbleHeaderSnapshots: [Int] = []
    mock.onHasNewMessageLink = {
        bubblePolls += 1
        bubbleHeaderSnapshots.append(mock.headerCheckCount)
        if bubblePolls == 3 {
            mock.preExistingLinks += 1
        }
    }

    var confirmHeaderSnapshots: [Int] = []
    mock.onPollConfirm = { _ in
        confirmHeaderSnapshots.append(mock.headerCheckCount)
    }

    var completionHeaderCount = 0
    mock.onWaitCompletion = {
        completionHeaderCount = mock.headerCheckCount
    }

    var opts = LoginOptions()
    opts.closeConfirmWindow = false
    let report = try WeComFlowEngine.execute(url: validTestURL, options: opts, backend: mock)

    try expect(
        report.confirmed
            && report.restoredChat
            && !report.takeoverDetected
            && mock.currentHeader == "其他同事"
            && mock.markedTakeoverReasons.isEmpty
            && mock.restoreCount == 1
            && mock.stopStealthCount == 1,
        "polling check flow must succeed and restore cleanly once"
    )
    try expect(
        bubbleHeaderSnapshots == [5, 6, 7],
        "expected exactly 1 header check per bubble poll without duplicate pre-compose check, got \(bubbleHeaderSnapshots)"
    )
    try expect(
        confirmHeaderSnapshots == [9, 10, 11],
        "expected exactly 1 header check per confirm poll, got \(confirmHeaderSnapshots)"
    )
    try expect(
        completionHeaderCount == 12 && mock.headerCheckCount == 13,
        "expected 1 check before confirm and 1 check in cleanup when not closing window, got completion=\(completionHeaderCount) total=\(mock.headerCheckCount)"
    )
}

private func makeMenuCandidate(
    id: Int = 1,
    container: CGRect = CGRect(x: 411, y: 64, width: 1299, height: 911),
    containerRoles: [String] = ["AXSplitGroup", kAXButtonRole],
    content: CGRect = CGRect(x: 411, y: 64, width: 1299, height: 870),
    contentRoles: [String] = [kAXScrollAreaRole],
    button: CGRect = CGRect(x: 1652, y: 933, width: 59, height: 43),
    title: String = "",
    desc: String = "",
    help: String = "",
    identifier: String = "",
    subrole: String = "",
    value: String = "",
    childCount: Int = 0,
    enabled: Bool = true,
    actions: [String] = [kAXPressAction],
    inMainWindow: Bool = true
) -> MenuModeToggleCandidate<Int> {
    MenuModeToggleCandidate(
        element: id,
        containerFrame: container,
        containerChildRoles: containerRoles,
        contentFrame: content,
        contentChildRoles: contentRoles,
        buttonFrame: button,
        buttonTitle: title,
        buttonDescription: desc,
        buttonHelp: help,
        buttonIdentifier: identifier,
        buttonSubrole: subrole,
        buttonValue: value,
        buttonChildCount: childCount,
        buttonEnabled: enabled,
        buttonActions: actions,
        buttonInMainWindow: inMainWindow
    )
}

runTest("menuModeToggleMatchesObservedLayoutAndResizeWithinTolerance") {
    let observedWin = CGRect(x: 0, y: 0, width: 1710, height: 975)
    let observed = makeMenuCandidate()
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: observedWin, candidates: [observed]) == .found(1),
        "observed WeCom menu-mode toggle layout must match"
    )
    try expect(
        WeComDriver.decideMenuModeToggleAction(
            hasExistingEditor: false,
            dryRun: false,
            hasTakeover: false,
            headerMatches: true,
            selectedRowMatches: true,
            toggleMatch: .found(1)
        ) == .press(1),
        "unique validated button with safe guards must return .press(1)"
    )

    // Translated & resized window, including negative display origin.
    let resizedWin = CGRect(x: 200, y: 120, width: 1280, height: 760)
    let resized = makeMenuCandidate(
        id: 2,
        container: CGRect(x: 512, y: 180, width: 968, height: 700),
        content: CGRect(x: 512, y: 180, width: 968, height: 660),
        button: CGRect(x: 1424, y: 839, width: 57, height: 42)
    )
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: resizedWin, candidates: [resized]) == .found(2),
        "translated and resized window with same structure must match"
    )
    let negWin = CGRect(x: -1440, y: -100, width: 1440, height: 900)
    let neg = makeMenuCandidate(
        id: 3,
        container: CGRect(x: -1080, y: -36, width: 1080, height: 836),
        content: CGRect(x: -1080, y: -36, width: 1080, height: 796),
        button: CGRect(x: -58, y: 758, width: 60, height: 44)
    )
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: negWin, candidates: [neg]) == .found(3),
        "negative monitor origin within 2pt tolerance must match"
    )

    let edgeTol = makeMenuCandidate(button: CGRect(x: 1653, y: 932, width: 59, height: 45))
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: observedWin, candidates: [edgeTol]) == .found(1),
        "2pt corner and content-bottom tolerance must pass"
    )
    let overTol = makeMenuCandidate(button: CGRect(x: 1654, y: 933, width: 59, height: 43))
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: observedWin, candidates: [overTol]) == .notFound,
        "3pt corner offset must be rejected"
    )
}

runTest("menuModeToggleRejectsFakeButtonsWrongStructureAndAmbiguity") {
    let win = CGRect(x: 0, y: 0, width: 1710, height: 975)
    let fakeButtons: [(String, MenuModeToggleCandidate<Int>)] = [
        ("title", makeMenuCandidate(title: "切换")),
        ("desc", makeMenuCandidate(desc: "菜单")),
        ("help", makeMenuCandidate(help: "切换输入")),
        ("identifier", makeMenuCandidate(identifier: "menu_btn")),
        ("subrole", makeMenuCandidate(subrole: "AXCloseButton")),
        ("value", makeMenuCandidate(value: "1")),
        ("has child", makeMenuCandidate(childCount: 1)),
        ("no AXPress", makeMenuCandidate(actions: ["AXShowMenu"])),
        ("other window", makeMenuCandidate(inMainWindow: false)),
        ("wider than observed", makeMenuCandidate(button: CGRect(x: 1620, y: 933, width: 91, height: 43))),
        ("taller than observed", makeMenuCandidate(content: CGRect(x: 411, y: 64, width: 1299, height: 864),
                                                  button: CGRect(x: 1652, y: 927, width: 59, height: 49))),
        ("full-width button", makeMenuCandidate(button: CGRect(x: 411, y: 933, width: 1299, height: 43)))
    ]
    for (name, fake) in fakeButtons {
        try expect(
            WeComDriver.resolveMenuModeToggle(windowFrame: win, candidates: [fake]) == .notFound,
            "fake button (\(name)) must be rejected"
        )
    }

    let wrongStructures: [(String, MenuModeToggleCandidate<Int>)] = [
        ("3 children", makeMenuCandidate(containerRoles: ["AXSplitGroup", kAXButtonRole, "AXGroup"])),
        ("reversed children", makeMenuCandidate(containerRoles: [kAXButtonRole, "AXSplitGroup"])),
        ("table content", makeMenuCandidate(contentRoles: [kAXTableRole])),
        ("web content", makeMenuCandidate(contentRoles: ["AXWebArea"])),
        ("2 content children", makeMenuCandidate(contentRoles: [kAXScrollAreaRole, kAXStaticTextRole])),
        ("narrow container", makeMenuCandidate(container: CGRect(x: 1310, y: 64, width: 400, height: 911), content: CGRect(x: 1310, y: 64, width: 400, height: 870))),
        ("inside sidebar", makeMenuCandidate(container: CGRect(x: 180, y: 64, width: 1530, height: 911), content: CGRect(x: 180, y: 64, width: 1530, height: 870))),
        ("content gap 3pt", makeMenuCandidate(content: CGRect(x: 411, y: 64, width: 1299, height: 866))),
        ("content left shift", makeMenuCandidate(content: CGRect(x: 414, y: 64, width: 1296, height: 870)))
    ]
    for (name, bad) in wrongStructures {
        try expect(
            WeComDriver.resolveMenuModeToggle(windowFrame: win, candidates: [bad]) == .notFound,
            "wrong structure (\(name)) must be rejected"
        )
    }

    let disabled = makeMenuCandidate(enabled: false)
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: win, candidates: [disabled]) == .disabled,
        "matching disabled button must report .disabled"
    )
    let first = makeMenuCandidate(id: 1)
    try expect(
        WeComDriver.resolveMenuModeToggle(windowFrame: win, candidates: [first, disabled]) == .ambiguous(2),
        "duplicate matching structures must report .ambiguous(2) even if one is disabled"
    )
}

runTest("menuModeToggleDecisionRespectsEditorTakeoverAndRowGuards") {
    try expect(
        WeComDriver.decideMenuModeToggleAction(
            hasExistingEditor: true,
            dryRun: false,
            hasTakeover: false,
            headerMatches: true,
            selectedRowMatches: true,
            toggleMatch: MenuModeToggleMatch<Int>.ambiguous(2)
        ) == .skipExistingEditor,
        "existing editor must skip toggle lookup/press"
    )

    let stops: [(String, MenuModeToggleDecision<Int>)] = [
        ("dryRun", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: true, hasTakeover: false, headerMatches: true, selectedRowMatches: true, toggleMatch: .found(1))),
        ("takeover", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: false, hasTakeover: true, headerMatches: true, selectedRowMatches: true, toggleMatch: .found(1))),
        ("headerMismatch", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: false, hasTakeover: false, headerMatches: false, selectedRowMatches: true, toggleMatch: .found(1))),
        ("selectedMismatch", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: false, hasTakeover: false, headerMatches: true, selectedRowMatches: false, toggleMatch: .found(1))),
        ("disabled", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: false, hasTakeover: false, headerMatches: true, selectedRowMatches: true, toggleMatch: .disabled)),
        ("ambiguous", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: false, hasTakeover: false, headerMatches: true, selectedRowMatches: true, toggleMatch: .ambiguous(2))),
        ("notFound", WeComDriver.decideMenuModeToggleAction(hasExistingEditor: false, dryRun: false, hasTakeover: false, headerMatches: true, selectedRowMatches: true, toggleMatch: .notFound))
    ]
    for (name, decision) in stops {
        if case .stop(let reason) = decision {
            try expect(!reason.isEmpty, "\(name) stop reason must be non-empty")
        } else {
            throw AssertionFailure(description: "\(name) must stop, got \(decision)")
        }
    }

    let previewOnlySelected = WeComDriver.primaryTitleMatches(
        "目标应用",
        texts: [("目标应用", 20), ("其他会话", 10)],
        minY: { CGFloat($0) }
    )
    try expect(!previewOnlySelected, "preview-only row text must not satisfy selected row guard")
}

// MARK: - Snipaste Integration Tests

runTest("hotKeySpecFunctionKeysAndConflicts") {
    let f1 = HotKeySpec(keyCode: UInt32(kVK_F1), carbonModifiers: 0)
    try expect(f1.isFunctionKey, "kVK_F1 must be recognized as function key")
    try expect(f1.validationError() == nil, "bare F1 must be allowed")
    try expect(f1.displayString == "F1", "expected F1, got \(f1.displayString)")

    let f12 = HotKeySpec(keyCode: UInt32(kVK_F12), carbonModifiers: UInt32(shiftKey))
    try expect(f12.isFunctionKey, "kVK_F12 must be recognized as function key")
    try expect(f12.validationError() == nil, "Shift+F12 must be allowed")

    try expect(HotKeySpec.functionKeyCodes.count == 20, "all 20 F-keys must be listed explicitly")
    let f20 = HotKeySpec(keyCode: UInt32(kVK_F20), carbonModifiers: 0)
    try expect(f20.isFunctionKey && f20.displayString == "F20", "F20 must be recognized as function key")
    let nonFKey = HotKeySpec(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: 0)
    try expect(!nonFKey.isFunctionKey, "P must not be a function key")
    try expect(nonFKey.validationError() == nil, "bare P should be allowed in Snipaste style")

    let bindings: [HotKeyAction: HotKeySpec] = [
        .capture: .defaultShortcut,
        .captureOnly: .defaultCaptureOnlyShortcut,
        .pasteToPin: .defaultPastePinShortcut,
        .toggleHidePins: .defaultToggleHidePinsShortcut
    ]
    try expect(HotKeyAction.allCases.count == 11, "expected 11 Snipaste-aligned hotkey actions")
    try expect(HotKeyAction.actions(in: .capture).count == 6, "expected 6 capture actions")
    try expect(HotKeyAction.actions(in: .pin).count == 4, "expected 4 pin actions")
    try expect(HotKeyAction.actions(in: .system).count == 1, "expected 1 system action")
    try expect(HotKeyAction.captureAndCopy.defaultSpec == nil, "captureAndCopy should default to unbound")
    try expect(HotKeyAction.captureAndPin.defaultSpec == nil, "captureAndPin should default to unbound")
    try expect(HotKeyAction.captureOnly.defaultSpec?.displayString == "⌥⇧A", "captureOnly default should be ⌥⇧A, got \(String(describing: HotKeyAction.captureOnly.defaultSpec?.displayString))")
    let boundDefaults = HotKeyAction.allCases.filter { $0.defaultSpec != nil }.count
    try expect(boundDefaults == 4, "expected 4 default-bound actions and 7 unbound advanced actions")
    try expect(
        HotKeySpec.conflict(for: .defaultCaptureOnlyShortcut, action: .capture, in: bindings) == .captureOnly,
        "assigning captureOnly shortcut to capture must report conflict"
    )
    try expect(
        HotKeySpec.conflict(for: .defaultPastePinShortcut, action: .capture, in: bindings) == .pasteToPin,
        "assigning pasteToPin shortcut to capture must report conflict"
    )
    try expect(
        HotKeySpec.conflict(for: .defaultShortcut, action: .capture, in: bindings) == nil,
        "keeping own shortcut must not conflict with self"
    )
    try expect(
        HotKeySpec.conflict(for: f1, action: .capture, in: bindings) == nil,
        "unused F1 must not conflict"
    )
}

runTest("selectionQRAutoLoginCoexistence") {
    let validQR = SelectionActionRoute.weComLogin(url: "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=abc", host: "open.work.weixin.qq.com")
    let normal = SelectionActionRoute.normalImage
    let unlisted = SelectionActionRoute.unlistedQR(url: "https://sso.example.com/login?token=x", host: "sso.example.com", redactedURL: "https://sso.example.com/login?token=<redacted:len1>")

    try expect(
        SelectionRouter.shouldAutoLoginOnQR(route: validQR, autoLoginEnabled: true, source: .manualDrag(optionHeld: false)),
        "manual drag without Option must auto-login"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: validQR, autoLoginEnabled: true, source: .manualDrag(optionHeld: true)),
        "manual drag holding Option must skip auto-login"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: validQR, autoLoginEnabled: true, source: .smartSnapClick),
        "single-click smart snap must stay in toolbar"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: validQR, autoLoginEnabled: true, source: .editedSelection),
        "edited selection must stay in toolbar"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: validQR, autoLoginEnabled: true, source: .historyReplay),
        "history replay must never auto-login"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: validQR, autoLoginEnabled: false, source: .manualDrag(optionHeld: false)),
        "disabled autoLogin must not auto-login"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: normal, autoLoginEnabled: true, source: .manualDrag(optionHeld: false)),
        "normal image must never auto-login"
    )
    try expect(
        !SelectionRouter.shouldAutoLoginOnQR(route: unlisted, autoLoginEnabled: true, source: .manualDrag(optionHeld: false)),
        "unlisted QR must never auto-login"
    )
}

runTest("selectionGeometryResizeNudgeAndWindowSnap") {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let initial = CGRect(x: 100, y: 100, width: 200, height: 150)

    let tr = SelectionGeometry.handlePoint(.topRight, in: initial)
    try expect(tr == CGPoint(x: 300, y: 250), "topRight handle mismatch: \(tr)")
    try expect(SelectionGeometry.hitTestHandle(at: CGPoint(x: 303, y: 248), in: initial) == .topRight, "hitTest topRight failed")
    try expect(SelectionGeometry.hitTestHandle(at: CGPoint(x: 200, y: 175), in: initial) == nil, "interior should not hit handle")

    let shrunk = SelectionGeometry.resizedRect(from: initial, handle: .right, to: CGPoint(x: 90, y: 175), bounds: bounds, minSize: 16)
    try expect(shrunk.minX == 100 && shrunk.width == 16, "right resize must clamp at minSize without shifting left anchor, got \(shrunk)")

    let topClamped = SelectionGeometry.resizedRect(from: initial, handle: .top, to: CGPoint(x: 200, y: 950), bounds: bounds, minSize: 16)
    try expect(topClamped.maxY == 800 && topClamped.minY == 100, "top resize must clamp inside bounds, got \(topClamped)")

    let nudged = SelectionGeometry.nudgedRect(initial, dx: -200, dy: 900, bounds: bounds)
    try expect(nudged.origin.x == 0 && nudged.maxY == 800 && nudged.size == initial.size, "nudge must clamp cleanly, got \(nudged)")

    let appKit = SelectionGeometry.convertCGWindowRectToAppKit(CGRect(x: 50, y: 100, width: 300, height: 200), primaryDisplayHeight: 1080)
    try expect(appKit == CGRect(x: 50, y: 780, width: 300, height: 200), "Quartz->AppKit Y flip mismatch: \(appKit)")

    let snap = SelectionGeometry.windowSnapRect(
        at: CGPoint(x: 150, y: 150),
        candidates: [CGRect(x: 120, y: 120, width: 100, height: 100), bounds],
        displayBounds: bounds
    )
    try expect(snap == CGRect(x: 120, y: 120, width: 100, height: 100), "window snap must pick frontmost candidate")
}

runTest("colorSamplerPixelAndColorParsing") {
    let w = 2, h = 2
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: w,
              height: h,
              bitsPerComponent: 8,
              bytesPerRow: w * 4,
              space: srgb,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ) else {
        throw AssertionFailure(description: "failed to allocate test bitmap")
    }
    // Top-left (CG y=0..1, AppKit y=1..2) = red; Bottom-right (CG y=1..2, AppKit y=0..1) = blue
    ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 1, width: 1, height: 1))
    ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    ctx.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
    guard let img = ctx.makeImage() else { throw AssertionFailure(description: "makeImage failed") }

    let topLeft = ColorSampler.samplePixel(in: img, atViewPoint: CGPoint(x: 10, y: 90), viewSize: CGSize(width: 100, height: 100))
    try expect(topLeft?.hexString == "#FF0000", "expected red at AppKit top-left, got \(String(describing: topLeft))")
    let bottomRight = ColorSampler.samplePixel(in: img, atViewPoint: CGPoint(x: 90, y: 10), viewSize: CGSize(width: 100, height: 100))
    try expect(bottomRight?.hexString == "#0000FF", "expected blue at AppKit bottom-right, got \(String(describing: bottomRight))")

    try expect(ColorSampler.parseColorString("#f0a")?.hexString == "#FF00AA", "#RGB failed")
    try expect(ColorSampler.parseColorString("#112233")?.rgbString == "rgb(17, 34, 51)", "#RRGGBB failed")
    try expect(ColorSampler.parseColorString("#11223380")?.a == 128, "#RRGGBBAA alpha failed")
    try expect(ColorSampler.parseColorString("rgb(12, 34, 56)")?.hexString == "#0C2238", "rgb() failed")
    try expect(ColorSampler.parseColorString("rgba(12, 34, 56, 0.5)")?.a == 128, "rgba() failed")
    try expect(ColorSampler.parseColorString("rgb(300, 0, 0)") == nil, "out-of-range rgb must be rejected")
    try expect(ColorSampler.parseColorString("#12345") == nil, "invalid hex length must be rejected")
    try expect(ColorSampler.parseColorString("not a color #fff") == nil, "extra text must be rejected")
}

runTest("annotationDocumentUndoRedoHitTestAndStepNumber") {
    var doc = AnnotationDocument()
    try expect(doc.nextStepNumber == 1, "initial step number should be 1")
    let rectItem = AnnotationItem(kind: .rectangle(rect: CGRect(x: 10, y: 10, width: 100, height: 60)), color: .red, lineWidth: 3)
    let step1 = AnnotationItem(kind: .stepNumber(center: CGPoint(x: 50, y: 50), number: doc.nextStepNumber, radius: 14), color: .blue, lineWidth: 2)
    doc.append(rectItem)
    doc.append(step1)
    try expect(doc.nextStepNumber == 2, "next step number should advance to 2")
    try expect(doc.hitTest(at: CGPoint(x: 52, y: 52)) == step1.id, "topmost step badge should win hitTest")
    try expect(doc.hitTest(at: CGPoint(x: 10, y: 40)) == rectItem.id, "border point should hit rectangle")

    doc.beginInteractionUndoSnapshot()
    doc.translateItem(id: step1.id, dx: 20, dy: 10)
    try expect(doc.hitTest(at: CGPoint(x: 70, y: 60)) == step1.id, "translated step badge should hit at new position")
    try expect(doc.undo(), "undo translation should succeed")
    try expect(doc.hitTest(at: CGPoint(x: 50, y: 50)) == step1.id, "undo should restore step position")
    try expect(doc.redo(), "redo translation should succeed")
    try expect(doc.hitTest(at: CGPoint(x: 70, y: 60)) == step1.id, "redo should reapply step position")

    doc.selectedID = step1.id
    try expect(doc.deleteSelected(), "deleteSelected should remove selected item")
    try expect(doc.items.count == 1 && doc.selectedID == nil, "one item should remain after delete")
}

runTest("annotationRendererRetinaCompositeAndMosaic") {
    let w = 200, h = 100
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
              data: nil,
              width: w,
              height: h,
              bitsPerComponent: 8,
              bytesPerRow: w * 4,
              space: srgb,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
          ) else {
        throw AssertionFailure(description: "bitmap creation failed")
    }
    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 20, y: 20, width: 40, height: 40))
    guard let base = ctx.makeImage() else { throw AssertionFailure(description: "makeImage failed") }

    let items: [AnnotationItem] = [
        AnnotationItem(kind: .rectangle(rect: CGRect(x: 5, y: 5, width: 80, height: 40)), color: .red, lineWidth: 3),
        AnnotationItem(kind: .arrow(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 60, y: 30)), color: .blue, lineWidth: 3),
        AnnotationItem(kind: .mosaic(rect: CGRect(x: 10, y: 10, width: 30, height: 25), blockSize: 8), color: .black, lineWidth: 1),
        AnnotationItem(kind: .blur(rect: CGRect(x: 45, y: 10, width: 30, height: 25), radius: 6), color: .black, lineWidth: 1),
        AnnotationItem(kind: .stepNumber(center: CGPoint(x: 75, y: 35), number: 1, radius: 10), color: .green, lineWidth: 2),
        AnnotationItem(kind: .text(origin: CGPoint(x: 15, y: 40), text: "OK", fontSize: 14), color: .orange, lineWidth: 2)
    ]

    guard let out = AnnotationRenderer.renderComposite(
        baseImage: base,
        selectionInView: CGRect(x: 0, y: 0, width: 100, height: 50),
        viewSize: CGSize(width: 100, height: 50),
        items: items
    ) else {
        throw AssertionFailure(description: "renderComposite returned nil")
    }
    try expect(out.width == 200 && out.height == 100, "Retina composite must preserve full pixel dimensions, got \(out.width)x\(out.height)")
}

runTest("captureHistoryStoreRingBufferAndQRExclusion") {
    let blank = try makeQRImage([])
    let store = CaptureHistoryStore(maxCount: 3)

    let qrEntry = CaptureHistoryEntry(
        displayID: 1,
        displaySize: CGSize(width: 100, height: 100),
        selectionRect: CGRect(x: 0, y: 0, width: 50, height: 50),
        annotations: [],
        baseCroppedImage: blank,
        renderedImage: blank
    )
    try expect(!store.record(qrEntry, isWeComQR: true), "WeCom QR capture must be rejected from history")
    try expect(store.isEmpty, "history must stay empty after rejected QR capture")

    var ids: [UUID] = []
    for i in 0..<5 {
        let e = CaptureHistoryEntry(
            displayID: 1,
            displaySize: CGSize(width: 100 + i, height: 100),
            selectionRect: CGRect(x: 0, y: 0, width: 50, height: 50),
            annotations: [],
            baseCroppedImage: blank,
            renderedImage: blank
        )
        ids.append(e.id)
        try expect(store.record(e, isWeComQR: false), "plain capture must be recorded")
    }
    try expect(store.count == 3, "history must cap at maxCount 3")
    try expect(store.entry(at: 0)?.id == ids[4], "newest entry must be at index 0")
    try expect(store.entry(at: 2)?.id == ids[2], "oldest retained entry must be ids[2]")
    store.clear()
    try expect(store.isEmpty, "clear must empty history")
}

runTest("clipboardPinParserClassification") {
    let pngURL = URL(fileURLWithPath: "/tmp/example.PNG")
    let txtURL = URL(fileURLWithPath: "/tmp/notes.txt")
    try expect(ClipboardPinParser.classify(fileURLs: [txtURL, pngURL], string: "hello") == .imageFileURL(pngURL), "image file URL should take precedence")
    try expect(ClipboardPinParser.classify(fileURLs: [], string: "  #3366FF  ") == .color(SampledRGBAColor(r: 0x33, g: 0x66, b: 0xFF), originalText: "#3366FF"), "hex color should classify as .color")
    try expect(ClipboardPinParser.classify(fileURLs: [], string: "  indented code") == .text("  indented code"), "plain text should preserve indentation")
    try expect(ClipboardPinParser.classify(fileURLs: [], string: "   \n\t ") == .empty, "whitespace-only string should classify as .empty")
}

runTest("doubleTapModifierDetectorBehavior") {
    let detector = DoubleTapModifierDetector(maxTapDuration: 0.35, maxDoubleTapInterval: 0.38)

    // Clean double-tap Option triggers once
    try expect(detector.handleFlagsChanged(activeModifiers: [.option], timestamp: 1.00) == nil, "first down")
    try expect(detector.handleFlagsChanged(activeModifiers: [], timestamp: 1.10) == nil, "first up")
    try expect(detector.handleFlagsChanged(activeModifiers: [.option], timestamp: 1.25) == nil, "second down")
    try expect(detector.handleFlagsChanged(activeModifiers: [], timestamp: 1.32) == .option, "second up must trigger .option")

    // Immediate 3rd tap must NOT re-trigger
    try expect(detector.handleFlagsChanged(activeModifiers: [.option], timestamp: 1.42) == nil, "third down")
    try expect(detector.handleFlagsChanged(activeModifiers: [], timestamp: 1.48) == nil, "third up must not re-trigger")

    // Slow interval (>0.38s) must NOT trigger
    detector.reset()
    _ = detector.handleFlagsChanged(activeModifiers: [.command], timestamp: 2.00)
    _ = detector.handleFlagsChanged(activeModifiers: [], timestamp: 2.10)
    _ = detector.handleFlagsChanged(activeModifiers: [.command], timestamp: 2.60)
    try expect(detector.handleFlagsChanged(activeModifiers: [], timestamp: 2.68) == nil, "slow double tap must not trigger")

    // Pressing ⌘C twice must NEVER false-trigger double-tap ⌘
    detector.reset()
    _ = detector.handleFlagsChanged(activeModifiers: [.command], timestamp: 3.00)
    detector.handleOtherKeyDown()
    _ = detector.handleFlagsChanged(activeModifiers: [], timestamp: 3.12)
    _ = detector.handleFlagsChanged(activeModifiers: [.command], timestamp: 3.22)
    detector.handleOtherKeyDown()
    try expect(detector.handleFlagsChanged(activeModifiers: [], timestamp: 3.30) == nil, "⌘C twice must never trigger double-tap ⌘")

    // Holding two modifiers together cancels tap sequence
    detector.reset()
    _ = detector.handleFlagsChanged(activeModifiers: [.shift], timestamp: 4.00)
    _ = detector.handleFlagsChanged(activeModifiers: [.shift, .command], timestamp: 4.05)
    _ = detector.handleFlagsChanged(activeModifiers: [], timestamp: 4.12)
    _ = detector.handleFlagsChanged(activeModifiers: [.shift], timestamp: 4.20)
    try expect(detector.handleFlagsChanged(activeModifiers: [], timestamp: 4.26) == nil, "multi-modifier chord must cancel double-tap")
}

runTest("snipasteCategoryPinToggleAndDigitToolMapping") {
    try expect(!PinInteractionLogic.nextClickThroughAllState(totalPins: 0, clickThroughCount: 0), "0 pins should not enable click-through")
    try expect(PinInteractionLogic.nextClickThroughAllState(totalPins: 3, clickThroughCount: 0), "3 interactive pins should turn click-through ON")
    try expect(PinInteractionLogic.nextClickThroughAllState(totalPins: 3, clickThroughCount: 1), "mixed pins should turn all click-through ON")
    try expect(!PinInteractionLogic.nextClickThroughAllState(totalPins: 3, clickThroughCount: 3), "all click-through pins should toggle OFF")

    try expect(SelectionGeometry.annotationTool(forDigitKey: "1", mosaicUsesBlur: false) == .rectangle, "1 -> rectangle")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "2", mosaicUsesBlur: false) == .ellipse, "2 -> ellipse")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "3", mosaicUsesBlur: false) == .arrow, "3 -> arrow")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "4", mosaicUsesBlur: false) == .pen, "4 -> pen")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "5", mosaicUsesBlur: false) == .highlighter, "5 -> highlighter")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "6", mosaicUsesBlur: false) == .mosaic, "6 -> mosaic")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "6", mosaicUsesBlur: true) == .blur, "6 (blur mode) -> blur")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "7", mosaicUsesBlur: false) == .text, "7 -> text")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "8", mosaicUsesBlur: false) == .stepNumber, "8 -> stepNumber")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "9", mosaicUsesBlur: false) == nil, "9 should be unmapped")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "0", mosaicUsesBlur: false) == nil, "0 should be unmapped")
    try expect(SelectionGeometry.annotationTool(forDigitKey: "a", mosaicUsesBlur: false) == nil, "a should be unmapped")
}

// MARK: - Auto-Updater Tests

runTest("semanticVersionParsingAndOrdering") {
    guard let v120 = SemanticVersion(parsing: "v1.2.0"),
          let v12 = SemanticVersion(parsing: "1.2"),
          let v121 = SemanticVersion(parsing: "1.2.1"),
          let v200 = SemanticVersion(parsing: "V2.0.0"),
          let v120Beta1 = SemanticVersion(parsing: "1.2.0-beta.1"),
          let v120Beta2 = SemanticVersion(parsing: "1.2.0-beta.2"),
          let v120Beta10 = SemanticVersion(parsing: "1.2.0-beta.10") else {
        throw AssertionFailure(description: "valid semantic versions failed to parse")
    }
    try expect(v120 == v12, "1.2 should equal v1.2.0")
    try expect(v120.displayString == "v1.2.0", "displayString mismatch")
    try expect(v120Beta1 < v120Beta2, "beta.1 < beta.2")
    try expect(v120Beta2 < v120Beta10, "beta.2 < beta.10 numeric comparison")
    try expect(v120Beta10 < v120, "pre-release must sort before release")
    try expect(v120 < v121 && v121 < v200, "basic SemVer ordering failed")

    try expect(SemanticVersion(parsing: "") == nil, "empty must fail")
    try expect(SemanticVersion(parsing: "1") == nil, "single component must fail")
    try expect(SemanticVersion(parsing: "1.2.x") == nil, "non-numeric patch must fail")
    try expect(SemanticVersion(parsing: "1.2.3-") == nil, "empty pre-release must fail")
}

runTest("updateCheckerGitHubJSONAndAssetSelection") {
    let json = #"""
    {
      "tag_name": "v1.3.0",
      "name": "v1.3.0 — 测试发布",
      "body": "- 新增自动更新\n- 修复问题",
      "html_url": "https://github.com/nan-988/WeComLoginHelper/releases/tag/v1.3.0",
      "published_at": "2026-12-25T10:00:00Z",
      "draft": false,
      "prerelease": false,
      "assets": [
        {
          "name": "evil.zip",
          "browser_download_url": "https://evil.example.com/evil.zip",
          "size": 1024
        },
        {
          "name": "WeComLoginHelper-1.3.0-universal.zip",
          "browser_download_url": "https://github.com/nan-988/WeComLoginHelper/releases/download/v1.3.0/WeComLoginHelper-1.3.0-universal.zip",
          "size": 2500000
        },
        {
          "name": "企微登录助手-1.3.0.dmg",
          "browser_download_url": "https://objects.githubusercontent.com/release/dmg",
          "size": 2600000
        },
        {
          "name": "SHA256SUMS.txt",
          "browser_download_url": "https://github.com/nan-988/WeComLoginHelper/releases/download/v1.3.0/SHA256SUMS.txt",
          "size": 200
        }
      ]
    }
    """#.data(using: .utf8)!

    let info = try UpdateChecker.parseGitHubReleaseJSON(json)
    try expect(info.version == SemanticVersion(major: 1, minor: 3, patch: 0), "version mismatch")
    try expect(info.zipAsset?.name == "WeComLoginHelper-1.3.0-universal.zip", "must ignore untrusted host zip and select universal zip")
    try expect(info.dmgAsset?.name == "企微登录助手-1.3.0.dmg", "dmg asset mismatch")
    try expect(info.checksumAsset?.name == "SHA256SUMS.txt", "checksum asset mismatch")
    try expect(info.supportsAutoInstall, "zip + checksum should enable auto-install")

    let httpURL = URL(string: "http://github.com/nan-988/WeComLoginHelper/releases/download/v1.3.0/a.zip")!
    let userinfoURL = URL(string: "https://user:pass@github.com/a.zip")!
    let portURL = URL(string: "https://github.com:8443/a.zip")!
    try expect(!UpdateChecker.isAllowedDownloadURL(httpURL), "http URL must be rejected")
    try expect(!UpdateChecker.isAllowedDownloadURL(userinfoURL), "userinfo URL must be rejected")
    try expect(!UpdateChecker.isAllowedDownloadURL(portURL), "non-443 port URL must be rejected")

    let draftJSON = #"{"tag_name":"v1.4.0","html_url":"https://github.com/nan-988/WeComLoginHelper/releases/tag/v1.4.0","draft":true}"#.data(using: .utf8)!
    var sawDraftError = false
    do {
        _ = try UpdateChecker.parseGitHubReleaseJSON(draftJSON)
    } catch UpdateCheckerError.draftOrInvalidRelease {
        sawDraftError = true
    }
    try expect(sawDraftError, "draft release must be rejected")
}

runTest("updateCheckerEvaluationAndSkipLogic") {
    let rel = ReleaseInfo(
        tagName: "v1.3.0",
        version: SemanticVersion(major: 1, minor: 3, patch: 0),
        title: "v1.3.0",
        notes: "notes",
        htmlURL: URL(string: "https://github.com/nan-988/WeComLoginHelper/releases/tag/v1.3.0")!,
        publishedAt: nil,
        zipAsset: nil,
        dmgAsset: nil,
        checksumAsset: nil
    )
    try expect(UpdateChecker.evaluate(currentVersion: "1.3.0", release: rel, skippedVersion: nil, ignoreSkipped: false) == .upToDate(current: rel.version, latest: rel.version), "equal version must be upToDate")
    try expect(UpdateChecker.evaluate(currentVersion: "1.4.0", release: rel, skippedVersion: nil, ignoreSkipped: false) == .upToDate(current: SemanticVersion(major: 1, minor: 4, patch: 0), latest: rel.version), "newer current must be upToDate")
    try expect(UpdateChecker.evaluate(currentVersion: "1.2.0", release: rel, skippedVersion: "v1.3.0", ignoreSkipped: false) == .skipped(rel), "skipped version must be respected in background")
    try expect(UpdateChecker.evaluate(currentVersion: "1.2.0", release: rel, skippedVersion: "1.3.0", ignoreSkipped: true) == .updateAvailable(rel), "interactive check must ignore skipped version")
    try expect(UpdateChecker.evaluate(currentVersion: "1.2.0", release: rel, skippedVersion: "1.2.5", ignoreSkipped: false) == .updateAvailable(rel), "newer version than skipped must notify")
}

runTest("updateCheckerSHA256ParsingAndVerification") {
    let payload = Data("hello-wecom-update".utf8)
    let digest = UpdateChecker.sha256Hex(of: payload)
    try expect(digest.count == 64, "SHA256 hex length must be 64")
    try expect(UpdateChecker.verifySHA256(data: payload, expectedHex: digest.uppercased()), "uppercase valid digest must pass")
    try expect(!UpdateChecker.verifySHA256(data: Data("tampered".utf8), expectedHex: digest), "tampered data must fail")
    try expect(!UpdateChecker.verifySHA256(data: payload, expectedHex: "short"), "invalid hex must fail")

    let sums = """
    # comment
    \(digest)  WeComLoginHelper-1.3.0-universal.zip
    0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef *./企微登录助手-1.3.0.dmg
    """
    try expect(UpdateChecker.parseSHA256Sums(sums, matchingFileName: "WeComLoginHelper-1.3.0-universal.zip") == digest, "standard two-space format failed")
    try expect(UpdateChecker.parseSHA256Sums(sums, matchingFileName: "企微登录助手-1.3.0.dmg") == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "star+dot-slash format failed")
    try expect(UpdateChecker.parseSHA256Sums(sums, matchingFileName: "missing.zip") == nil, "missing file must return nil")
}

runTest("updateCheckerRelaunchScriptSafety") {
    let script = UpdateChecker.buildRelaunchScript(
        currentPID: 12345,
        sourceAppPath: "/tmp/it's a test/企微登录助手.app",
        targetAppPath: "/Applications/企微登录助手.app",
        backupAppPath: "/tmp/backup.app",
        cleanupDirPath: "/tmp/cleanup"
    )
    try expect(script.contains("PID=12345"), "script must contain PID")
    try expect(script.contains("'/tmp/it'\\''s a test/企微登录助手.app'"), "single quotes must be safely escaped")
    try expect(script.contains("/usr/bin/ditto"), "script must use ditto for app copy")
    try expect(script.contains("BACKUP_APP"), "script must include rollback backup")
    try expect(!script.contains("xattr"), "script must NEVER strip quarantine xattr")
}

// MARK: - Optimization Regression Tests

runTest("flowEngineBaselineReadFailureAbortsBeforeWriteOrReturn") {
    let mock = MockWeComBackend()
    mock.preExistingLinks = 2
    mock.baselineReadFails = true
    var threwExpected = false
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock)
    } catch WeComDriverError.axActionFailed {
        threwExpected = true
    }
    try expect(threwExpected, "baseline failure must throw axActionFailed")
    try expect(mock.writeCount == 0, "must never write link when baseline read fails")
    try expect(mock.returnCount == 0, "must never post Return when baseline read fails")
    try expect(mock.linkPressCount == 0, "must never press historical link when baseline read fails")
    try expect(mock.confirmPressCount == 0, "must never press confirm when baseline read fails")
}

runTest("readMessageRowsRelocatesOnStaleHandleAndDistinguishesEmpty") {
    var cached: String? = "stale"
    var relocates = 0
    let recovered = WeComDriver.readMessageRows(
        cachedTable: &cached,
        relocate: { relocates += 1; return "fresh" },
        fetchRows: { table in table == "fresh" ? ["r1", "r2"] : nil }
    )
    try expect(recovered == ["r1", "r2"] && cached == "fresh" && relocates == 1, "stale handle must relocate once and recover")

    cached = nil
    relocates = 0
    let empty = WeComDriver.readMessageRows(
        cachedTable: &cached,
        relocate: { relocates += 1; return "empty-table" },
        fetchRows: { _ -> [String]? in [] }
    )
    try expect(empty == [] && cached == "empty-table" && relocates == 1, "empty message list must return [] (not nil)")

    cached = "stale"
    relocates = 0
    let failed = WeComDriver.readMessageRows(
        cachedTable: &cached,
        relocate: { relocates += 1; return "broken" },
        fetchRows: { _ -> [String]? in nil }
    )
    try expect(failed == nil && relocates == 1, "persistent read failure must return nil")
}

runTest("waitHelpersDoNotDoublePollWithoutInterval") {
    var composeTimestamps: [ContinuousClock.Instant] = []
    let editor = WeComDriver.waitForComposeInputArea(
        find: {
            composeTimestamps.append(.now)
            return composeTimestamps.count == 2 ? "editor" : nil
        },
        grace: 0.20,
        interval: 0.06
    )
    try expect(editor == "editor" && composeTimestamps.count == 2, "expected editor on second poll")
    let composeGap = composeTimestamps[0].duration(to: composeTimestamps[1])
    try expect(composeGap >= .milliseconds(40), "waitForComposeInputArea must sleep between first and second check, got \(composeGap)")

    var menuTimestamps: [ContinuousClock.Instant] = []
    let menu: MenuModeToggleMatch<Int> = WeComDriver.waitForMenuModeToggle(
        find: {
            menuTimestamps.append(.now)
            return menuTimestamps.count == 2 ? .found(42) : .notFound
        },
        stop: { false }
    )
    try expect(menu == .found(42) && menuTimestamps.count == 2, "expected toggle on second poll")
    let menuGap = menuTimestamps[0].duration(to: menuTimestamps[1])
    try expect(menuGap >= .milliseconds(60), "waitForMenuModeToggle must sleep between first and second check, got \(menuGap)")
}

runTest("confirmWebAreaCacheReuseAndInvalidation") {
    var cached: String? = nil
    var findCalls = 0
    var validOwner: Set<String> = ["web-1", "web-2", "web-3"]
    var readable: Set<String> = ["web-1", "web-2", "web-3"]
    var nextFind = "web-1"

    func poll() -> (webArea: String, snapshot: String, outcome: WeComDriver.WebAreaCacheOutcome)? {
        WeComDriver.readWithCachedWebArea(
            cached: &cached,
            validateOwnership: { validOwner.contains($0) },
            readSnapshot: { readable.contains($0) ? "snap-\($0)" : nil },
            findWebArea: {
                findCalls += 1
                return nextFind
            }
        )
    }

    let r1 = poll()
    try expect(r1?.outcome == .cacheMiss && r1?.webArea == "web-1" && findCalls == 1, "first read must miss and cache")

    let r2 = poll()
    try expect(r2?.outcome == .cacheHit && r2?.webArea == "web-1" && findCalls == 1, "second read must hit cache without re-walking")

    // Ownership invalidated -> relocate to web-2
    validOwner.remove("web-1")
    nextFind = "web-2"
    let r3 = poll()
    try expect(r3?.outcome == .cacheInvalidated && r3?.webArea == "web-2" && cached == "web-2" && findCalls == 2, "lost ownership must invalidate cache and relocate")

    // Snapshot read fails -> relocate to web-3
    readable.remove("web-2")
    nextFind = "web-3"
    let r4 = poll()
    try expect(r4?.outcome == .cacheInvalidated && r4?.webArea == "web-3" && cached == "web-3" && findCalls == 3, "stale snapshot read must invalidate cache and relocate")

    let r5 = poll()
    try expect(r5?.outcome == .cacheHit && r5?.webArea == "web-3" && findCalls == 3, "subsequent read must hit new cached webArea")
}

runTest("selectionRouterCropImageProducesDetachedBuffer") {
    let w = 800, h = 600
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let fullImage = ctx.makeImage()!
    let fullBytes = (fullImage.dataProvider?.data).map { CFDataGetLength($0) } ?? (fullImage.bytesPerRow * fullImage.height)

    let cropped = SelectionRouter.cropImage(
        fullImage,
        selectionInView: CGRect(x: 50, y: 60, width: 100, height: 80),
        viewSize: CGSize(width: 800, height: 600)
    )!
    try expect(cropped.width == 100 && cropped.height == 80, "cropped dimensions mismatch")
    let croppedBytes = (cropped.dataProvider?.data).map { CFDataGetLength($0) } ?? (cropped.bytesPerRow * cropped.height)
    try expect(cropped.dataProvider !== fullImage.dataProvider, "cropped image must not share full-screen dataProvider")
    try expect(croppedBytes < fullBytes / 8, "cropped backing buffer (\(croppedBytes)) must not retain full-screen buffer (\(fullBytes))")
}

runTest("captureHistoryStoreMemoryBudgetAndAsyncSnapshotBackfill") {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    func makeImage(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        return ctx.makeImage()!
    }

    let img = makeImage(width: 20, height: 20) // ~1,600 bytes
    let store = CaptureHistoryStore(maxCount: 10, maxMemoryBytes: 10_000)

    let e1 = CaptureHistoryEntry(displayID: 1, displaySize: CGSize(width: 200, height: 200), selectionRect: CGRect(x: 0, y: 0, width: 20, height: 20), annotations: [], baseCroppedImage: img, renderedImage: img)
    let e2 = CaptureHistoryEntry(displayID: 1, displaySize: CGSize(width: 200, height: 200), selectionRect: CGRect(x: 0, y: 0, width: 20, height: 20), annotations: [], baseCroppedImage: img, renderedImage: img)
    let e3 = CaptureHistoryEntry(displayID: 1, displaySize: CGSize(width: 200, height: 200), selectionRect: CGRect(x: 0, y: 0, width: 20, height: 20), annotations: [], baseCroppedImage: img, renderedImage: img)
    store.record(e1, isWeComQR: false)
    store.record(e2, isWeComQR: false)
    store.record(e3, isWeComQR: false)
    try expect(store.count == 3, "all 3 small entries must fit")
    try expect(store.totalEstimatedBytes == e1.estimatedByteSize + e2.estimatedByteSize + e3.estimatedByteSize, "totalEstimatedBytes must match sum")

    // Backfill snapshot that pushes total over 10,000 -> oldest entry e1 must be evicted
    let snap = Data(repeating: 0xAB, count: 6_000)
    try expect(store.updateScreenSnapshot(id: e3.id, data: snap), "snapshot backfill must succeed for existing entry")
    try expect(store.entry(at: 0)?.screenSnapshotData?.count == 6_000, "backfilled snapshot must be persisted on entry")
    try expect(store.count == 2 && store.entry(at: 1)?.id == e2.id, "oldest entry must be evicted when snapshot pushes over memory budget")
    try expect(store.totalEstimatedBytes <= 10_000, "totalEstimatedBytes must respect budget after eviction")

    // Unknown/evicted ID must return false without changing stats
    let prevBytes = store.totalEstimatedBytes
    try expect(!store.updateScreenSnapshot(id: e1.id, data: Data(repeating: 1, count: 100)), "evicted entry update must return false")
    try expect(store.totalEstimatedBytes == prevBytes, "failed backfill must not alter totalEstimatedBytes")

    // Single entry exceeding maxMemoryBytes must still be retained
    let huge = CaptureHistoryEntry(displayID: 1, displaySize: CGSize(width: 200, height: 200), selectionRect: CGRect(x: 0, y: 0, width: 20, height: 20), annotations: [], baseCroppedImage: img, renderedImage: img, screenSnapshotData: Data(repeating: 0xFF, count: 20_000))
    store.record(huge, isWeComQR: false)
    try expect(store.count == 1 && store.entry(at: 0)?.id == huge.id, "must always retain at least newest 1 entry")
}

runTest("annotationOverlayCacheCachesAndInvalidates") {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let baseCtx = CGContext(
        data: nil,
        width: 200,
        height: 200,
        bitsPerComponent: 8,
        bytesPerRow: 200 * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    baseCtx.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.9, alpha: 1.0))
    baseCtx.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
    let baseImg = baseCtx.makeImage()!

    let cache = AnnotationOverlayCache()
    let items: [AnnotationItem] = [
        AnnotationItem(kind: .mosaic(rect: CGRect(x: 10, y: 10, width: 60, height: 40), blockSize: 10), color: .red, lineWidth: 1),
        AnnotationItem(kind: .rectangle(rect: CGRect(x: 20, y: 20, width: 80, height: 50)), color: .blue, lineWidth: 3)
    ]
    let outCtx = CGContext(
        data: nil,
        width: 200,
        height: 200,
        bitsPerComponent: 8,
        bytesPerRow: 200 * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    )!
    // Draw twice (miss then hit) and once after invalidate
    AnnotationRenderer.drawInOverlay(context: outCtx, items: items, draftItem: nil, selectedID: nil, baseScreenImage: baseImg, viewSize: CGSize(width: 200, height: 200), clipRect: CGRect(x: 0, y: 0, width: 200, height: 200), committedCache: cache, backingScale: 1.0)
    AnnotationRenderer.drawInOverlay(context: outCtx, items: items, draftItem: nil, selectedID: nil, baseScreenImage: baseImg, viewSize: CGSize(width: 200, height: 200), clipRect: CGRect(x: 0, y: 0, width: 200, height: 200), committedCache: cache, backingScale: 1.0)
    cache.invalidate()
    AnnotationRenderer.drawInOverlay(context: outCtx, items: items, draftItem: nil, selectedID: nil, baseScreenImage: baseImg, viewSize: CGSize(width: 200, height: 200), clipRect: CGRect(x: 0, y: 0, width: 200, height: 200), committedCache: cache, backingScale: 1.0)
    try expect(outCtx.makeImage() != nil, "overlay cache rendering must produce valid image")
}

runTest("updateCheckerStreamingSHA256Verification") {
    let fm = FileManager.default
    let tmpDir = fm.temporaryDirectory.appendingPathComponent("WeComSHA256Test-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmpDir) }

    // > 1.2 MB multi-chunk payload
    var payload = Data(count: 1_250_000)
    payload.withUnsafeMutableBytes { buf in
        for i in 0..<buf.count {
            buf[i] = UInt8((i * 31 + 17) & 0xFF)
        }
    }
    let fileURL = tmpDir.appendingPathComponent("payload.bin")
    try payload.write(to: fileURL)

    let expected = UpdateChecker.sha256Hex(of: payload)
    let streamed = try UpdateChecker.sha256Hex(ofFileAt: fileURL, chunkSize: 65_536)
    try expect(streamed == expected, "streaming SHA-256 mismatch: \(streamed) != \(expected)")
    try expect(try UpdateChecker.verifySHA256(fileURL: fileURL, expectedHex: expected.uppercased(), chunkSize: 65_536), "uppercase streaming SHA-256 verify must pass")
    try expect(try !UpdateChecker.verifySHA256(fileURL: fileURL, expectedHex: String(repeating: "0", count: 64), chunkSize: 65_536), "wrong digest must fail streaming verify")
    try expect(try !UpdateChecker.verifySHA256(fileURL: fileURL, expectedHex: "invalid", chunkSize: 65_536), "malformed hex must fail streaming verify")

    let emptyURL = tmpDir.appendingPathComponent("empty.bin")
    try Data().write(to: emptyURL)
    let emptyExpected = UpdateChecker.sha256Hex(of: Data())
    try expect(try UpdateChecker.sha256Hex(ofFileAt: emptyURL, chunkSize: 4096) == emptyExpected, "empty file streaming SHA-256 mismatch")
}

runTest("falseHiddenResetPolicyRequiresStaleHiddenBackgroundAfterMenu") {
    try expect(
        StealthGuard.shouldResetFalseHidden(offscreen: false, hidden: true, front: false, menuTried: true, alreadyReset: false),
        "on-screen background app with axHidden=true after menu hide must trigger one resetHidden"
    )
    try expect(
        !StealthGuard.shouldResetFalseHidden(offscreen: true, hidden: true, front: false, menuTried: true, alreadyReset: false),
        "already offscreen must not reset"
    )
    try expect(
        !StealthGuard.shouldResetFalseHidden(offscreen: false, hidden: false, front: false, menuTried: true, alreadyReset: false),
        "hidden=false must not use false-hidden reset"
    )
    try expect(
        !StealthGuard.shouldResetFalseHidden(offscreen: false, hidden: nil, front: false, menuTried: true, alreadyReset: false),
        "unknown hidden state must not reset"
    )
    try expect(
        !StealthGuard.shouldResetFalseHidden(offscreen: false, hidden: true, front: true, menuTried: true, alreadyReset: false),
        "frontmost WeCom must never be reset"
    )
    try expect(
        !StealthGuard.shouldResetFalseHidden(offscreen: false, hidden: true, front: false, menuTried: false, alreadyReset: false),
        "must try menu hide before resetting hidden flag"
    )
    try expect(
        !StealthGuard.shouldResetFalseHidden(offscreen: false, hidden: true, front: false, menuTried: true, alreadyReset: true),
        "must never loop resetHidden more than once"
    )
}

runTest("conversationLookupCacheAndFastCandidateIndices") {
    let cache = WeComDriver.ConversationLookupCache(ttl: .seconds(600))
    let t0 = ContinuousClock.now
    cache.recordFullVerification(pid: 100, chatName: "文件传输助手", totalRowCount: 672, matchedIndex: 2, now: t0)
    try expect(cache.hint(for: 100, chatName: "文件传输助手", totalRowCount: 672, now: t0 + .seconds(30)) == 2, "matching pid/chat/count within TTL must hit")
    try expect(cache.hint(for: 100, chatName: "文件传输助手", totalRowCount: 673, now: t0 + .seconds(30)) == nil, "row count change must invalidate fast path")
    try expect(cache.hint(for: 100, chatName: "其他会话", totalRowCount: 672, now: t0 + .seconds(30)) == nil, "chat change must miss")
    try expect(cache.hint(for: 101, chatName: "文件传输助手", totalRowCount: 672, now: t0 + .seconds(30)) == nil, "pid change must miss")

    cache.updateMatchedIndex(pid: 100, chatName: "文件传输助手", totalRowCount: 672, matchedIndex: 5)
    try expect(cache.hint(for: 100, chatName: "文件传输助手", totalRowCount: 672, now: t0 + .seconds(599)) == 5, "updated index must be returned within original TTL")
    try expect(cache.hint(for: 100, chatName: "文件传输助手", totalRowCount: 672, now: t0 + .seconds(601)) == nil, "index update must not extend full-scan TTL indefinitely")

    let headOnly = WeComDriver.fastCandidateIndices(totalRows: 672, hintIndex: 2, headCount: 16, windowRadius: 3)
    try expect(headOnly == Array(0..<16), "near-top hint should scan unique head indices")

    let withWindow = WeComDriver.fastCandidateIndices(totalRows: 672, hintIndex: 30, headCount: 16, windowRadius: 3)
    try expect(withWindow == Array(0..<16) + Array(27...33), "lower hint should scan head plus local window")

    let tiny = WeComDriver.fastCandidateIndices(totalRows: 5, hintIndex: 10, headCount: 16, windowRadius: 3)
    try expect(tiny == Array(0..<5), "small table must clamp safely")
}

runTest("nearbyRestoreIndicesCoversShiftedRowAndClampsBounds") {
    try expect(
        WeComDriver.nearbyRestoreIndices(totalRows: 672, anchorIndex: 16) == Array(14...22),
        "known anchor should search -2...+6 around previous row index"
    )
    try expect(
        WeComDriver.nearbyRestoreIndices(totalRows: 672, anchorIndex: 0) == Array(0...6),
        "top anchor must clamp lower bound at 0"
    )
    try expect(
        WeComDriver.nearbyRestoreIndices(totalRows: 10, anchorIndex: 9) == Array(7...9),
        "tail anchor must clamp upper bound at totalRows-1"
    )
    try expect(
        WeComDriver.nearbyRestoreIndices(totalRows: 672, anchorIndex: nil) == Array(0..<16),
        "nil anchor should scan top head window"
    )
    try expect(
        WeComDriver.nearbyRestoreIndices(totalRows: 0, anchorIndex: 3).isEmpty,
        "empty table must return empty indices"
    )
}

print("Summary: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
