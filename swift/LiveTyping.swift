// The words typed right into the field while the person is still speaking.
// Goes through Accessibility; Chromium takes such an edit and ignores it, so there the text goes in
// as key events sent to that app alone, without the modifiers the person is holding down.
// Before every edit the draft must still be exactly where it was put, so nobody else's text is
// ever replaced; after every edit the field is read back. A field that fails either is left alone.

import AppKit

/// One replacement inside the draft, in UTF-16 units from its start.
struct DraftEdit: Equatable {
    var at: Int
    var delete: Int
    var insert: String

    static func between(_ old: String, _ new: String) -> DraftEdit? {
        guard old != new else { return nil }
        let same = zip(old, new).prefix { $0 == $1 }.count
        let at = String(old.prefix(same)).utf16.count
        return DraftEdit(at: at, delete: old.utf16.count - at, insert: String(new.dropFirst(same)))
    }
}

final class LiveTyping {
    enum Outcome { case done, untouched, lost }   // lost: the draft is still in the field, but no longer ours to edit

    let field: AXUIElement
    private let queue = DispatchQueue(label: "giga.live-typing", qos: .userInitiated)
    // Where the draft begins, in the text and as the caret is counted. The same number, except on web pages:
    // there the caret skips the breaks between paragraphs, and the first words show where they really went.
    private var textAt: Int                       // queue only
    private var start: Int                        // queue only
    private let original: String?
    private var typed = ""                        // queue only
    private var byKeys = false                    // queue only
    private var attempt: String?                  // queue only: written, but not seen in the field yet
    private var given: Outcome?                   // queue only: why the draft is not followed any more
    private let lock = NSLock()
    private var wanted: String?                   // the newest draft: the ones in between are skipped
    private var closed = false

