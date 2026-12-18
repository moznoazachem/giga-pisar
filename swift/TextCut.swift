// Cuts pieces out of a take and tidies the seams: a stray comma goes, double spaces
// collapse, a sentence that now starts with a small letter gets a capital one.
// Shared by hesitation sounds and dictionary phrases marked to cut. Foundation only.

import Foundation

enum TextCut {
    private static let sentenceEnds = ".!?…"
    private static let afterCut = ",.!?…"
    /// After these a cut piece takes its comma along, as at the start of a sentence.
    private static let openers = "«\"„“(—–:"
    private static let dashes = "—–-"

    /// `ranges` are UTF-16 ranges of `text`, in order and not overlapping.
    /// `asWritten` are UTF-16 offsets where text starts that must keep its first letter as it is
    /// (a dictionary replacement such as "iPhone"), even at the start of a sentence.
    static func cut(_ text: String, _ ranges: [NSRange], asWritten: Set<Int> = []) -> String {
        guard !ranges.isEmpty else { return text }
        let source = text as NSString
        var out = ""
        var at = 0
        var capitalize = false

        func push(_ chunk: String, from location: Int) {
            guard !chunk.isEmpty else { return }
            out += capitalize && !asWritten.contains(location) ? chunk.prefix(1).uppercased() + chunk.dropFirst() : chunk
            capitalize = false
        }
        // Nil only past the end; half of an emoji is no punctuation and reads as a plain symbol.
        func character(_ index: Int) -> Character? {
            guard index < source.length else { return nil }
            return Unicode.Scalar(source.character(at: index)).map(Character.init) ?? "\u{FFFD}"
        }

        for range in ranges {
            if range.location < at { continue }
            push(source.substring(with: NSRange(location: at, length: range.location - at)), from: at)
            at = range.location + range.length
            var before = out
            while let last = before.last, last == " " || last == "\t" { before.removeLast() }
            let opensSentence = before.last.map { sentenceEnds.contains($0) || $0.isNewline } ?? true
            if opensSentence {
                // "А-а, просто сразу" -> "Просто сразу": the cut piece goes with its own punctuation.
                while let next = character(at), afterCut.contains(next) { at += 1 }
                while let next = character(at), next == " " || next == "\t" { at += 1 }
                // "Короче — я пошёл" -> "Я пошёл": a dash left at the very start goes too.
                if let next = character(at), dashes.contains(next), let after = character(at + 1), after == " " {
                    at += 1
                    while let next = character(at), next == " " || next == "\t" { at += 1 }
                }
                if source.substring(with: range).first?.isUppercase == true { capitalize = true }
                continue
            }
            if let last = before.last, openers.contains(last) {
                // "«Короче, я пошёл»" -> "«Я пошёл»", "сказал: короче, идём" -> "сказал: идём":
                // what stood before the piece stays as it is, the comma after it goes.
                if character(at) == "," { at += 1 }
                while let next = character(at), next == " " || next == "\t" { at += 1 }
                if source.substring(with: range).first?.isUppercase == true { capitalize = true }
                continue
            }
            out = before
            let next = character(at)
            if out.last == "," {
                if next == "," {
                    // "сообщения, э-э, которые" -> "сообщения, которые": one comma is enough.
                    at += 1
                } else if next.map({ sentenceEnds.contains($0) }) ?? true {
                    // "завтра, э-э." -> "завтра."
                    out.removeLast()
                }
            }
        }
        push(source.substring(from: at), from: at)

        var cleaned = out.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.last == "," { cleaned.removeLast() }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.contains(where: { $0.isLetter || $0.isNumber }) ? cleaned : ""
    }
}
