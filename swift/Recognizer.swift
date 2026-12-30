// Распознавание речи целиком на Swift: звук → признаки → энкодер →
// жадное декодирование RNN-T → текст. Питон больше не участвует.
//
// Повторяет питоновское ядро giga_core.py шаг в шаг. Расхождения
// проверяются сверкой на наборе записей — см. scripts/сверка-swift.sh.

import Foundation

/// Настройки, вычитанные из yaml рядом с моделью.
struct ModelConfig {
    var features = FeatureConfig()
    var predHidden = 320
    var predLayers = 1
    /// GigaAM v4 only: the heads the encoder returns, in order ("e2e", "raw").
    var heads: [String] = []

    /// Разбор нужных строк yaml. Полноценный разбор здесь избыточен:
    /// нужны считаные числа, и все ключи в этом файле уникальны по смыслу.
    static func load(_ path: String) -> ModelConfig {
        var c = ModelConfig()
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return c }

        func intValue(_ key: String) -> Int? {
            for line in text.components(separatedBy: .newlines) {
                let s = line.trimmingCharacters(in: .whitespaces)
                guard s.hasPrefix(key + ":") else { continue }
                return Int(s.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces))
            }
            return nil
        }
        func boolValue(_ key: String) -> Bool? {
            for line in text.components(separatedBy: .newlines) {
                let s = line.trimmingCharacters(in: .whitespaces)
                guard s.hasPrefix(key + ":") else { continue }
                return s.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces) == "true"
            }
            return nil
        }

        if let v = intValue("features") { c.features.nMels = v }
        if let v = intValue("sample_rate") { c.features.sampleRate = v }
        if let v = intValue("n_fft") { c.features.nFFT = v }
        if let v = intValue("win_length") { c.features.winLength = v }
        if let v = intValue("hop_length") { c.features.hopLength = v }
        if let v = boolValue("center") { c.features.center = v }
        if let v = intValue("pred_hidden") { c.predHidden = v }
        if let v = intValue("pred_rnn_layers") { c.predLayers = v }

        // v4 lists its heads under "onnx_fc:" in the order the encoder returns them,
        // one per line or in brackets on the same line. Lines may end the Windows way.
        var inHeads = false
        for line in text.components(separatedBy: .newlines) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("onnx_fc:") {
                let rest = s.dropFirst("onnx_fc:".count).trimmingCharacters(in: CharacterSet(charactersIn: " []"))
                if rest.isEmpty { inHeads = true; continue }
                c.heads = rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                break
            }
            // Windows line ends leave an empty piece between the lines.
            guard inHeads, !s.isEmpty else { continue }
            guard s.hasPrefix("- ") else { break }
            c.heads.append(s.dropFirst(2).trimmingCharacters(in: .whitespaces))
        }
        return c
    }
}

/// A speech model the app can download and run.
struct SpeechModel: Equatable {
    let id: String          // the stored choice
    let name: String        // the prefix of its files
    let title: String
    let url: String
    let sha256: String      // of the tarball
    let megabytes: Int

    static let v4 = SpeechModel(
        id: "v4", name: "v4_rnnt", title: "GigaAM v4",
        url: "https://github.com/moznoazachem/giga-pisar-cli/releases/download/v1.1/gigaam-v4-onnx-int8.tar.gz",
        sha256: "dfbb74697a53c9d30d5f2ac840352e7876f7dfdaa8d556bc9472a978ccb1b165", megabytes: 164)
    static let v3 = SpeechModel(
        id: "v3", name: "v3_e2e_rnnt", title: "GigaAM v3",
        url: "https://github.com/moznoazachem/giga-pisar-cli/releases/download/v1.0/gigaam-v3-onnx-int8.tar.gz",
        sha256: "e5a75ab56ab6d3f3a70ab17dd1ce858fe8180597963839dc806014447483224c", megabytes: 204)
    /// By Telegram: the words show while the person speaks.
    static let tiny = SpeechModel(
        id: "tiny", name: "tinyasr", title: L("TinyASR от Telegram", "TinyASR by Telegram"),
        url: "https://github.com/moznoazachem/giga-pisar-cli/releases/download/tinyasr-1/tinyasr-en-ru-uk.tar.gz",
        sha256: "a0a2c25f35d85d44e64eabb96be6195a279be44c2d817b22635deed895410cfc", megabytes: 34)
    /// The TinyASR library is built for Apple Silicon only.
    #if arch(arm64)
    static let all = [v4, v3, tiny]
    #else
    static let all = [v4, v3]
    #endif

    /// The person's own pick; nil until they made one.
    static var chosen: SpeechModel? {
        get { all.first { $0.id == UserDefaults.standard.string(forKey: "speechModel") } }
        set { UserDefaults.standard.set(newValue?.id, forKey: "speechModel") }
    }
}

