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
        "Confirm button without cancel button should be valid"
    )
}

runTest("hotKeySpecDisplayAndValidation") {
    let def = HotKeySpec.defaultShortcut
    try expect(def.displayString == "⌥⇧L", "default displayString should be ⌥⇧L, got \(def.displayString)")
    try expect(def.validationError() == nil, "default shortcut should be valid")

    let ctrlOptA = HotKeySpec(keyCode: 0, carbonModifiers: 0x1800)
    try expect(ctrlOptA.displayString == "⌃⌥A", "expected ⌃⌥A, got \(ctrlOptA.displayString)")
    try expect(ctrlOptA.validationError() == nil, "⌃⌥A should be valid")

    let bareKey = HotKeySpec(keyCode: 0, carbonModifiers: 0)
    try expect(bareKey.validationError() != nil, "bare key without modifiers must be rejected")

    let cmdQ = HotKeySpec(keyCode: 12, carbonModifiers: 0x0100)
    try expect(cmdQ.validationError() != nil, "⌘Q must be rejected")

    let cmdShiftQ = HotKeySpec(keyCode: 12, carbonModifiers: 0x0300)
    try expect(cmdShiftQ.validationError() != nil, "⌘⇧Q must be rejected")

    let cmdC = HotKeySpec(keyCode: 8, carbonModifiers: 0x0100)
    try expect(cmdC.validationError() != nil, "⌘C must be rejected")

    let cmdShiftK = HotKeySpec(keyCode: 40, carbonModifiers: 0x0300)
    try expect(cmdShiftK.displayString == "⇧⌘K", "expected ⇧⌘K, got \(cmdShiftK.displayString)")
    try expect(cmdShiftK.validationError() == nil, "⇧⌘K should be valid")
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
    if case .unrecognized = ConfirmPageParser.evaluate(missingPrompt, policy: examplePolicy) {
        // expected
    } else {
        throw AssertionFailure(description: "Missing system prompt must be unrecognized")
    }
}

final class MockWeComBackend: WeComFlowBackend {
    var chatMatches: (Int, Bool) = (1, false)
    var selectSucceeds = true
    var focusAvailable = true
    var currentHeader = "其他同事"
    var composeText = ""
    var composeHasAttachments = false
    var preExistingLinks = 0
    var linkAppearsAfterReturn = true
    var confirmCandidates: [ConfirmWindowCandidate] = [
        ConfirmWindowCandidate(id: "win-1", verdict: .valid(systemPrompt: "OA 系统登录确认"), hasLoginButton: true)
    ]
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

    func prepareMainWindow(onProgress: ((String) -> Void)?) throws {}
    func locateChat(named: String) -> (matchCount: Int, currentHeaderMatches: Bool) { chatMatches }
    func selectChatAndVerifyHeader(named: String) -> Bool {
        selectCount += 1
        if selectSucceeds { currentHeader = named }
        return selectSucceeds
    }
    func isChatHeaderMatching(_ name: String) -> Bool { currentHeader == name }
    func restorePreviousChatIfStillOn(expectedChat: String) -> Bool {
        guard currentHeader == expectedChat else { return false }
        restoreCount += 1
        return true
    }
    func inspectComposeBoxIfVisible() -> (text: String, hasAttachments: Bool)? { (composeText, composeHasAttachments) }
    func ensureComposeInputReady() throws -> (text: String, hasAttachments: Bool) { (composeText, composeHasAttachments) }
    func writeComposeTextAndVerify(_ text: String, expectedChat: String) throws {
        guard focusAvailable else { throw WeComDriverError.inputFocusUnavailable }
        writeCount += 1
        composeText = text
    }
    func countMatchingMessageLinks(url: String) -> Int { preExistingLinks }
    func postReturnOnce() -> Bool {
        returnCount += 1
        if linkAppearsAfterReturn { preExistingLinks += 1 }
        return true
    }
    func hasNewMatchingMessageLink(url: String, previousCount: Int) -> Bool { preExistingLinks > previousCount }
    func pressNewMessageLink(url: String, previousCount: Int) throws { linkPressCount += 1 }
    func pollNewConfirmWindows() -> [ConfirmWindowCandidate] { confirmCandidates }
    func pressConfirmButton(windowID: String) -> Bool {
        confirmPressCount += 1
        if simulateUserSwitchedChatDuringRun { currentHeader = "用户新切的群" }
        return true
    }
    func waitForConfirmCompletion(windowID: String) -> ConfirmCompletionResult { completionResult }
    func closeConfirmWindow(windowID: String) -> Bool {
        closeCount += 1
        return true
    }
    func revealForManualConfirm() { revealCount += 1 }
    func stopStealth() -> StealthReport? { nil }
    func sleepInterval(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: min(seconds, 0.005)) }
}

let validTestURL = "https://open.work.weixin.qq.com/wwopen/sso/qrConnect?key=TEST_KEY_123456"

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
        ["prepare", "locate", "switchChat", "compose", "baseline", "send", "bubble", "open", "page", "confirm", "cleanup", "total"], "missing or unexpected timing fields")
    try expect(fields.allSatisfy { Int($0.split(separator: "=").last!) != nil }, "timings must contain only milliseconds")
    mock.composeText = "private draft"
    lines = []
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mock, onTiming: { lines.append($0) })
        throw AssertionFailure(description: "expected draft refusal")
    } catch WeComDriverError.composeBoxNotEmpty {
        try expect(lines.count == 1 && lines[0].contains("compose=") && !lines[0].contains("private") && !lines[0].contains("TEST_KEY"), "failed stage must be recorded without sensitive values")
    }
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
        try expect(mockFail.closeCount == 0, "must keep window open on failure")
    }

    let mockTimeout = MockWeComBackend()
    mockTimeout.completionResult = .timedOut
    do {
        _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockTimeout)
        throw AssertionFailure(description: "Expected confirmResultUnknown")
    } catch let err as WeComDriverError {
        try expect(err == .confirmResultUnknown, "unexpected error: \(err)")
        try expect(mockTimeout.closeCount == 0, "must keep window open on timeout")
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
    _ = try WeComFlowEngine.execute(url: validTestURL, options: LoginOptions(), backend: mockUserTookOver)
    try expect(mockUserTookOver.restoreCount == 0, "must not override user's chat switch, got \(mockUserTookOver.restoreCount)")
}

runTest("selectionRouterClassification") {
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

print("Summary: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
