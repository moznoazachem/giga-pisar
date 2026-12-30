import Foundation

// Standalone shim for the app's error type; no model or microphone used.
enum OrtError: Error { case failed(String) }

/// Chunks settled while the recording grows must be the ones cut from the whole of it.
@main struct EarlyChunksTests {
    static let rate = 1000, maxChunk = 24.0

    /// Speech and pauses by turns, seconds each; speech comes first.
    static func sound(_ turns: [Double]) -> [Float] {
        turns.enumerated().flatMap { i, seconds in
            [Float](repeating: i % 2 == 0 ? 0.5 : 0, count: Int(seconds * Double(rate)))
        }
    }

    static func cutsOfWhole(_ x: [Float]) -> [Int] {
        let total = Double(x.count) / Double(rate)
        guard total > maxChunk + 1 else { return [] }
        return Audio.chunkBounds(total: total, silences: Audio.silences(x, rate: rate), maxChunk: maxChunk)
            .dropLast().map { Int($0.1 * Double(rate)) }
    }

    static func cutsWhileRecording(_ x: [Float], step: Int) -> [Int] {
        var cuts: [Int] = [], from = 0
        for now in stride(from: step, through: x.count, by: step) {
            guard let end = Audio.settledChunkEnd(Array(x[from..<now]), rate: rate, maxChunk: maxChunk) else { continue }
            from += end
            cuts.append(from)
        }
        return cuts
    }

    static func check(_ turns: [Double], _ name: String) {
        let x = sound(turns), whole = cutsOfWhole(x), early = cutsWhileRecording(x, step: rate)
        precondition(early.count <= whole.count, "\(name): \(early) against \(whole)")
        precondition(zip(early, whole).allSatisfy { abs($0 - $1) <= 2 }, "\(name): \(early) against \(whole)")
        // At most the last cut may still be open when the recording stops.
        precondition(whole.count - early.count <= 1, "\(name): \(early) against \(whole)")
    }

    static func main() {
        precondition(Audio.settledChunkEnd(sound([10, 1, 14]), rate: rate, maxChunk: maxChunk) == nil)
        print("PASS a take of 25 seconds is left whole")

        // The pause goes on: its middle may still land before the limit.
        precondition(Audio.settledChunkEnd(sound([10, 1, 11, 3.5]), rate: rate, maxChunk: maxChunk) == nil)
        precondition(Audio.settledChunkEnd(sound([10, 1, 11, 3.5, 0.5]), rate: rate, maxChunk: maxChunk) == 23750)
        // Its middle is already past the limit: the earlier pause it is.
        precondition(Audio.settledChunkEnd(sound([10, 1, 12, 3]), rate: rate, maxChunk: maxChunk) == 10500)
        print("PASS a pause still going on is waited for only while it matters")

        check([90], "no pauses")
        check([23, 1, 23, 1, 23, 1, 23], "pauses at the limit")
        var random = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let turns = (0..<40).map { i in
                Double.random(in: i % 2 == 0 ? 0.2...9 : 0.05...4, using: &random)
            }
            check(turns, "\(turns)")
        }
        print("PASS chunks cut while recording match the chunks of the whole take")
    }
}