/// The chunks of a take recognized while it was still being recorded.
struct EarlyChunks {
    var texts: [String] = []
    var end = 0 // 16 kHz samples from the start of the take that the texts cover
    var maxChunk = Recognizer.maxChunk // seconds, for the whole take
}

final class Recognizer {
    /// The models the core can run, the preferred one first. v4 decodes RNN-T inside its
    /// own advance.onnx; v3 comes as decoder and joint and is decoded by the loop below.
    /// Nobody is moved to v4 behind their back: until a person picks it, v3 is used wherever
    /// it lies. A fresh install downloads v4 alone and so runs it.
    static var modelNames: [String] {
        switch SpeechModel.chosen {
        case .some(.tiny): return [SpeechModel.tiny.name, SpeechModel.v4.name, SpeechModel.v3.name]
        case .some(.v4): return [SpeechModel.v4.name, SpeechModel.v3.name]
        default: return [SpeechModel.v3.name, SpeechModel.v4.name]
        }
    }

    /// The files a model consists of: with one of them missing it is not there at all.
    private static func files(of name: String) -> [String] {
        if name == SpeechModel.tiny.name { return ["tinyasr_en-ru-uk.tzf", "tinyasr_vad.onnx"] }
        let parts = name.hasPrefix("v4")
            ? ["encoder.onnx", "advance.onnx", "e2e_tokenizer.model"]
            : ["encoder.onnx", "decoder.onnx", "joint.onnx", "tokenizer.model"]
        return ["\(name).yaml"] + parts.map { "\(name)_\($0)" }
    }

    static func isPresent(_ model: SpeechModel, in dir: String) -> Bool {
        files(of: model.name).allSatisfy { FileManager.default.fileExists(atPath: "\(dir)/\($0)") }
    }

    /// The models that lie in [dir] whole, the preferred one first.
    static func modelsPresent(in dir: String) -> [String] {
        modelNames.filter { name in
            files(of: name).allSatisfy { FileManager.default.fileExists(atPath: "\(dir)/\($0)") }
        }
    }

    /// The model that lies in [dir]; nil when there is none.
    static func modelName(in dir: String) -> String? { modelsPresent(in: dir).first }

    /// Loads the preferred model of [dir]; if it does not load (a damaged file), the other
    /// one, so that a broken new model never leaves a person without dictation.
    static func open(modelDir: String, threads: Int = 0) throws -> Recognizer {
        var failure: Error = OrtError.failed("в папке нет модели: \(modelDir)")
        for name in modelsPresent(in: modelDir) {
            do { return try Recognizer(modelDir: modelDir, name: name, threads: threads) } catch { failure = error }
        }
        throw failure
    }

    /// v4 makes up a word ("Okay.") out of near silence where v3 returned nothing, so a
    /// take whose loudest 100 ms stay under this is not recognized at all.
    static let silenceDb: Float = -40
    static let maxChunk = 24.0          // предел одного прохода модели — 25 секунд
    static let maxSymbolsPerFrame = 3   // столько букв максимум с одного кадра

    /// The model that can listen while the person speaks, when that is the one in use.
    let tiny: TinyAsr?
    private let encoder: OrtSession?
    private let decoder: OrtSession?
    private let joint: OrtSession?
    /// v4: the whole greedy RNN-T loop over the encoder's projections.
    private let advance: OrtSession?
    private let head: Int
    let modelName: String
    private let tokenizer: Tokenizer?
    private let features: Features
    private let cfg: ModelConfig
    let modelDir: String

    init(modelDir: String, name: String, threads: Int = 0) throws {
        self.modelDir = modelDir
        if name == SpeechModel.tiny.name {
            tiny = try TinyAsr(modelDir: modelDir)
            modelName = name
            cfg = ModelConfig()
            features = Features(cfg.features)
            tokenizer = nil
            encoder = nil
            decoder = nil
            joint = nil
            advance = nil
            head = 0
            return
        }
        tiny = nil

        // Настройки нужны только пока создаются сессии — дальше отпускаем.
        var o: OpaquePointer?
        try ortCheck(ortApi.pointee.CreateSessionOptions(&o))
        guard let options = o else { throw OrtError.failed("не создались настройки сессии") }
        defer { ortApi.pointee.ReleaseSessionOptions(options) }
        let n = threads > 0 ? threads : min(8, ProcessInfo.processInfo.activeProcessorCount)
        try ortCheck(ortApi.pointee.SetIntraOpNumThreads(options, Int32(n)))
        try ortCheck(ortApi.pointee.SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL))

        modelName = name
        cfg = ModelConfig.load("\(modelDir)/\(name).yaml")
        features = Features(cfg.features)

