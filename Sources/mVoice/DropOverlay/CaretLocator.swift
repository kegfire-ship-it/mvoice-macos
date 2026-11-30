import AppKit
import ApplicationServices

/// Finds where the drop should appear: the text caret of the focused app (via Accessibility),
/// otherwise next to the mouse pointer, otherwise at the top centre of the screen.
/// All results are in AppKit screen coordinates (origin bottom-left of the main screen).
nonisolated enum CaretLocator {
    enum Source: String {
        case caret, mouse, screenTop
    }

    struct Location {
        /// Caret rectangle when `source == .caret`.
        var caretRect: CGRect?
        /// Point the drop is attached to: right edge / vertical middle of the caret, or the mouse.
        var anchor: CGPoint
        var source: Source
    }

    static func locate() -> Location {
        if let rect = caretRect() {
            return Location(caretRect: rect, anchor: CGPoint(x: rect.maxX, y: rect.midY), source: .caret)
        }
        let mouse = NSEvent.mouseLocation
        if NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(mouse) }) {
            return Location(caretRect: nil, anchor: mouse, source: .mouse)
        }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let frame = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return Location(caretRect: nil, anchor: CGPoint(x: frame.midX, y: frame.maxY - 40), source: .screenTop)
    }

    // MARK: - Accessibility

    /// Apps we already asked to expose their accessibility tree (Chrome / Electron).
    private static var enabledPIDs = Set<pid_t>()

    /// Caret of `app` (default: the frontmost app), in AppKit coordinates.
    static func caretRect(in app: NSRunningApplication? = nil) -> CGRect? {
        guard AXIsProcessTrusted(), let app = app ?? NSWorkspace.shared.frontmostApplication else { return nil }
        if let rect = caretRectOnce(app) { return rect }
        // Chromium/Electron build their AX tree only when asked. Ask once per app, then retry.
        guard !enabledPIDs.contains(app.processIdentifier) else { return nil }
        enabledPIDs.insert(app.processIdentifier)
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(appElement, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        return caretRectOnce(app)
    }

    private static func caretRectOnce(_ app: NSRunningApplication) -> CGRect? {
        guard let element = focusedElement(app) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)

        guard let rangeValue = attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(rangeValue) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return nil }

        let end = range.location + range.length
        // 1) character before the caret -> its right edge. Most reliable: Notes answers the
        //    zero-length query with the line of the date header, ~23 pt too high.
        //    Skipped after a line break (its box sits at the end of the previous line).
        if end > 0, !isLineBreak(element, at: end - 1),
           let r = bounds(element, CFRange(location: end - 1, length: 1)), isUsable(r) {
            return toAppKit(CGRect(x: r.maxX, y: r.minY, width: 0, height: r.height))
        }
        // 2) character after the caret (start of a line) -> its left edge
        if !isLineBreak(element, at: end),
           let r = bounds(element, CFRange(location: end, length: 1)), isUsable(r), r.width > 0 {
            return toAppKit(CGRect(x: r.minX, y: r.minY, width: 0, height: r.height))
        }
        // 3) the caret itself (zero-length range): empty fields and empty lines
        if let r = bounds(element, CFRange(location: end, length: 0)), isUsable(r) {
            return toAppKit(CGRect(x: r.minX, y: r.minY, width: 0, height: r.height))
        }
        return nil
    }

    /// Focused element of the frontmost app. Asking the app directly is more reliable than the
    /// system-wide element, which often answers "cannot complete" (-25204) on the first calls.
    private static func focusedElement(_ app: NSRunningApplication) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        if let element = elementAttribute(appElement, kAXFocusedUIElementAttribute) { return element }
        guard app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        return elementAttribute(system, kAXFocusedUIElementAttribute)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func elementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func bounds(_ element: AXUIElement, _ range: CFRange) -> CGRect? {
        var r = range
        guard let rangeArg = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeArg, &out
        ) == .success, let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &rect) else { return nil }
        return rect
    }

    private static func isLineBreak(_ element: AXUIElement, at location: Int) -> Bool {
        var r = CFRange(location: location, length: 1)
        guard location >= 0, let arg = AXValueCreate(.cfRange, &r) else { return false }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, arg, &out
        ) == .success, let s = out as? String else { return false }
        return s == "\n" || s == "\r" || s == "\u{2028}" || s == "\u{2029}"
    }

    /// AX rect (top-left origin) is plausible: has a line height and lies on some screen.
    private static func isUsable(_ r: CGRect) -> Bool {
        guard r.height > 2, r.height < 400, r.origin != .zero else { return false }
        let point = toAppKit(r)
        return NSScreen.screens.contains { $0.frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: point.minX, y: point.midY)) }
    }

    /// AX coordinates start at the top-left of the main screen; AppKit at its bottom-left.
    private static func toAppKit(_ r: CGRect) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: r.minX, y: mainHeight - r.maxY, width: r.width, height: r.height)
    }
}
