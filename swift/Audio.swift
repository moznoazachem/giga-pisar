// Чтение записей и нарезка длинных на куски по паузам.

import Foundation

enum Audio {
    /// Читает 16-битный моно wav. Ничего лишнего: именно такой пишет само приложение.
    static func readWav(_ path: String) throws -> (samples: [Float], rate: Int) {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard data.count > 44 else { throw OrtError.failed("слишком короткий wav: \(path)") }

        func u32(_ o: Int) -> UInt32 {
            UInt32(data[o]) | UInt32(data[o+1]) << 8 | UInt32(data[o+2]) << 16 | UInt32(data[o+3]) << 24
        }
        func u16(_ o: Int) -> UInt16 { UInt16(data[o]) | UInt16(data[o+1]) << 8 }

        guard u32(0) == 0x4646_4952 else { throw OrtError.failed("это не wav: \(path)") }

        var rate = 16000, channels = 1, bits = 16
        var i = 12
        while i + 8 <= data.count {
            let id = u32(i), size = Int(u32(i + 4))
            let body = i + 8
            if id == 0x2074_6D66 {                    // "fmt "
                guard body + 16 <= data.count else { throw OrtError.failed("битый wav: \(path)") }
                channels = Int(u16(body + 2))
                rate = Int(u32(body + 4))
                bits = Int(u16(body + 14))
            } else if id == 0x6174_6164 {             // "data"
                guard bits == 16 else { throw OrtError.failed("нужен 16-битный wav, а тут \(bits)") }
                let end = min(body + size, data.count)
                var out = [Float]()
                out.reserveCapacity((end - body) / 2 / max(1, channels))
                var p = body
                while p + 2 * channels <= end {
                    let v = Int16(bitPattern: UInt16(data[p]) | UInt16(data[p+1]) << 8)
                    out.append(Float(v) / 32768.0)    // берём первый канал
                    p += 2 * channels
                }
                return (out, rate)
            }
            i = body + size + (size % 2)
        }
        throw OrtError.failed("в wav нет данных: \(path)")
    }

    /// Пишет 16-битный моно wav — след последней диктовки, чтобы при
    /// жалобе «вставился кусочек» можно было послушать, что реально
    /// дошло до распознавания. Ошибки не смертельны: файл — только улика.
    static func writeWav(_ samples: [Float], rate: Int, to path: String) {
        var data = Data(capacity: 44 + samples.count * 2)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        let body = UInt32(samples.count * 2)
        data.append(contentsOf: "RIFF".utf8); u32(36 + body)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8); u32(16)
        u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        data.append(contentsOf: "data".utf8); u32(body)
        for x in samples {
            u16(UInt16(bitPattern: Int16(max(-32768, min(32767, Int(x * 32767))))))
        }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    /// Середины пауз, в отсчётах, — кандидаты в точки разреза.
    /// Повторяет ffmpeg silencedetect: тише порога дольше заданного времени.
    static func silences(_ x: [Float], rate: Int,
                         noiseDb: Float = -35, minSeconds: Double = 0.3) -> [Int] {
        let threshold = powf(10.0, noiseDb / 20.0)
        let minRun = Int(minSeconds * Double(rate))
        var points: [Int] = []
        var start = -1

        for i in 0..<x.count {
            if abs(x[i]) < threshold {
                if start < 0 { start = i }
            } else if start >= 0 {
                if i - start >= minRun {
                    points.append((start + i) / 2)
                }
                start = -1
            }
        }
        return points
    }

    /// Границы кусков в отсчётах: не длиннее предела, разрез — по последней паузе
    /// перед ним, а без пауз — по самому тихому месту перед ним.
    static func chunkBounds(_ x: [Float], rate: Int, noiseDb: Float = -35, maxChunk: Double) -> [Range<Int>] {
        let pauses = silences(x, rate: rate, noiseDb: noiseDb)
        let limit = Int(maxChunk * Double(rate))
        var bounds: [Range<Int>] = []
        var pos = 0
        while x.count - pos > limit {
            let cut = pauses.last { $0 > pos + 3 * rate && $0 <= pos + limit }
                ?? quietest(x, rate: rate, before: pos + limit)
            bounds.append(pos..<cut)
            pos = cut
        }
        bounds.append(pos..<x.count)
        return bounds
    }

    /// The middle of the quietest 100 ms in the 4 seconds before `end`: speech without
    /// pauses is cut between words. A shorter window finds the silence inside a word,
    /// before a "t" or a "k".
    private static func quietest(_ x: [Float], rate: Int, before end: Int) -> Int {
        let window = rate / 10
        var best = end - window, least = Float.infinity
        for from in stride(from: end - 4 * rate, through: end - window, by: rate / 100) {
            var energy: Float = 0
            for i in from..<(from + window) { energy += x[i] * x[i] }
            if energy <= least { least = energy; best = from }
        }
        return best + window / 2
    }

    /// The longest take recognized in one go. The model takes 25 seconds, so at the usual
    /// 24 a second over is no reason to cut; a shorter limit, picked in Settings, is kept.
    static func wholeLimit(_ maxChunk: Double) -> Double { maxChunk < 24 ? maxChunk : maxChunk + 1 }

    /// The end of the first chunk of `x`, sound of a recording that still goes on, in
    /// samples. nil while sound yet to come could move it: the chunks must be the same
    /// ones chunkBounds makes of the whole recording.
    static func settledChunkEnd(_ x: [Float], rate: Int, noiseDb: Float = -35, maxChunk: Double) -> Int? {
        let total = Double(x.count) / Double(rate)
        guard total > wholeLimit(maxChunk) else { return nil }
        // The cut goes through the middle of a pause, and the middle of a pause that
        // has not ended is still moving.
        let threshold = powf(10.0, noiseDb / 20.0)
        let quiet = x.reversed().prefix { abs($0) < threshold }.count
        guard (x.count - quiet + x.count) / 2 > Int(maxChunk * Double(rate)) else { return nil }
        return chunkBounds(x, rate: rate, noiseDb: noiseDb, maxChunk: maxChunk)[0].upperBound
    }
}
