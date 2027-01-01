import Foundation

// Standalone shim for the app's error type; no model or microphone used.
enum OrtError: Error { case failed(String) }

/// Chunks settled while the recording grows must be the ones cut from the whole of it.
@main struct EarlyChunksTests {
    static let rate = 1000

    /// Speech and pauses by turns, seconds each; speech comes first.
    static func sound(_ turns: [Double]) -> [Float] {
        turns.enumerated().flatMap { i, seconds in
            [Float](repeating: i % 2 == 0 ? 0.5 : 0, count: Int(seconds * Double(rate)))
        }
    }

    static func cutsOfWhole(_ x: [Float], maxChunk: Double) -> [Int] {
        let total = Double(x.count) / Double(rate)
        guard total > Audio.wholeLimit(maxChunk) else { return [] }
        return Audio.chunkBounds(x, rate: rate, maxChunk: maxChunk).dropLast().map(\.upperBound)
    }

    static func cutsWhileRecording(_ x: [Float], step: Int, maxChunk: Double) -> [Int] {
        var cuts: [Int] = [], from = 0
        for now in stride(from: step, through: x.count, by: step) {
            guard let end = Audio.settledChunkEnd(Array(x[from..<now]), rate: rate, maxChunk: maxChunk) else { continue }
            from += end
            cuts.append(from)
        }
        return cuts
    }

    static func check(_ x: [Float], _ name: String, maxChunk: Double) {
        let whole = cutsOfWhole(x, maxChunk: maxChunk)
        let early = cutsWhileRecording(x, step: rate, maxChunk: maxChunk)
        precondition(whole.starts(with: early), "\(name): \(early) against \(whole)")
        // At most the last cut may still be open when the recording stops.
        precondition(whole.count - early.count <= 1, "\(name): \(early) against \(whole)")
        // The chunks as they are recognized: the early ones, then the rest after stop.
        let done = early.last ?? 0, rest = Array(x[done...])
        let ends = [0] + early + cutsAfterStop(rest, first: done == 0, maxChunk: maxChunk).map { done + $0 } + [x.count]
        let longest = zip(ends, ends.dropFirst()).map { $1 - $0 }.max()!
        precondition(Double(longest) / Double(rate) <= Audio.wholeLimit(maxChunk), "\(name): a chunk of \(longest) ms")
    }

    static func cutsAfterStop(_ rest: [Float], first: Bool, maxChunk: Double) -> [Int] {
        if first { return cutsOfWhole(rest, maxChunk: maxChunk) }
        return Audio.chunkBounds(rest, rate: rate, maxChunk: maxChunk).dropLast().map(\.upperBound)
    }

    static func main() {
        precondition(Audio.settledChunkEnd(sound([10, 1, 14]), rate: rate, maxChunk: 24) == nil)
        precondition(Audio.wholeLimit(24) == 25 && Audio.wholeLimit(15) == 15)
        print("PASS a take of 25 seconds is left whole, a shorter limit is kept")

        // The pause goes on: its middle may still land before the limit.
        precondition(Audio.settledChunkEnd(sound([10, 1, 11, 3.5]), rate: rate, maxChunk: 24) == nil)
        precondition(Audio.settledChunkEnd(sound([10, 1, 11, 3.5, 0.5]), rate: rate, maxChunk: 24) == 23750)
        // Its middle is already past the limit: the earlier pause it is.
        precondition(Audio.settledChunkEnd(sound([10, 1, 12, 3]), rate: rate, maxChunk: 24) == 10500)
        print("PASS a pause still going on is waited for only while it matters")

        // No pause of 0.3 s: the gap between words it is, not the shorter silence inside
        // a word, nor a gap too far from the limit.
        let gaps = sound([15, 0.2, 5.8, 0.15, 1.35, 0.04, 3])
        let cut = Audio.settledChunkEnd(gaps, rate: rate, maxChunk: 24)!
        precondition((21000...21150).contains(cut), "cut at \(cut)")
        print("PASS speech without pauses is cut at the quietest place before the limit")

        var random = SystemRandomNumberGenerator()
        for maxChunk in [24.0, 15, 10] {
            check(sound([90]), "no pauses", maxChunk: maxChunk)
            check(sound([23, 1, 23, 1, 23, 1, 23]), "pauses at the limit", maxChunk: maxChunk)
            for _ in 0..<200 {
                let turns = (0..<40).map { i in
                    Double.random(in: i % 2 == 0 ? 0.2...9 : 0.05...4, using: &random)
                }
                check(sound(turns), "\(turns)", maxChunk: maxChunk)
            }
            for _ in 0..<50 {
                // Loudness changes all the time, but there is never a pause.
                let turns = (0..<300).map { i in
                    Double.random(in: i % 2 == 0 ? 0.1...0.6 : 0.02...0.25, using: &random)
                }
                check(sound(turns), "\(turns)", maxChunk: maxChunk)
            }
        }
        print("PASS chunks cut while recording match the whole take and keep to 24, 15 and 10 seconds")
    }
}
