import CoreGraphics
import CoreImage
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

print("Summary: \(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