    /// nil when the field cannot be read and edited reliably: the words are then shown by the wave.
    /// Takes up to a few requests to the other app, so not for the main thread.
    init?(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, 0.3)
        let role = Self.copy(element, kAXRoleAttribute) as? String ?? ""
        guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role),
              Self.copy(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole as String,
              Self.settable(element, kAXSelectedTextAttribute), Self.settable(element, kAXSelectedTextRangeAttribute),
              let at = Self.selection(element), at.length == 0, at.location >= 0 else { return nil }
        // Can it be read back at all?
        if at.location > 0 {
            guard Self.text(element, CFRange(location: at.location - 1, length: 1))?.utf16.count == 1 else { return nil }
        }
        field = element
        start = at.location
        textAt = at.location
        original = (Self.copy(element, kAXValueAttribute) as? String).map(Self.plain)
    }

    /// The words so far. `allowed` is asked right before the edit; `failed` comes once, when this field turns out unfit.
    func show(_ draft: String, allowed: @escaping () -> Bool, failed: @escaping () -> Void) {
        lock.lock()
        let waiting = wanted != nil
        if !closed { wanted = draft }
        let skip = closed || waiting
        lock.unlock()
        guard !skip else { return }
        queue.async { [self] in
            lock.lock()
            let draft = closed ? nil : wanted
            wanted = nil
            lock.unlock()
            guard let draft, given == nil, allowed(), focused() else { return }
            // The caret is elsewhere: the person is busy in the field, the draft waits.
            guard let caret = Self.selection(field), caret.length == 0,
                  caret.location == start + typed.utf16.count else { return }
            let outcome = write(draft)
            if outcome != .done { given = outcome; failed() }
        }
    }

    /// Nothing of the draft is in the field.
    var isEmpty: Bool { queue.sync { typed.isEmpty && given == .untouched } }

    /// The final text instead of the draft; an empty one takes the draft away.
    func settle(_ text: String, done: @escaping (Outcome) -> Void) {
        lock.lock(); closed = true; wanted = nil; lock.unlock()
        queue.async { [self] in
            // It did get there, only later than we waited.
            if let late = attempt, stands(late) { typed = late; given = nil }
            var outcome = given ?? .done
            if outcome == .done {
                let before = Self.selection(field), end = start + typed.utf16.count
                // Keys go where the caret is: moved away, the draft is out of their reach.
                let reachable = !byKeys || (focused() && before.map { $0.location == end && $0.length == 0 } == true)
                outcome = reachable ? replace(with: text) : .lost
                // Clicked elsewhere meanwhile: the caret goes back to where the person has put it.
                if outcome == .done, let before, before.location != end || before.length > 0 {
                    let shift = before.location >= end ? start + typed.utf16.count - end : 0
                    if before.location >= end || before.location + before.length <= start {
                        Self.select(field, CFRange(location: before.location + shift, length: before.length))
                    }
                }
            }
            DispatchQueue.main.async { done(outcome) }
        }
    }

    /// The person has not gone to another field of the same app.
    private func focused() -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(field, &pid) == .success else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let now = Self.copy(app, kAXFocusedUIElementAttribute) else { return false }
        return CFEqual(now, field)
    }

    private func write(_ draft: String) -> Outcome {
        let outcome = replace(with: draft)
        guard outcome == .untouched, !byKeys, typed.isEmpty else { return outcome }
        byKeys = true
        return replace(with: draft)
    }

    private func replace(with new: String) -> Outcome {
        guard let edit = DraftEdit.between(typed, new) else { return .done }
        guard holds(typed) else { return typed.isEmpty ? .untouched : .lost }
        if byKeys {
            guard press(edit) else { return typed.isEmpty ? .untouched : .lost }
        } else {
            let range = CFRange(location: start + edit.at, length: edit.delete)
            guard Self.select(field, range), let now = Self.selection(field),
                  now.location == range.location, now.length == range.length,
                  AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, edit.insert as CFString) == .success
            else { return typed.isEmpty && holds("") ? .untouched : .lost }
        }
        attempt = new
        // Some apps apply it a moment later.
        for _ in 0..<(byKeys ? 40 : 12) {
            if stands(new) || (byKeys && typed.isEmpty && found(new)) { typed = new; attempt = nil; return .done }
            usleep(20_000)
        }
        // Accepted and ignored: the field is as it was.
        if typed.isEmpty, let caret = Self.selection(field), caret.location == start, caret.length == 0 { return .untouched }
        // The first words went in, but this field does not read back what is in it: take them out again.
        if byKeys, typed.isEmpty, let caret = Self.selection(field), caret.length == 0, caret.location > start {
            typed = new
            _ = press(DraftEdit(at: 0, delete: new.utf16.count, insert: ""))
            typed = ""
            for _ in 0..<40 {
                if let caret = Self.selection(field), caret.location <= start { attempt = nil; return .untouched }
                usleep(20_000)
            }
        }
        return .lost
    }

    /// Backspaces and typing, sent to the field's own app: they cannot land in another one.
    private func press(_ edit: DraftEdit) -> Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(field, &pid) == .success, let source = CGEventSource(stateID: .privateState) else { return false }
        func key(_ code: CGKeyCode, _ text: [UniChar] = []) {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
                e.flags = []
                if !text.isEmpty { e.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
                e.postToPid(pid)
            }
        }
        let cut = (typed as NSString).substring(from: edit.at)
        for _ in cut { key(51) }
        // One event carries only so much text; a character is never split between two.
        var piece: [UniChar] = []
        for c in edit.insert {
            let units = Array(String(c).utf16)
            if piece.count + units.count > 16 { key(0, piece); piece = [] }
            piece += units
        }
        if !piece.isEmpty { key(0, piece) }
        return true
    }

    /// The text is in its place and the caret is right after it.
    private func stands(_ text: String) -> Bool {
        guard holds(text), let caret = Self.selection(field), caret.length == 0 else { return false }
        return caret.location == start + text.utf16.count
    }

    private func holds(_ text: String) -> Bool {
        if text.isEmpty { return true }
        let range = CFRange(location: textAt, length: text.utf16.count)
        let there = byKeys ? Self.cut(Self.copy(field, kAXValueAttribute) as? String, range) : Self.text(field, range)
        return there.map(Self.plain) == Self.plain(text)
    }

    /// The first words are in, but not at the caret's number: look for the place where the field differs from what it was.
    private func found(_ text: String) -> Bool {
        guard let original, let caret = Self.selection(field), caret.length == 0, caret.location > start,
              let now = Self.copy(field, kAXValueAttribute) as? String else { return false }
        let all = Self.plain(now) as NSString, new = Self.plain(text)
        var from = 0
        while from < all.length {
            let at = all.range(of: new, range: NSRange(location: from, length: all.length - from))
            guard at.location != NSNotFound else { return false }
            if Self.trimmed(all.replacingCharacters(in: at, with: "")) == Self.trimmed(original) {
                textAt = at.location
                start = caret.location - text.utf16.count
                return true
            }
            from = at.location + 1
        }
        return false
    }

    /// A web page keeps a space at the end of a line as a non-breaking one.
    private static func plain(_ s: String) -> String { s.replacingOccurrences(of: "\u{a0}", with: " ") }
    /// An empty last line comes and goes in what a web page answers.
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func cut(_ s: String?, _ r: CFRange) -> String? {
        guard let s = s as NSString?, r.location >= 0, r.location + r.length <= s.length else { return nil }
        return s.substring(with: NSRange(location: r.location, length: r.length))
    }

    // MARK: - the field

    private static func copy(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    private static func settable(_ e: AXUIElement, _ name: String) -> Bool {
        var yes: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(e, name as CFString, &yes) == .success && yes.boolValue
    }

    private static func selection(_ e: AXUIElement) -> CFRange? {
        guard let v = copy(e, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        return AXValueGetValue(v as! AXValue, .cfRange, &r) ? r : nil
    }

    @discardableResult
    private static func select(_ e: AXUIElement, _ range: CFRange) -> Bool {
        var r = range
        guard let v = AXValueCreate(.cfRange, &r) else { return false }
        return AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, v) == .success
    }

    private static func text(_ e: AXUIElement, _ range: CFRange) -> String? {
        var r = range, v: CFTypeRef?
        if let rv = AXValueCreate(.cfRange, &r),
           AXUIElementCopyParameterizedAttributeValue(e, kAXStringForRangeParameterizedAttribute as CFString, rv, &v) == .success,
           let s = v as? String { return s }
        return cut(copy(e, kAXValueAttribute) as? String, range)
    }
}
