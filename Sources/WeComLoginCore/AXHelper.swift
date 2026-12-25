import ApplicationServices
import CoreGraphics
import Foundation

public enum AXHelper {
    public static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public static func hasScreenCaptureAccess() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func hasPostEventAccess() -> Bool {
        CGPreflightPostEventAccess()
    }

    public static func setDefaultMessagingTimeout(_ seconds: Float) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
    }

    public static func setMessagingTimeout(_ seconds: Float, on element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, seconds)
    }

    public static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    public static func stringAttribute(_ element: AXUIElement, _ name: String) -> String {
        guard let raw = attribute(element, name) else { return "" }
        if let str = raw as? String { return str }
        if let url = raw as? URL { return url.absoluteString }
        if let num = raw as? NSNumber { return num.stringValue }
        return ""
    }

    public static func isAttributeSettable(_ element: AXUIElement, _ name: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
    }

    @discardableResult
    public static func setAttribute(_ name: String, value: CFTypeRef, on element: AXUIElement) -> AXError {
        AXUIElementSetAttributeValue(element, name as CFString, value)
    }

    public static func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool {
        (attribute(element, name) as? Bool) ?? false
    }

    public static func children(of element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    public static func childCount(of element: AXUIElement) -> Int {
        var count: CFIndex = 0
        if AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success {
            return max(0, Int(count))
        }
        return children(of: element).count
    }

    public static func actions(of element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
              let list = names as? [String] else {
            return []
        }
        return list
    }

    public static func frame(of element: AXUIElement) -> CGRect? {
        frame(position: attribute(element, kAXPositionAttribute), size: attribute(element, kAXSizeAttribute))
    }

    private static func frame(position: AnyObject?, size rawSize: AnyObject?) -> CGRect? {
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard let pVal = position,
              CFGetTypeID(pVal) == AXValueGetTypeID(),
              AXValueGetValue(pVal as! AXValue, .cgPoint, &pos),
              let sVal = rawSize,
              CFGetTypeID(sVal) == AXValueGetTypeID(),
              AXValueGetValue(sVal as! AXValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: pos, size: size)
    }

    static func framedAttribute(_ element: AXUIElement, role: String, attribute: String) -> (CGRect, AnyObject)? {
        let names = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, attribute] as CFArray
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == 4, values[0] as? String == role,
              let rect = frame(position: values[1], size: values[2]) else { return nil }
        return (rect, values[3])
    }

    @discardableResult
    public static func performPress(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    @discardableResult
    public static func setValue(_ value: String, on element: AXUIElement) -> AXError {
        AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, value as CFTypeRef)
    }

    public enum AXWalkAction {
        case descend
        case skipChildren
        case stop
    }

    public static func walkControl(
        _ root: AXUIElement,
        maxDepth: Int = 14,
        maxNodes: Int = 5000,
        visit: (AXUIElement) -> AXWalkAction
    ) {
        var path: [Int]?
        _ = findControl(root, maxDepth: maxDepth, maxNodes: maxNodes, path: &path, children: children(of:), visit: visit)
    }

    // Only cache indexes. Follow the live tree and recheck every ancestor before trusting a hit.
    package static func findControl<Element>(
        _ root: Element, maxDepth: Int, maxNodes: Int, path: inout [Int]?,
        children: (Element) -> [Element], visit: (Element) -> AXWalkAction
    ) -> Element? {
        if let hint = path, hint.count <= maxDepth, hint.count < maxNodes {
            var current = root
            var valid = true
            for index in hint {
                guard visit(current) == .descend else { valid = false; break }
                let nodes = children(current)
                guard nodes.indices.contains(index) else { valid = false; break }
                current = nodes[index]
            }
            if valid && visit(current) == .stop { return current }
        }
        path = nil
        var visited = 0
        var indexes: [Int] = []
        func recurse(_ el: Element) -> Element? {
            guard visited < maxNodes else { return nil }
            visited += 1
            switch visit(el) {
            case .stop:
                path = indexes
                return el
            case .skipChildren:
                return nil
            case .descend:
                guard indexes.count < maxDepth else { return nil }
                for (index, child) in children(el).enumerated() {
                    if visited >= maxNodes { break }
                    indexes.append(index)
                    if let found = recurse(child) { return found }
                    indexes.removeLast()
                }
                return nil
            }
        }
        return recurse(root)
    }

    // Batch each row node into one cross-process request. Some clients only support individual reads.
    static func walkRow(_ root: AXUIElement, maxDepth: Int, maxNodes: Int,
                        role: String, attribute name: String, visit: (AXUIElement, String) -> Void) {
        let names = [kAXRoleAttribute, kAXChildrenAttribute, name] as CFArray
        var remaining = maxNodes
        func scan(_ el: AXUIElement, depth: Int) {
            guard remaining > 0 else { return }
            remaining -= 1
            var raw: CFArray?
            let children: [AXUIElement]
            if AXUIElementCopyMultipleAttributeValues(el, names, [], &raw) == .success,
               let values = raw as? [AnyObject], values.count == 3, let kind = values[0] as? String {
                if kind == role {
                    let text = (values[2] as? String) ?? (values[2] as? URL)?.absoluteString
                    visit(el, text ?? stringAttribute(el, name))
                }
                if let list = values[1] as? [AXUIElement] {
                    children = list
                } else {
                    // An individual attribute may fail even when the batch succeeds.
                    var error = AXError.success
                    if CFGetTypeID(values[1]) == AXValueGetTypeID(),
                       AXValueGetValue(values[1] as! AXValue, .axError, &error),
                       error == .attributeUnsupported || error == .noValue {
                        children = []
                    } else {
                        children = AXHelper.children(of: el)
                    }
                }
            } else {
                if stringAttribute(el, kAXRoleAttribute) == role { visit(el, stringAttribute(el, name)) }
                children = AXHelper.children(of: el)
            }
            guard depth < maxDepth else { return }
            for child in children {
                if remaining == 0 { break }
                scan(child, depth: depth + 1)
            }
        }
        scan(root, depth: 0)
    }

    // Batch each web-area node into one cross-process request to avoid 2-3x IPC per node during confirm scans.
    package static func walkWebContent(_ root: AXUIElement, maxDepth: Int, maxNodes: Int,
                                       visit: (AXUIElement, String, String, String) -> Void) {
        let names = [kAXRoleAttribute, kAXChildrenAttribute, kAXValueAttribute, kAXTitleAttribute] as CFArray
        var remaining = maxNodes
        func extractString(_ raw: AnyObject) -> String {
            if let str = raw as? String { return str }
            if let url = raw as? URL { return url.absoluteString }
            if let num = raw as? NSNumber { return num.stringValue }
            return ""
        }
        func scan(_ el: AXUIElement, depth: Int) {
            guard remaining > 0 else { return }
            remaining -= 1
            var raw: CFArray?
            let children: [AXUIElement]
            if AXUIElementCopyMultipleAttributeValues(el, names, [], &raw) == .success,
               let values = raw as? [AnyObject], values.count == 4, let kind = values[0] as? String {
                let valueStr = extractString(values[2])
                let titleStr = extractString(values[3])
                visit(el, kind, valueStr, titleStr)
                if let list = values[1] as? [AXUIElement] {
                    children = list
                } else {
                    var error = AXError.success
                    if CFGetTypeID(values[1]) == AXValueGetTypeID(),
                       AXValueGetValue(values[1] as! AXValue, .axError, &error),
                       error == .attributeUnsupported || error == .noValue {
                        children = []
                    } else {
                        children = AXHelper.children(of: el)
                    }
                }
            } else {
                let kind = stringAttribute(el, kAXRoleAttribute)
                let valueStr = stringAttribute(el, kAXValueAttribute)
                let titleStr = stringAttribute(el, kAXTitleAttribute)
                visit(el, kind, valueStr, titleStr)
                children = AXHelper.children(of: el)
            }
            guard depth < maxDepth else { return }
            for child in children {
                if remaining == 0 { break }
                scan(child, depth: depth + 1)
            }
        }
        scan(root, depth: 0)
    }

    public static func walk(_ root: AXUIElement, maxDepth: Int = 14, maxNodes: Int = 2000, visit: (AXUIElement) -> Bool) {
        walkControl(root, maxDepth: maxDepth, maxNodes: maxNodes) { el in
            visit(el) ? .descend : .stop
        }
    }

    package static func returnEvents() -> (CGEvent, CGEvent)? {
        let returnKeyCode: CGKeyCode = 36
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: returnKeyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: returnKeyCode, keyDown: false) else { return nil }
        down.flags = []
        up.flags = []
        return (down, up)
    }

    public static func postReturnKey(to pid: pid_t) -> Bool {
        guard let (down, up) = returnEvents() else { return false }
        down.postToPid(pid)
        usleep(20_000)
        up.postToPid(pid)
        return true
    }

    public static func dumpTree(_ root: AXUIElement, maxDepth: Int = 8, maxNodes: Int = 250) -> [String] {
        var lines: [String] = []

        func formatNode(_ el: AXUIElement, _ depth: Int) {
            if depth > maxDepth || lines.count >= maxNodes { return }

            let role = stringAttribute(el, kAXRoleAttribute)
            let subrole = stringAttribute(el, kAXSubroleAttribute)
            let id = stringAttribute(el, kAXIdentifierAttribute)
            let title = URLValidator.redactSensitive(stringAttribute(el, kAXTitleAttribute))
                .replacingOccurrences(of: "\n", with: "\\n")
            let desc = URLValidator.redactSensitive(stringAttribute(el, kAXDescriptionAttribute))
                .replacingOccurrences(of: "\n", with: "\\n")
            let val = URLValidator.redactSensitive(stringAttribute(el, kAXValueAttribute))
                .replacingOccurrences(of: "\n", with: "\\n")
            let urlStr = URLValidator.redactSensitive(stringAttribute(el, "AXURL"))
            let acts = actions(of: el)
            let rectStr: String
            if let r = frame(of: el) {
                rectStr = "(\(Int(r.origin.x)),\(Int(r.origin.y)),\(Int(r.width))x\(Int(r.height)))"
            } else {
                rectStr = ""
            }

            let indent = String(repeating: "  ", count: depth)
            var parts = ["\(indent)\(role)\(subrole.isEmpty ? "" : "/\(subrole)")"]
            if !id.isEmpty { parts.append("id=\"\(id)\"") }
            if !title.isEmpty { parts.append("title=\"\(title.prefix(60))\"") }
            if !desc.isEmpty { parts.append("desc=\"\(desc.prefix(60))\"") }
            if !val.isEmpty { parts.append("val=\"\(val.prefix(60))\"") }
            if !urlStr.isEmpty { parts.append("url=\"\(urlStr.prefix(80))\"") }
            if !rectStr.isEmpty { parts.append("frame=\(rectStr)") }
            if !acts.isEmpty { parts.append("acts=\(acts)") }

            lines.append(parts.joined(separator: " "))

            for child in children(of: el) {
                if lines.count >= maxNodes { break }
                formatNode(child, depth + 1)
            }
        }

        formatNode(root, 0)
        return lines
    }
}
