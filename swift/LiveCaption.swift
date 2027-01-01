// The words heard so far, under the wave while the person is still speaking.
// Settled words are dark, the ones the model may still change are grey.
// For the fields where the words cannot go right into the text (see LiveTyping).

import AppKit

final class LiveCaptionView: NSView {
    static let width: CGFloat = 420
    private static let lines: CGFloat = 4
    private static let pad = NSSize(width: 14, height: 9)
    private static let font = NSFont.systemFont(ofSize: 14)
    private static let lineHeight = ceil(font.ascender - font.descender + font.leading)
    private var line = NSAttributedString()

    override var isFlipped: Bool { true }

    /// Takes the text and answers how much room it needs. A long take shows its end.
    func set(_ settled: String, _ tentative: String) -> NSSize {
        var dark = Substring(settled), grey = Substring(tentative), cut = false
        // Far more than fits in four lines: keeps measuring cheap however long the take is.
        if grey.count > 300 { grey = grey.suffix(300); dark = ""; cut = true }
        if dark.count + grey.count > 400 { dark = dark.suffix(400 - grey.count); cut = true }
        let room = Self.width - 2 * Self.pad.width
        while true {
            line = Self.styled((cut ? "…" : "") + dark, String(grey))
            let r = line.boundingRect(with: NSSize(width: room, height: .greatestFiniteMagnitude),
                                      options: [.usesLineFragmentOrigin, .usesFontLeading])
            if r.height <= Self.lineHeight * Self.lines + 2 || (dark.isEmpty && grey.isEmpty) {
                needsDisplay = true
                return NSSize(width: min(ceil(r.width), room) + 2 * Self.pad.width, height: ceil(r.height) + 2 * Self.pad.height)
            }
            cut = true
            if dark.isEmpty { grey = Self.withoutFirstWord(grey) } else { dark = Self.withoutFirstWord(dark) }
        }
    }

    private static func withoutFirstWord(_ s: Substring) -> Substring {
        guard let space = s.dropFirst().firstIndex(of: " ") else { return "" }
        return s[s.index(after: space)...]
    }

    private static func styled(_ dark: String, _ grey: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: dark, attributes: [
            .font: font, .foregroundColor: NSColor.black.withAlphaComponent(0.85)])
        let gap = dark.isEmpty || dark == "…" || grey.isEmpty ? "" : " "
        s.append(NSAttributedString(string: gap + grey, attributes: [
            .font: font, .foregroundColor: NSColor.black.withAlphaComponent(0.45)]))
        return s
    }

    override func draw(_ dirtyRect: NSRect) {
        // The same light plate as the wave.
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 13, yRadius: 13)
        NSColor.white.withAlphaComponent(0.96).setFill()
        plate.fill()
        NSColor.black.withAlphaComponent(0.12).setStroke()
        plate.stroke()
        line.draw(with: bounds.insetBy(dx: Self.pad.width, dy: Self.pad.height),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}

final class LiveCaption {
    private let panel: NSPanel
    private let view = LiveCaptionView()

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 30),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = view
    }

    /// Next to the wave: under it by the cursor, over it at the bottom of the screen.
    func show(_ settled: String, _ tentative: String, by wave: NSWindow, above: Bool) {
        guard !(settled.isEmpty && tentative.isEmpty) else { hide(); return }
        let size = view.set(settled, tentative)
        let near = wave.frame
        let under = near.minY - size.height - 6, over = near.maxY + 6
        var origin = above ? NSPoint(x: near.midX - size.width / 2, y: over) : NSPoint(x: near.minX, y: under)
        if let f = (wave.screen ?? NSScreen.main)?.visibleFrame {
            if origin.y < f.minY + 4 { origin.y = over }
            origin.x = min(max(origin.x, f.minX + 4), f.maxX - size.width - 4)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.invalidateShadow()
        // A child window travels with the wave when that follows the caret or is dragged.
        if panel.parent == nil { wave.addChildWindow(panel, ordered: .above) }
    }

    func hide() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}
