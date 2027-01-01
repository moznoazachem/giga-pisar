// Recognition while the person is still speaking: the microphone's audio goes to the model
// as it arrives, so the words can be shown at once and little is left to do on release.
// Only for models that listen this way (TinyASR); everything here lives on one queue.

import AVFoundation

final class LiveTake {
    private let session: TinyAsr.Session
    private var resampler: StreamResampler?
    private var heard = 0.0                       // seconds
    private var shown = ""
    /// The settled words and the ones that may still change.
    private let onText: (String, String) -> Void

    init(_ model: TinyAsr, onText: @escaping (String, String) -> Void) throws {
        session = try TinyAsr.Session(model)
        self.onText = onText
    }

    func feed(_ mono: [Float], rate: Double) {
        // Another microphone took over in the middle: its rate may differ.
        if resampler?.rate != rate {
            if let rest = resampler?.finish() { session.push(rest) }
            resampler = StreamResampler(from: rate)
        }
        guard let resampler else { return }
        heard += Double(mono.count) / rate
        session.push(resampler.feed(mono))
        let settled = session.settled, tentative = session.tentative
        guard settled + "|" + tentative != shown else { return }
        shown = settled + "|" + tentative
        onText(settled, tentative)
    }

    /// The whole text; nil when part of the recording never got here, and it has to be recognized anew.
    func finish(expecting seconds: Double) -> String? {
        if let rest = resampler?.finish() { session.push(rest) }
        let text = session.finish()
        return abs(heard - seconds) < 0.2 ? text : nil
    }
}

/// Apple's converter fed piece by piece: it keeps its state, so there are no clicks between the pieces.
final class StreamResampler {
    let rate: Double
    private let from: AVAudioFormat
    private let to: AVAudioFormat
    private let converter: AVAudioConverter

    init?(from rate: Double, to target: Double = 16000) {
        guard let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: target, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: from, to: to) else { return nil }
        self.rate = rate
        self.from = from
        self.to = to
        self.converter = converter
    }

    func feed(_ x: [Float]) -> [Float] { run(x, last: false) }
    func finish() -> [Float] { run([], last: true) }

    private func run(_ x: [Float], last: Bool) -> [Float] {
        var input: AVAudioPCMBuffer?
        if !x.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(x.count)) {
            b.frameLength = AVAudioFrameCount(x.count)
            x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
            input = b
        }
        var out: [Float] = []
        while let buffer = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: 4096) {
            var err: NSError?
            let status = converter.convert(to: buffer, error: &err) { _, state in
                if let b = input { input = nil; state.pointee = .haveData; return b }
                state.pointee = last ? .endOfStream : .noDataNow
                return nil
            }
            if buffer.frameLength > 0 {
                out += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            }
            if status != .haveData || buffer.frameLength == 0 { break }
        }
        return out
    }
}
