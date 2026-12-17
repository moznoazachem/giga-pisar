// Cuts hesitation sounds out of a take: "э-э", "а-а", "м-м" and their spellings. Runs on the
// Mac, so it works with the Brain off and without a network. Words that are sometimes filler
// and sometimes meaning ("вот", "ну", "короче") are not touched: that is the Brain's job.
// Foundation only.

import Foundation

enum Hesitations {
    /// On by default, as on Android.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "dropHesitations") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "dropHesitations") }
    }

    // A lone "а" is a conjunction and "мм" is millimetres, so those two stay. A sound in quotes
    // is somebody talking about the sound itself.
    private static let sound = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}«"„“-])"# +
        #"(?:[эЭ]+(?:-[эЭ]+)*[мМ]*|[аА]+(?:-[аА]+)+|[аА]{3,}|[мМ]+(?:-[мМ]+)+|[мМ]{3,})"# +
        #"(?![\p{L}\p{N}»"“”-])"#)

    static func removed(_ text: String) -> String {
        let ranges = sound.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
        return TextCut.cut(text, ranges)
    }
}
