import AppKit
import ApplicationServices

struct TextInsertionTarget {
    let application: NSRunningApplication?
    let focusedElement: AXUIElement?
}

struct TextSnapshot {
    let value: String
    let selectedRange: NSRange
}

final class TextInserter {
    private var lastText = ""

    func captureTarget() -> TextInsertionTarget {
        guard AXIsProcessTrusted() else {
            return TextInsertionTarget(application: NSWorkspace.shared.frontmostApplication, focusedElement: nil)
        }

        let systemElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            systemElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        let focusedElement = focusedStatus == .success ? (focusedValue as! AXUIElement?) : nil
        return TextInsertionTarget(application: NSWorkspace.shared.frontmostApplication, focusedElement: focusedElement)
    }

    func insert(_ text: String, target: TextInsertionTarget?, completion: ((Bool) -> Void)? = nil) {
        lastText = text
        paste(text, target: target, completion: completion)
    }

    func replaceDraft(
        draftText: String,
        with finalText: String,
        target: TextInsertionTarget?,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard !draftText.isEmpty else {
            insert(finalText, target: target, completion: completion)
            return
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(finalText, forType: .string)

        if let focusedElement = target?.focusedElement,
           replaceDraftWithAccessibility(draftText: draftText, finalText: finalText, in: focusedElement) {
            completion?(true)
            return
        }

        target?.application?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if self.replaceDraftWithAccessibility(draftText: draftText, finalText: finalText) {
                completion?(true)
                return
            }

            self.selectPreviousCharacters(draftText.count)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.sendPasteShortcut()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    completion?(AXIsProcessTrusted())
                }
            }
        }
    }

    func pasteLast() {
        guard !lastText.isEmpty else { return }
        paste(lastText, target: captureTarget(), completion: nil)
    }

    func snapshot(for target: TextInsertionTarget?) -> TextSnapshot? {
        guard AXIsProcessTrusted() else { return nil }
        if let focusedElement = target?.focusedElement,
           let snapshot = snapshot(in: focusedElement) {
            return snapshot
        }

        let systemElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            systemElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard focusedStatus == .success, let focusedValue else {
            return nil
        }
        return snapshot(in: focusedValue as! AXUIElement)
    }

    private func paste(_ text: String, target: TextInsertionTarget?, completion: ((Bool) -> Void)?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        if let focusedElement = target?.focusedElement, insertWithAccessibility(text, into: focusedElement) {
            completion?(true)
            return
        }

        target?.application?.activate()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            if self.insertWithAccessibility(text) {
                completion?(true)
                return
            }

            self.sendPasteShortcut()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                completion?(AXIsProcessTrusted())
            }
        }
    }

    private func insertWithAccessibility(_ text: String, into element: AXUIElement) -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }

        let status = AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        if status == .success {
            return true
        }

        return replaceTextValue(text, in: element)
    }

    private func replaceDraftWithAccessibility(draftText: String, finalText: String) -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }

        let systemElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            systemElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard focusedStatus == .success, let focusedValue else {
            return false
        }

        return replaceDraftWithAccessibility(draftText: draftText, finalText: finalText, in: focusedValue as! AXUIElement)
    }

    private func replaceDraftWithAccessibility(draftText: String, finalText: String, in element: AXUIElement) -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }

        var valueRef: CFTypeRef?
        let valueStatus = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &valueRef
        )
        guard valueStatus == .success, let currentValue = valueRef as? String else {
            return false
        }

        var rangeRef: CFTypeRef?
        let rangeStatus = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        )
        guard rangeStatus == .success, let rangeValue = rangeRef else {
            return false
        }

        var selectedRange = CFRange()
        guard AXValueGetType(rangeValue as! AXValue) == .cfRange,
              AXValueGetValue(rangeValue as! AXValue, .cfRange, &selectedRange) else {
            return false
        }

        let nsString = currentValue as NSString
        let cursor = max(0, min(selectedRange.location, nsString.length))
        let draftLength = (draftText as NSString).length
        guard cursor >= draftLength else {
            return false
        }

        let draftRange = NSRange(location: cursor - draftLength, length: draftLength)
        guard nsString.substring(with: draftRange) == draftText else {
            return false
        }

        let updatedValue = nsString.replacingCharacters(in: draftRange, with: finalText)
        let valueSetStatus = AXUIElementSetAttributeValue(
            element,
            kAXValueAttribute as CFString,
            updatedValue as CFTypeRef
        )
        guard valueSetStatus == .success else {
            return false
        }

        var newRange = CFRange(location: draftRange.location + (finalText as NSString).length, length: 0)
        if let newRangeValue = AXValueCreate(.cfRange, &newRange) {
            AXUIElementSetAttributeValue(
                element,
                kAXSelectedTextRangeAttribute as CFString,
                newRangeValue
            )
        }
        return true
    }

    private func insertWithAccessibility(_ text: String) -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }

        let systemElement = AXUIElementCreateSystemWide()
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(
            systemElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard focusedStatus == .success, let focusedValue else {
            return false
        }

        let focusedElement = focusedValue as! AXUIElement
        return insertWithAccessibility(text, into: focusedElement)
    }

    private func replaceTextValue(_ insertedText: String, in element: AXUIElement) -> Bool {
        var valueRef: CFTypeRef?
        let valueStatus = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &valueRef
        )
        guard valueStatus == .success, let currentValue = valueRef as? String else {
            return false
        }

        var rangeRef: CFTypeRef?
        let rangeStatus = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        )
        guard rangeStatus == .success, let rangeValue = rangeRef else {
            return false
        }

        var selectedRange = CFRange()
        guard AXValueGetType(rangeValue as! AXValue) == .cfRange,
              AXValueGetValue(rangeValue as! AXValue, .cfRange, &selectedRange) else {
            return false
        }

        let nsString = currentValue as NSString
        let safeLocation = max(0, min(selectedRange.location, nsString.length))
        let safeLength = max(0, min(selectedRange.length, nsString.length - safeLocation))
        let updatedValue = nsString.replacingCharacters(
            in: NSRange(location: safeLocation, length: safeLength),
            with: insertedText
        )

        let valueSetStatus = AXUIElementSetAttributeValue(
            element,
            kAXValueAttribute as CFString,
            updatedValue as CFTypeRef
        )
        guard valueSetStatus == .success else {
            return false
        }

        var newRange = CFRange(location: safeLocation + (insertedText as NSString).length, length: 0)
        guard let newRangeValue = AXValueCreate(.cfRange, &newRange) else {
            return true
        }
        AXUIElementSetAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            newRangeValue
        )
        return true
    }

    private func snapshot(in element: AXUIElement) -> TextSnapshot? {
        var valueRef: CFTypeRef?
        let valueStatus = AXUIElementCopyAttributeValue(
            element,
            kAXValueAttribute as CFString,
            &valueRef
        )
        guard valueStatus == .success, let currentValue = valueRef as? String else {
            return nil
        }

        var rangeRef: CFTypeRef?
        let rangeStatus = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeRef
        )
        guard rangeStatus == .success, let rangeValue = rangeRef else {
            return TextSnapshot(value: currentValue, selectedRange: NSRange(location: (currentValue as NSString).length, length: 0))
        }

        var selectedRange = CFRange()
        guard AXValueGetType(rangeValue as! AXValue) == .cfRange,
              AXValueGetValue(rangeValue as! AXValue, .cfRange, &selectedRange) else {
            return TextSnapshot(value: currentValue, selectedRange: NSRange(location: (currentValue as NSString).length, length: 0))
        }
        return TextSnapshot(
            value: currentValue,
            selectedRange: NSRange(location: selectedRange.location, length: selectedRange.length)
        )
    }

    private func sendPasteShortcut() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyDown?.flags = .maskCommand
        keyUp?.flags = .maskCommand
        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private func selectPreviousCharacters(_ count: Int) {
        guard count > 0 else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        for index in 0..<count {
            autoreleasepool {
                let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x7B, keyDown: true)
                let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x7B, keyDown: false)
                keyDown?.flags = .maskShift
                keyUp?.flags = .maskShift
                keyDown?.post(tap: .cghidEventTap)
                keyUp?.post(tap: .cghidEventTap)
            }
            if index % 50 == 49 {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }
}
