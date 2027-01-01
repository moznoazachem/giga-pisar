// TinyASR by Telegram: a 32 MB speech model (Russian, English, Ukrainian) with its own
// Rust library instead of onnxruntime. Picked in Settings and downloaded then.
// Everything runs on this Mac: the library opens no connections.

import Foundation

final class TinyAsr {
    /// The live decoder, not the library's file mode: that one drops words said after a pause.
    fileprivate static let step = 1600                // 100 ms
    /// Speech that starts at the very first sample comes out empty without a quiet lead-in.
    fileprivate static let leadIn = [Float](repeating: 0, count: 8000)

    #if arch(arm64)
    fileprivate let models: OpaquePointer

    init(modelDir: String) throws {
        var err = [CChar](repeating: 0, count: 512)
        guard let m = tinyasr_load_file("\(modelDir)/tinyasr_en-ru-uk.tzf", "\(modelDir)/tinyasr_vad.onnx", &err, err.count) else {
            throw OrtError.failed("TinyASR: \(String(cString: err))")
        }
        models = m
        tinyasr_set_threads(m, 4)
    }

    deinit { tinyasr_free(models) }

    /// One recording being recognized. The library's object is not thread-safe: one queue only.
    final class Session {
        private let owner: TinyAsr        // the models must outlive the session
        private let session: OpaquePointer
        private var final: [String] = []
        private var draft: [String] = []

        init(_ owner: TinyAsr) throws {
            var err = [CChar](repeating: 0, count: 512)
            // One language per recording is all the library takes; English words inside Russian speech stay possible.
            guard let s = tinyasr_session_new(owner.models, "ru", nil, 0, 0, &err, err.count) else {
                throw OrtError.failed("TinyASR: \(String(cString: err))")
            }
            self.owner = owner
            session = s
            push(TinyAsr.leadIn)
        }

        deinit { tinyasr_session_free(session) }

        /// 16 kHz mono.
        func push(_ samples: [Float]) {
            samples.withUnsafeBufferPointer { p in
                var i = 0
                while i < p.count {
                    let n = min(TinyAsr.step, p.count - i)
                    take(tinyasr_session_push(session, p.baseAddress! + i, n))
                    i += n
                }
            }
        }

        func finish() -> String {
            take(tinyasr_session_finish(session))
            draft = []
            return settled
        }

        /// The words that will not change any more, and the ones that still may.
        var settled: String { final.joined().trimmingCharacters(in: .whitespacesAndNewlines) }
        var tentative: String { draft.joined().trimmingCharacters(in: .whitespacesAndNewlines) }

        private func take(_ json: UnsafePointer<CChar>?) {
            guard let json, let events = try? JSONDecoder().decode([Event].self, from: Data(String(cString: json).utf8)) else { return }
            for event in events {
                switch event.type {
                case "commit": final += Self.texts(event.words); draft = []
                case "replace": final = Self.texts(event.words); draft = []
                case "partial": draft = Self.texts(event.open) + Self.texts(event.tail)
                default: break
                }
            }
        }

        /// Each word carries the space before it.
        private static func texts(_ words: [Event.Word]?) -> [String] {
            (words ?? []).map { ($0.join == true ? "" : " ") + $0.text }
        }
    }

    func transcribe(samples: [Float]) throws -> String {
        let session = try Session(self)
        session.push(samples)
        return session.finish()
    }
    #else
    init(modelDir: String) throws { throw OrtError.failed("TinyASR: Apple Silicon only in this build") }
    func transcribe(samples: [Float]) throws -> String { "" }
    final class Session {
        let settled = "", tentative = ""
        init(_ owner: TinyAsr) throws { throw OrtError.failed("TinyASR: Apple Silicon only in this build") }
        func push(_ samples: [Float]) {}
        func finish() -> String { "" }
    }
    #endif

    fileprivate struct Event: Decodable {
        struct Word: Decodable { let text: String; let join: Bool? }
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }
}