        encoder = try OrtSession(path: "\(modelDir)/\(name)_encoder.onnx", options: options)
        if let e2e = cfg.heads.firstIndex(of: "e2e") {
            // v4: the head with punctuation and capitals, and its own tokenizer.
            head = e2e
            advance = try OrtSession(path: "\(modelDir)/\(name)_advance.onnx", options: options)
            decoder = nil
            joint = nil
            tokenizer = try Tokenizer(path: "\(modelDir)/\(name)_e2e_tokenizer.model")
            return
        }
        head = 0
        advance = nil
        decoder = try OrtSession(path: "\(modelDir)/\(name)_decoder.onnx", options: options)
        joint = try OrtSession(path: "\(modelDir)/\(name)_joint.onnx", options: options)

        // Токенизатор ищем рядом с моделью: в yaml прописан путь с той машины,
        // где делали экспорт, и на любой другой он не существует.
        tokenizer = try Tokenizer(path: "\(modelDir)/\(name)_tokenizer.model")
    }

    /// Распознаёт готовый wav-файл: 16 кГц, моно, 16 бит — ровно такой пишет
    /// само приложение. Длинные записи режутся по паузам.
    func transcribe(wavPath: String) throws -> String {
        let (samples, rate) = try Audio.readWav(wavPath)
        return try transcribe(samples: samples, rate: rate)
    }

    /// Распознаёт запись любой длины: если не влезает в один проход модели,
    /// режется по паузам между фразами, а не посреди слова, и склеивается.
    /// What [early] already holds is not recognized again.
    func transcribe(samples: [Float], rate: Int, early: EarlyChunks = EarlyChunks()) throws -> String {
        // Модель обучена на 16 кГц. Другой частоте здесь взяться неоткуда —
        // приложение пишет именно так, — но если придёт, лучше сказать
        // об этом прямо, чем выдать бессмыслицу.
        guard rate == cfg.features.sampleRate else {
            throw OrtError.failed("нужен звук \(cfg.features.sampleRate) Гц, а пришёл \(rate)")
        }
        // It hears pauses itself, so a long take goes in whole.
        if let tiny { return Self.withoutDashes(try tiny.transcribe(samples: samples)) }
        if advance != nil, Self.loudness(samples, rate: rate) < Self.silenceDb { return "" }
        return Self.withoutDashes(try transcribeWhole(samples: samples, rate: rate, early: early))
    }

    /// Recognizes the next chunk of a recording that still goes on, if its end is settled.
    /// [tail] is the 16 kHz sound recorded after early.end.
    func transcribeNext(_ tail: [Float], into early: inout EarlyChunks) throws {
        guard let end = Audio.settledChunkEnd(tail, rate: cfg.features.sampleRate, maxChunk: early.maxChunk) else { return }
        early.texts.append(try transcribe(wave: Array(tail[..<end])))
        early.end += end
    }

    private static let dashAtStart = try! NSRegularExpression(pattern: #"^\s*[—–]\s*"#)
    private static let dashAtEnd = try! NSRegularExpression(pattern: #"\s*[—–]\s*$"#)
    private static let dashAfterMark = try! NSRegularExpression(pattern: #"(?<=[,.!?…:;])\s*[—–]\s*"#)
    private static let dashBetweenDigits = try! NSRegularExpression(pattern: #"(?<=\d)[—–](?=\d)"#)
    private static let dashElsewhere = try! NSRegularExpression(pattern: #"\s*[—–]\s*"#)

    /// v4 writes long dashes, v3 never did. A dash between words becomes a comma, a dash
    /// next to other punctuation or at an edge of the text just goes, "5—10" becomes "5-10".
    static func withoutDashes(_ text: String) -> String {
        guard text.contains("—") || text.contains("–") else { return text }
        var out = text
        for (regex, with) in [(dashBetweenDigits, "-"), (dashAtStart, ""), (dashAtEnd, ""),
                              (dashAfterMark, " "), (dashElsewhere, ", ")] {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                                 withTemplate: with)
        }
        return out
    }

    private func transcribeWhole(samples whole: [Float], rate: Int, early: EarlyChunks) throws -> String {
        let samples = early.end == 0 ? whole : Array(whole.dropFirst(early.end))
        let total = Double(samples.count) / Double(rate)
        if early.end == 0, total <= Audio.wholeLimit(early.maxChunk) {
            return try transcribe(wave: samples)
        }
        let bounds = Audio.chunkBounds(total: total,
                                       silences: Audio.silences(samples, rate: rate),
                                       maxChunk: early.maxChunk)
        var parts = early.texts
        for (a, b) in bounds {
            let from = min(samples.count, Int(a * Double(rate)))
            let to = min(samples.count, Int(b * Double(rate)))
            if to > from {
                parts.append(try transcribe(wave: Array(samples[from..<to])))
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The loudest 100 ms of a take, dB of full scale. The first 0.3 s are left out: the
    /// start sound from the speakers lands there and is louder than the room. A take
    /// too short to measure passes as loud.
    static func loudness(_ samples: [Float], rate: Int) -> Float {
        let window = rate / 10
        let from = min(samples.count, rate * 3 / 10)
        guard samples.count - from >= window / 2 else { return 0 }
        var peak: Float = 0
        var i = from
        while i < samples.count {
            let to = min(samples.count, i + window)
            var sum: Float = 0
            for j in i..<to { sum += samples[j] * samples[j] }
            peak = max(peak, (sum / Float(to - i)).squareRoot())
            i = to
        }
        return max(-100, 20 * log10(peak + 1e-10))
    }

    /// Распознаёт одну волну (не длиннее предела модели). 16 кГц, моно.
    func transcribe(wave: [Float]) throws -> String {
        guard let encoder, let tokenizer else { return "" }
        let (feats, frames) = features.compute(wave)
        guard frames > 0 else { return "" }

        let encOut = try encoder.run([
            Tensor(floats: feats, shape: [1, Int64(cfg.features.nMels), Int64(frames)]),
            Tensor(ints: [Int64(features.outLen(wave.count))], shape: [1]),
        ])

        if let advance {
            guard encOut.count >= 2 else { throw OrtError.failed("энкодер вернул \(encOut.count) выходов вместо двух") }
            // v4: lengths first, then the projections of both heads [heads, 1, frames, 320].
            // advance returns [steps, heads, 1]; a step with nothing to say is -1.
            let out = try advance.run([
                Tensor(floats: encOut[1].floats, shape: encOut[1].shape),
                Tensor(ints: encOut[0].ints, shape: encOut[0].shape),
            ])
            let tokens = out[0]
            guard tokens.shape.count == 3, !tokens.ints.isEmpty else { return "" }
            let steps = Int(tokens.shape[0]), heads = Int(tokens.shape[1]), batch = Int(tokens.shape[2])
            guard head < heads, tokens.ints.count == steps * heads * batch else {
                throw OrtError.failed("модель вернула токены неожиданной формы: \(tokens.shape)")
            }
            var ids: [Int] = []
            for step in 0..<steps {
                let id = tokens.ints[(step * heads + head) * batch]
                if id >= 0 { ids.append(Int(id)) }
            }
            return tokenizer.decode(ids)
        }

        let encoded = encOut[0].floats
        let encT = Int(encOut[0].shape[2])
        let encD = Int(encOut[0].shape[1])
        let encLen = min(Int(encOut[1].ints.first ?? Int64(encT)), encT)

        return tokenizer.decode(try greedyRNNT(encoded: encoded, encD: encD,
                                               encT: encT, encLen: encLen))
    }

    /// Жадное декодирование RNN-T для одной записи.
    private func greedyRNNT(encoded: [Float], encD: Int, encT: Int, encLen: Int) throws -> [Int] {
        guard let decoder, let joint, let tokenizer else { return [] }
        var hyp: [Int] = []
        let zeros = [Float](repeating: 0, count: cfg.predLayers * cfg.predHidden)
        var h = zeros, c = zeros
        var label = Int64(tokenizer.blankId)
        var started = false      // до первой буквы состояние декодера нулевое

        let stateShape: [Int64] = [Int64(cfg.predLayers), 1, Int64(cfg.predHidden)]

        // кадр энкодера: элемент (0, d, t) лежит по адресу d*encT + t
        var frame = [Float](repeating: 0, count: encD)

        for t in 0..<encLen {
            for d in 0..<encD { frame[d] = encoded[d * encT + t] }

            for _ in 0..<Self.maxSymbolsPerFrame {
                let decOut = try decoder.run([
                    Tensor(ints: [started ? label : Int64(tokenizer.blankId)], shape: [1, 1]),
                    Tensor(floats: started ? h : zeros, shape: stateShape),
                    Tensor(floats: started ? c : zeros, shape: stateShape),
                ])

                // dec приходит как [1,1,320], джойнту нужен [1,320,1] —
                // числа те же, меняется только объявленная форма
                let jointOut = try joint.run([
                    Tensor(floats: frame, shape: [1, Int64(encD), 1]),
                    Tensor(floats: decOut[0].floats, shape: [1, Int64(cfg.predHidden), 1]),
                ])

                let logits = jointOut[0].floats
                var best = 0
                var bestValue = -Float.greatestFiniteMagnitude
                for i in 0..<logits.count where logits[i] > bestValue {
                    bestValue = logits[i]; best = i
                }
                if best == tokenizer.blankId { break }

                hyp.append(best)
                label = Int64(best)
                h = decOut[1].floats
                c = decOut[2].floats
                started = true
            }
        }
        return hyp
    }
}
