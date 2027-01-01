// Гига Писарь — диктовка через GigaAM для macOS.
// Зажми правый ⌘ — говори — отпусти — текст вставится в активное окно.
// Распознавание идёт внутри самого приложения (Recognizer.swift): ни питона,
// ни ffmpeg, ни какого-либо сервера рядом не нужно.

import AVFoundation
import AppKit
import ServiceManagement
import SwiftUI

// Язык интерфейса берём у системы: русская система — русские надписи,
// любая другая — английские. Имя приложения (Giga Pisar) не переводится.
/// Язык интерфейса: «auto» — как у системы, «ru» / «en» — принудительно.
/// Многие держат мак на английском, а диктуют по-русски — им рычаг.
var uiIsRussian: Bool {
    switch UserDefaults.standard.string(forKey: "uiLang") ?? "auto" {
    case "ru": return true
    case "en": return false
    default: return (Locale.preferredLanguages.first ?? "en").hasPrefix("ru")
    }
}

/// Выбирает надпись по языку системы: L(<по-русски>, <по-английски>).
func L(_ ru: String, _ en: String) -> String { uiIsRussian ? ru : en }

// Где искать файлы модели. Сначала внутри самого приложения — так его можно
// отдать человеку одним куском; потом обычные места на диске.
func findModelDir() -> String? {
    var places: [String] = []
    if let res = Bundle.main.resourcePath { places.append(res + "/model") }
    places.append("\(NSHomeDirectory())/.giga/model")
    // The preferred model wins wherever it lies: a model inside the app must not hide the
    // one a person downloaded next to it.
    if let preferred = Recognizer.modelNames.first,
       let dir = places.first(where: { Recognizer.modelsPresent(in: $0).first == preferred }) {
        return dir
    }
    return places.first { Recognizer.modelName(in: $0) != nil }
}

/// The model dictation runs on now; nil when there is none on the disk.
func speechModelInUse() -> SpeechModel? {
    guard let dir = findModelDir(), let name = Recognizer.modelName(in: dir) else { return nil }
    return SpeechModel.all.first { $0.name == name }
}
/// What the app says about the new model, in the offer and in Settings.
enum SpeechModelText {
    static var offer: String {
        let size = SpeechModel.v4.megabytes
        return uiIsRussian
            ? "GigaAM v4 понимает английскую речь на уровне больших современных моделей и правильно пишет английские слова посреди русской речи. Русский тоже стал точнее, особенно сленг и рабочие термины. Скорость та же.\n\nСкачается \(size) МБ. Прежняя модель останется на диске: если новая не понравится, вернуться можно в настройках одним щелчком."
            : "GigaAM v4 understands English speech on par with large modern models and gets English words inside Russian speech right. Russian is more accurate too, slang and work terms most of all. The speed is the same.\n\nThe download is \(size) MB. The previous model stays on the disk: if you do not like the new one, switch back in Settings with one click."
    }
    /// Under the choice in Settings: about the model picked there.
    static func about(_ model: SpeechModel?) -> String {
        switch model {
        case .some(.tiny):
            return uiIsRussian
                ? "Модель от Telegram. Прикольно, что текст видно сразу, пока говоришь. Ошибается чаще, чем GigaAM v4, особенно в английских словах и рабочих терминах, и может немного подтормаживать. Когда важна точность, выбирай GigaAM v4."
                : "A model by Telegram. The fun part: you see the text right away, while you speak. It makes more mistakes than GigaAM v4, mostly in English words and work terms, and can lag a little. When accuracy matters, pick GigaAM v4."
        case .some(.v3):
            return uiIsRussian
                ? "Прежняя модель. Обычную русскую речь распознаёт хорошо, а в английских словах и рабочих терминах ошибается заметно чаще, чем v4. Текст появляется целиком, когда отпустишь клавишу."
                : "The previous model. Good with everyday Russian, but makes noticeably more mistakes in English words and work terms than v4. The whole text appears when you release the key."
        default:
            return uiIsRussian
                ? "Самая точная из моделей Писаря. Понимает английскую речь на уровне больших современных моделей и правильно пишет английские слова посреди русской речи. Текст появляется целиком, когда отпустишь клавишу."
                : "The most accurate model in Pisar. It understands English speech on par with large modern models and gets English words inside Russian speech right. The whole text appears when you release the key."
        }
    }
}

let APP_VERSION = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
/// Older versions kept the last recording here; it is deleted at launch and never written again.
let WAV_PATH = NSTemporaryDirectory() + "giga_rec.wav"
let MIN_SECONDS = 0.4

// Клавиши-рации на выбор (модификаторы: у них события flagsChanged)
struct Hotkey {
    let id: String
    let title: String
    let keycode: UInt16
    let flag: NSEvent.ModifierFlags
    /// A regular key with modifiers, like ⌃⌥Space (#43). Only the custom one has them.
    var modifiers: NSEvent.ModifierFlags = []
    var isCustom: Bool { id == "custom" }
}

// Вычисляется при каждом обращении: названия следуют за языком меню.
var HOTKEYS: [Hotkey] { [
    Hotkey(id: "rcmd", title: L("Правый ⌘", "Right ⌘"), keycode: 54, flag: .command),
    Hotkey(id: "ropt", title: L("Правый ⌥", "Right ⌥"), keycode: 61, flag: .option),
    Hotkey(id: "rctrl", title: L("Правый ⌃", "Right ⌃"), keycode: 62, flag: .control),
    Hotkey(id: "fn", title: "Fn (🌐)", keycode: 63, flag: .function),
] }

/// The key name inside a sentence: "right ⌘", not "Right ⌘".
func hotkeyInText() -> String {
    let t = currentHotkey().title
    return t.prefix(1).lowercased() + t.dropFirst()
}

/// The combination recorded in Settings (#43), nil until one is recorded.
func customHotkey() -> Hotkey? {
    let d = UserDefaults.standard
    guard let code = d.object(forKey: "customKeyCode") as? Int,
          let name = d.string(forKey: "customKeyName"), !name.isEmpty else { return nil }
    let modifiers = NSEvent.ModifierFlags(rawValue: UInt(d.integer(forKey: "customKeyFlags")))
    return Hotkey(id: "custom", title: name, keycode: UInt16(code), flag: [], modifiers: modifiers)
}

/// The key in use. "custom" without a recorded combination falls back to right ⌘.
func currentHotkey() -> Hotkey {
    let id = UserDefaults.standard.string(forKey: "hotkey") ?? "rcmd"
    if id == "custom", let custom = customHotkey() { return custom }
    return HOTKEYS.first { $0.id == id } ?? HOTKEYS[0]
}

// MARK: - Иконки (рисуем векторно, template → ЧБ под тему строки меню)

/// Столбики в строке меню. Цвет не задан — шаблонная иконка покоя,
/// чёрно-белая под тему строки меню. Задан — состояние: красный «пишу»,
/// синий «думаю», те же цвета, что у плашки возле курсора.
func barsImage(_ heights: [CGFloat], color: NSColor? = nil, badge: Bool = false) -> NSImage {
    let img = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
        // С красной точкой значок уже не шаблонный, и macOS его не
        // перекрашивает: столбики красим сами цветом текста строки меню,
        // он сам становится чёрным или белым под её тему.
        (color ?? (badge ? NSColor.labelColor : NSColor.black)).setFill()
        for (i, h) in heights.enumerated() {
            let r = NSRect(x: 1 + CGFloat(i) * 4.2, y: 9 - h / 2, width: 2.8, height: h)
            NSBezierPath(roundedRect: r, xRadius: 1.3, yRadius: 1.3).fill()
        }
        // Точка «вышло обновление» в правом нижнем углу. Сначала вырезаем
        // под ней просвет — вместе со столбиками, что под неё попали, —
        // и только потом рисуем саму точку: так она читается на любой
        // строке меню, не сливаясь со столбиками.
        if badge {
            let c = NSPoint(x: 18.6, y: 3.2)
            let dot: CGFloat = 2.7, gap: CGFloat = 1.4
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: c.x - dot - gap, y: c.y - dot - gap,
                                        width: (dot + gap) * 2, height: (dot + gap) * 2)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            // Красная, чтобы бросалась в глаза: окно о новой версии больше
            // не выскакивает, и кроме точки о ней ничто не напомнит.
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: c.x - dot, y: c.y - dot,
                                        width: dot * 2, height: dot * 2)).fill()
        }
        return true
    }
    img.isTemplate = (color == nil && !badge)
    return img
}

/// Красный — идёт запись, синий — Писарь думает. Те же два цвета
/// у столбиков в плашке возле курсора: строка меню и плашка всегда
/// говорят об одном и том же.
let recColor = NSColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1)
let busyColor = NSColor.systemBlue

/// Доля высоты у столбиков, пока идёт распознавание, — ровный ряд.
/// Такой же ряд в это время стоит и в плашке.
let BUSY_BAR: CGFloat = 0.35

// MARK: - Приложение

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
    var statusItem: NSStatusItem!
    let mic = Mic()
    var recStart: Date?
    var rightCmdDown = false
    let recordingStart = RecordingStart()

    // Hands-free recording (#13, #20, #32): double-tap the dictation key.
    // A single press stops, Esc cancels. Space while holding was tried and
    // dropped: with right ⌘ it opens Spotlight before any tap sees it.
    var locked = false
    private var lockedAt: Date?
    private var pressAt: Date?
    private var lastTapUp: Date?
    private var swallowRelease = false
    private var handsFreeTimer: Timer?
    private var keyTap: CFMachPort?
    static let doubleTapWindow: TimeInterval = 0.35
    static let tapMax: TimeInterval = 0.3
    static let handsFreeLimit: TimeInterval = 600
    var cancelled = false
    var animTimer: Timer?

    /// Окно с разрешениями (первый запуск и пункт меню).
    /// Окно знакомства: показывается один раз, при первом запуске.
    let setup = SetupWindow()
    /// Пока оно на экране, про отсутствие модели не ворчим и отдельное
    /// окно с полоской не поднимаем — всё видно прямо в нём.
    var setupRunning = false
    private var setupPoll: Timer?

    /// Модель. Грузится в фоне при запуске и заново после выгрузки;
    /// recognizer трогаем только из recognizerQueue.
    var recognizer: Recognizer?
    let recognizerQueue = DispatchQueue(label: "ru.panda.giga.recognizer")
    private var modelUnload: DispatchWorkItem? // recognizerQueue only
    private var memoryPressure: DispatchSourceMemoryPressure?
    private let dictionary = DictionaryStore() // recognizerQueue only
    private var pendingOperations = 0 // main queue; includes older takes and Brain

    /// Приглушили ли мы звук сами — тогда нам его и возвращать.
    private var soundHushed = false

    /// Плашка с волной у места набора (выключается в меню).
    let wave = WavePanel.shared
    var waveEnabled: Bool { UserDefaults.standard.object(forKey: "wavePanel") as? Bool ?? true }

    /// Номер свежей версии с зеркал, если она новее нашей, и её ссылки.
    var updateAvailable: String?
    let updateWindow = UpdateWindow()
    let modelWindow = UpdateWindow()    // загрузка модели распознавания
    weak var updMenuItem: NSMenuItem?   // «Качаю версию…» с живыми процентами
    var updateDownloads: [URL] = []
    var updateNotes: [String] = []      // «что нового» в свежей версии, из манифеста

    /// Последняя удачная диктовка — страховка на случай «курсор был не в поле».
    var lastText: String?
    private var recoveredTakes: [Int: [String]] = [:] // memory only; never logged
    /// When each take was recognized and what the mic heard (16 kHz mono),
    /// for the opt-in History page. Independent of the recovery buffer; memory only.
    private var historyTakes: [Int: [String]] = [:]
    private var takeDates: [Int: Date] = [:]
    private var takeAudio: [Int: [Int16]] = [:]
    private func saveDictation(_ text: String, take current: Int, audio: [Float]? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var versions = recoveredTakes[current] ?? []
        if !versions.contains(text) { versions.append(text) }
        // Keep the raw text even after many Brain transformations.
        if versions.count > 10 { versions.remove(at: 1) }
        recoveredTakes[current] = versions
        // With "remember" off only the latest take stays, for Copy Last Dictation.
        let keep = rememberDictations ? 20 : 1
        for key in recoveredTakes.keys.sorted().dropLast(keep) { recoveredTakes.removeValue(forKey: key) }
        if historyEnabled {
            var historyVersions = historyTakes[current] ?? []
            if !historyVersions.contains(text) { historyVersions.append(text) }
            if historyVersions.count > 10 { historyVersions.remove(at: 1) }
            historyTakes[current] = historyVersions
            if takeDates[current] == nil { takeDates[current] = Date() }
            if historyAudioEnabled, let audio {
                takeAudio[current] = audio.map { Int16(max(-1, min(1, $0)) * 32767) }
            }
            for key in historyTakes.keys.sorted().dropLast(20) { historyTakes.removeValue(forKey: key) }
            trimTakeExtras()
        }
        copyLastItem?.isEnabled = true
        refreshRecoveryWindow()
    }

    private func trimTakeExtras() {
        takeDates = takeDates.filter { historyTakes[$0.key] != nil }
        takeAudio = takeAudio.filter { historyTakes[$0.key] != nil }
    }

    /// Independent from upstream's Recent Dictations / Copy Last recovery buffer.
    var historyEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "historyEnabled") }
        set {
            UserDefaults.standard.set(newValue, forKey: "historyEnabled")
            if !newValue { historyTakes = [:]; trimTakeExtras() }
        }
    }

    var historyAudioEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "historyAudioEnabled") }
        set {
            UserDefaults.standard.set(newValue, forKey: "historyAudioEnabled")
            if !newValue { takeAudio = [:] }
        }
    }

    struct DictationRecord: Identifiable {
        let take: Int
        let date: Date
        let versions: [String]
        let seconds: Double?   // nil: no audio kept for this take
        var id: Int { take }
    }

    /// Takes for the History page, newest first.
    var dictationHistory: [DictationRecord] {
        historyTakes.keys.sorted().reversed().map { take in
            DictationRecord(take: take, date: takeDates[take] ?? Date(), versions: historyTakes[take] ?? [],
                            seconds: takeAudio[take].map { Double($0.count) / 16000 })
        }
    }

    /// The take's audio as a WAV file in memory, for AVAudioPlayer.
    func dictationAudio(take: Int) -> Data? {
        guard let pcm = takeAudio[take] else { return nil }
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(pcm.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16))
        put(UInt16(1)); put(UInt16(1)); put(UInt32(16000)); put(UInt32(32000)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(bytes)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    /// History's "Improve": the take's latest text through the Brain, as if it
    /// ended with "Писарь, исправь". The result becomes the take's newest version.
    func improveDictation(take current: Int, done: @escaping () -> Void) {
        guard let text = historyTakes[current]?.last, Brain.shared.ready else { done(); return }
        Brain.shared.transform(text, command: "исправь") { out in
            DispatchQueue.main.async {
                if let out, self.historyTakes[current] != nil { self.saveDictation(out, take: current) }
                done()
            }
        }
    }

    /// Requests from pisar-cli (CommandSocket): the latest dictation, the Brain, hands-free recording.
    private func handleCommand(_ request: String, reply: @escaping (Bool, String) -> Void) {
        let latest = recoveredTakes.keys.max()
        let noDictations = L("диктовок пока нет", "no dictations yet")
        switch request {
        case "last":
            guard let latest, let text = recoveredTakes[latest]?.last else { return reply(false, noDictations) }
            reply(true, text)
        case "improve":
            guard let latest else { return reply(false, noDictations) }
            guard Brain.shared.ready else { return reply(false, L("мозг не включён", "the Brain is off")) }
            // The recovery buffer, not History: History is opt-in and may be off.
            guard let text = recoveredTakes[latest]?.last else { return reply(false, noDictations) }
            // One at a time: a script in a loop must not pile requests onto the Brain.
            guard !commandImproving else { return reply(false, L("мозг ещё правит прошлую диктовку", "the Brain is still editing the previous dictation")) }
            commandImproving = true
            Brain.shared.transform(text, command: "исправь") { out in
                DispatchQueue.main.async {
                    self.commandImproving = false
                    guard let out else { return reply(false, Brain.shared.failureText(L("Мозг не ответил", "The Brain did not answer"))) }
                    // Erased meanwhile: it must not come back.
                    guard self.recoveredTakes[latest] != nil else { return reply(false, L("диктовка стёрта", "the dictation was erased")) }
                    self.saveDictation(out, take: latest)
                    reply(true, out)
                }
            }
        case "record start":
            startFromCommandLine(reply)
        case "record stop", "record cancel":
            guard locked || mic.isRecording else { return reply(false, L("запись не идёт", "not recording")) }
            stopRecording(abort: request == "record cancel")
            reply(true, "")
        case "record toggle":
            if locked || mic.isRecording { stopRecording(abort: false); reply(true, "") } else { startFromCommandLine(reply) }
        default:
            reply(false, L("неизвестный запрос «\(request)»", "unknown request “\(request)”"))
        }
    }

    /// From the command line there is no key to hold: the recording always goes hands-free.
    /// Nothing is locked until it is certain the recording will start, and the answer says why not.
    private func startFromCommandLine(_ reply: @escaping (Bool, String) -> Void) {
        if locked { return reply(true, "") }
        // Held by the key right now: it simply goes on by itself, as after a double press.
        if mic.isRecording { lockRecording(); return reply(true, "") }
        // Nobody would see the sign on the screen: no listening to a room behind a locked Mac.
        guard !screenLockedOrAsleep() else {
            return reply(false, L("экран заблокирован или погашен: запись из командной строки не начинается",
                                  "the screen is locked or off: no recording from the command line"))
        }
        guard findModelDir() != nil else {
            return reply(false, L("нет модели распознавания: откройте Гига Писарь и скачайте её",
                                  "no speech model: open Giga Pisar and download it"))
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return reply(false, L("Гига Писарю не разрешён микрофон: откройте его настройки, «Доступы»",
                                  "Giga Pisar has no microphone access: open its Settings, Permissions"))
        }
        commandRecording = true
        lockRecording()
        startRecording()
        reply(true, "")
    }

    /// A recording started by pisar-cli is under way: the pill shows it the whole time.
    private var commandRecording = false
    private var commandImproving = false

    static let commandLineKey = "commandLineControl"

    /// "Control from the command line" in Settings. Off unless the person turned it on.
    var commandLineControl: Bool { UserDefaults.standard.bool(forKey: Self.commandLineKey) }

    /// The switch in Settings. Turning it on asks first: with it any program run by the person
    /// can record through Pisar's microphone permission.
    func askCommandLineControl(_ on: Bool) {
        if on {
            let a = NSAlert()
            a.alertStyle = .warning
            a.icon = NSImage(named: NSImage.cautionName)
            a.messageText = L("Разрешить управление из командной строки?", "Allow control from the command line?")
            a.informativeText = L("Любая программа на вашем маке сможет включить запись и прочитать распознанный текст без отдельного разрешения на микрофон.",
                                  "Any program on your Mac will be able to start a recording and read the recognized text without a microphone permission of its own.")
            // "Cancel" comes first, so Return turns nothing on.
            a.addButton(withTitle: L("Отмена", "Cancel"))
            a.addButton(withTitle: L("Разрешить", "Allow"))
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertSecondButtonReturn else { return }
        }
        UserDefaults.standard.set(on, forKey: Self.commandLineKey)
        applyCommandLineControl()
    }

    /// The socket exists only while the setting is on.
    private func applyCommandLineControl() {
        guard commandLineControl else { return CommandSocket.stop() }
        CommandSocket.serve { [weak self] request, reply in
            guard let self else { return reply(false, "") }
            self.handleCommand(request, reply: reply)
        }
    }

    private func screenLockedOrAsleep() -> Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// The screen locked or went dark during a recording from the command line: it is thrown away.
    private func watchScreenForCommandRecording() {
        let drop: (Notification) -> Void = { [weak self] _ in
            guard let self, self.commandRecording else { return }
            NSLog("Гига Писарь: screen locked or asleep, command-line recording canceled")
            self.stopRecording(abort: true)
        }
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"),
                                                            object: nil, queue: .main, using: drop)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification,
                                                          object: nil, queue: .main, using: drop)
    }

    @objc func openGeneralSettings() { settings.show(tab: .general) }

    func copyDictation(_ text: String) { copyToClipboard(text) }

    /// Keep the last 20 dictations in memory (never on disk). On by default.
    var rememberDictations: Bool {
        get { UserDefaults.standard.object(forKey: "rememberDictations") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "rememberDictations") }
    }

    var recentDictationCount: Int { recoveredTakes.count }

    @objc func toggleRememberDictations() {
        rememberDictations.toggle()
        if !rememberDictations, let latest = recoveredTakes.keys.max() {
            recoveredTakes = recoveredTakes.filter { $0.key == latest }
        }
        refreshRecoveryWindow()
        settingsChanged()
    }

    /// Forget every dictation at once, the latest one too.
    @objc func clearDictations() {
        recoveredTakes = [:]
        historyTakes = [:]
        trimTakeExtras()
        lastText = nil
        copyLastItem?.isEnabled = false
        refreshRecoveryWindow()
        settingsChanged()
        Toast.shared.show(L("Диктовки стёрты", "Dictations erased"), seconds: 2)
    }
    private var recoveryWindow: NSWindow?
    private let clipboard = DictationClipboard.shared
    private var take: Int { recordingStart.take }
    private final class TakeContext {
        var target: pid_t = 0
        var focus: AXUIElement?
        var selection: String?
        var pending = false
        var failed = false
        var ready: (() -> Void)?
        var recognizing = false
        var live: LiveTake?       // recognizerQueue only
        /// The words going right into the field. Main queue only.
        enum Typing { case undecided, deciding, on(LiveTyping), off }
        var typing = Typing.undecided
        var draft = (settled: "", tentative: "")
        var secret = false        // a password field: its words are never shown
        var nextLook = Date.distantPast
        var stuck = false         // the draft stays as it is, the newer words go by the wave
        var typed: LiveTyping? { if case .on(let t) = typing { return t }; return nil }
        var early = EarlyChunks() // recognizerQueue only
    }
    private var context = TakeContext()
    private var recordingContext: TakeContext?
    private var takeTarget: pid_t { context.target }
    private var takeFocus: AXUIElement? { context.focus }
    private weak var copyLastItem: NSMenuItem?

    /// The final text of the latest take, as it was pasted (#13).
    @objc func copyLastDictation() {
        guard let key = recoveredTakes.keys.max(), let text = recoveredTakes[key]?.last else { return }
        copyToClipboard(text)
    }

    private func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        Toast.shared.show(L("Скопировано: \(text.count) знаков", "Copied: \(text.count) characters"), seconds: 2)
    }

    private func refreshRecoveryWindow() {
        ((recoveryWindow?.contentView as? NSScrollView)?.documentView as? NSTextView)?.string =
            recoveredTakes.keys.sorted().reversed().flatMap { recoveredTakes[$0] ?? [] }.joined(separator: "\n\n———\n\n")
    }

    /// Right-click on a selected word in recent dictations: put it in the dictionary.
    func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        let picked = (view.string as NSString).substring(with: view.selectedRange())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !picked.isEmpty, picked.count <= 200, !picked.contains("\n") else { return menu }
        let item = NSMenuItem(title: L("Добавить в словарь…", "Add to Dictionary…"),
                              action: #selector(addSelectionToDictionary(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = picked
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        return menu
    }

    @objc func addSelectionToDictionary(_ sender: NSMenuItem) {
        guard let picked = sender.representedObject as? String else { return }
        settings.addToDictionary(picked)
    }

    @objc func showLastDictation() {
        if recoveryWindow == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300),
                                  styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = L("Последние диктовки", "Recent dictations")
            window.isReleasedWhenClosed = false
            window.delegate = self
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = window.contentView!.bounds
            scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true
            let text = scroll.documentView as! NSTextView
            text.isEditable = false; text.isSelectable = true
            text.delegate = self
            text.autoresizingMask = [.width]; text.isVerticallyResizable = true
            window.contentView = scroll
            recoveryWindow = window; window.center()
        }
        refreshRecoveryWindow()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        recoveryWindow?.makeKeyAndOrderFront(nil)
    }
    func windowDidBecomeKey(_ notification: Notification) {
        if notification.object as? NSWindow === recoveryWindow { NSApp.setActivationPolicy(.regular) }
    }
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === recoveryWindow,
           !NSApp.windows.contains(where: { $0 !== recoveryWindow && $0.isVisible && $0.canBecomeKey }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
    /// Текст, который был выделен в момент нажатия рации. Если он есть и
    /// мозг включён, речь считается командой над ним, а не диктовкой.
    var selectionAtStart: String? { get { context.selection } set { context.selection = newValue } }
    private var selectionPending: Bool { context.pending }
    private var selectionFailed: Bool { context.failed }
    private var selectionReady: (() -> Void)? { get { context.ready } set { context.ready = newValue } }
    /// Пока мы сами жмём клавиши (⌘C за пользователя), монитор keyDown
    /// не должен принимать их за «шорткат, отменяем запись».
    var syntheticKeyUntil = Date.distantPast
    /// Шторка «Поделиться» живёт, пока открыта: иначе её отпустит ARC.
    var sharePicker: NSSharingServicePicker?



    func applicationWillTerminate(_ n: Notification) {
        Brain.shared.stopServer()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.removeItem(atPath: WAV_PATH)
        installEditMenu()
        mic.onDevicesChange = { [weak self] in self?.settings.refresh() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setState(.idle)
        offerMoveToApplications()
        enableLoginByDefault()
        // после самообновления — подтвердить словами, что всё получилось
        let prevRun = UserDefaults.standard.string(forKey: "lastRunVersion")
        UserDefaults.standard.set(APP_VERSION, forKey: "lastRunVersion")
        if let prevRun, prevRun != APP_VERSION {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                Toast.shared.show(L("Гига Писарь обновился до \(APP_VERSION)",
                                    "Giga Pisar updated to \(APP_VERSION)"))
            }
        }
        if prevRun != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.offerNewSpeechModel() }
        }
        // В 2.3 волна из-за гонки записывала СВОЁ ЖЕ появление как
        // перетаскивание и намертво прирастала к месту первого показа.
        // Сохранённое место у всех ложное — забываем его один раз.
        if !UserDefaults.standard.bool(forKey: "wavePinBugFixed2") {
            UserDefaults.standard.set(true, forKey: "wavePinBugFixed2")
            WavePanel.pinned = nil
        }
        var brainWasDownloading = false
        Brain.shared.onChange = { [weak self] in
            guard let self else { return }
            let downloading = Brain.shared.downloadingId != nil
            if brainWasDownloading, !downloading, Brain.shared.chosenModel.map(Brain.shared.downloaded) == true,
               !UserDefaults.standard.bool(forKey: "brainHelpShown") {
                UserDefaults.standard.set(true, forKey: "brainHelpShown")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.showBrainHelp() }
            }
            brainWasDownloading = downloading
            if let id = Brain.shared.downloadingId,
               let m = BRAIN_MODELS.first(where: { $0.id == id }),
               let item = self.dlMenuItem {
                item.attributedTitle = self.menuAttrTitle(L("Мозг", "Brain"),
                    sub: L("качаю \(m.name), \(Brain.shared.downloadPercent)%", "downloading \(m.name), \(Brain.shared.downloadPercent)%"))
                self.settings.updateDownload()
            } else {
                self.settingsChanged()
            }
        }
        buildMenu()
        loadModel()
        watchMemoryPressure()
        startKeyMonitors()
        applyCommandLineControl()
        watchScreenForCommandRecording()
        if CommandLine.arguments.contains("--setup") || needsSetup() {
            setupRunning = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.startSetup()
            }
        } else if !missingAccess.isEmpty {
            // Доступ отобрали уже после знакомства — показываем то же
            // окно, но только шаг с тем доступом, которого не хватает.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                // С крестиком: человек волен отложить и выдать доступ позже.
                self.startSetup(steps: self.missingAccess, closable: true)
            }
        }
        // Переехали в Программы ради обновления — не ждём 15 секунд, обновляемся
        if UserDefaults.standard.bool(forKey: "updateAfterMove") {
            UserDefaults.standard.removeObject(forKey: "updateAfterMove")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.checkUpdates(silent: false, autoInstall: true)
            }
        }
        // обновления: раз при запуске (чуть погодя) и дальше каждые 6 часов
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.checkUpdates(silent: true)
        }
        Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.checkUpdates(silent: true)
        }
    }

    enum State { case idle, rec, busy }
    var state: State = .idle

    func setState(_ s: State) {
        // An older transcription finishing must not hide a newer recording.
        if mic.isRecording && s != .rec { return }
        state = s
        animTimer?.invalidate()
        animTimer = nil
        switch s {
        case .idle:
            statusItem.button?.image = barsImage([5, 9, 13, 9, 5], badge: updateAvailable != nil)
            wave.hide()
        case .rec:
            // Столбики показывают настоящую громкость с микрофона: молчишь —
            // лежат, говоришь — пляшут. Волну у курсора и иконку в строке меню
            // кормит один таймер одними и теми же числами, поэтому они всегда
            // об одном и том же звуке.
            statusItem.button?.image = barsImage([3, 3, 3, 3, 3], color: recColor, badge: updateAvailable != nil)
            var tick = 0
            // 60 кадров в секунду: микрофон приносит громкость раз в ~85 мс,
            // промежуточные кадры доводят столбики до неё плавно. На 20
            // кадрах движение читалось рывками — «низкий fps».
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.wave.tick(level: CGFloat(self.mic.level))
                tick += 1
                // Иконке в строке меню хватает и 20 кадров: она размером
                // с ноготь, а каждый кадр там — новая картинка.
                // столбики 0…1 → высоты иконки: 3 пункта в тишине, 14 на голосе
                if tick % 3 == 0 {
                    self.statusItem.button?.image = barsImage(self.wave.bars.map { 3 + 11 * $0 },
                                                              color: recColor,
                                                              badge: self.updateAvailable != nil)
                }
                // окно с кареткой могли передвинуть прямо во время диктовки —
                // раз в полсекунды спрашиваем место заново и едем за ним
                if tick % 30 == 0, self.waveEnabled, WavePanel.place == .cursor {
                    self.wave.follow(typingAnchorIfKnown())
                }
            }
            // В общих режимах: иначе открытое меню или перетаскивание
            // плашки останавливает волну до конца жеста.
            RunLoop.main.add(t, forMode: .common)
            animTimer = t
        case .busy:
            wave.busy() // плашка на месте, столбики синие: «услышал, распознаю»
            // Иконка говорит ровно то же и тем же цветом: раньше тут бежали
            // точки, и строка меню с плашкой рассказывали разными словами
            // об одном состоянии.
            statusItem.button?.image = barsImage(
                [CGFloat](repeating: 3 + 11 * BUSY_BAR, count: 5), color: busyColor,
                badge: updateAvailable != nil)
        }
    }

    /// Значок для пункта меню: сперва системный символ, а если такого нет —
    /// свой из каталога ассетов (`icon/Assets.xcassets`, build.sh собирает
    /// его в Assets.car). Свои экспортированы из SF Symbols и ведут себя
    /// как системные: шаблонные, тех же весов, с тем же оптическим размером.
    func menuIcon(_ name: String) -> NSImage? {
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(named: name)
        return img?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
    }

    /// Компактный пункт меню: иконка, короткое название и, если надо,
    /// пояснение мелким серым текстом второй строкой.
    func mkItem(_ title: String, sub: String? = nil, icon: String? = nil,
                action: Selector? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        if let icon, let img = menuIcon(icon) {
            img.isTemplate = true
            it.image = img
            // С macOS 27 AppKit сам решает, показывать ли значок пункта,
            // и обычно прячет. Говорим прямо: показывать.
            // Есть только в SDK macOS 27 (Xcode 27); старый SDK этого свойства не знает.
            #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                it.preferredImageVisibility = .visible
            }
            #endif
        }
        // все пункты через attributedTitle: так шрифт мельче системного
        it.attributedTitle = menuAttrTitle(title, sub: sub)
        return it
    }

    func menuAttrTitle(_ title: String, sub: String?) -> NSAttributedString {
        let t = NSMutableAttributedString(
            string: title,
            attributes: [.font: NSFont.menuFont(ofSize: 12),
                         .foregroundColor: NSColor.labelColor])
        if let sub {
            t.append(NSAttributedString(
                string: "\n" + sub,
                attributes: [.font: NSFont.menuFont(ofSize: 10),
                             .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return t
    }

    /// Заголовок раздела — своя отрисовка: обычный отключённый пункт мак
    /// рисует полупрозрачным, как «сломанную опцию», а свой вью не трогает.
    func mkHeader(_ title: String, sub: String? = nil) -> NSMenuItem {
        let it = NSMenuItem()
        it.isEnabled = false
        let w: CGFloat = 250
        let t = NSTextField(labelWithString: title)
        t.font = .boldSystemFont(ofSize: 12)
        t.textColor = .labelColor
        t.sizeToFit()
        let v = NSView()
        var h: CGFloat
        if let sub {
            let sv = NSTextField(labelWithString: sub)
            sv.font = .menuFont(ofSize: 10)
            sv.textColor = .secondaryLabelColor
            sv.sizeToFit()
            sv.setFrameOrigin(NSPoint(x: 14, y: 3))
            v.addSubview(sv)
            t.setFrameOrigin(NSPoint(x: 14, y: 4 + sv.frame.height))
            h = t.frame.height + sv.frame.height + 9
        } else {
            t.setFrameOrigin(NSPoint(x: 14, y: 4))
            h = t.frame.height + 8
        }
        v.frame = NSRect(x: 0, y: 0, width: w, height: h)
        v.addSubview(t)
        it.view = v
        return it
    }

    /// Строка «качаю N%» в меню: открытое меню целиком не перестроить,
    /// а заголовок существующего пункта оно перерисовывает вживую.
    weak var dlMenuItem: NSMenuItem?

    func buildMenu() {
        dlMenuItem = nil
        let menu = NSMenu()
        // включённостью пунктов управляем сами: серые должны быть серыми,
        // даже если у них есть подменю
        menu.autoenablesItems = false
        // Same look as the rest of the menu: icon, title and a grey line of what it does.
        // The full list of recent dictations lives in Settings → Dictation.
        let copyLast = mkItem(L("Скопировать последнюю диктовку", "Copy Last Dictation"),
                              sub: L("последний текст в буфер обмена", "the latest text to the clipboard"),
                              icon: "doc.on.doc", action: #selector(copyLastDictation))
        copyLast.isEnabled = !recoveredTakes.isEmpty
        copyLastItem = copyLast

        menu.addItem(mkHeader(L("Гига Писарь \(APP_VERSION)", "Giga Pisar \(APP_VERSION)"),
                              sub: L("зажми \(hotkeyInText()) и говори",
                                     "hold \(hotkeyInText()) and speak")))
        menu.addItem(copyLast)
        menu.addItem(NSMenuItem.separator())

        // Only quick switches, each with one grey line saying what it is; everything else is in Settings.
        let b = Brain.shared
        let brainSub: String
        if let id = b.downloadingId, let m = BRAIN_MODELS.first(where: { $0.id == id }) {
            brainSub = L("качаю \(m.name), \(b.downloadPercent)%", "downloading \(m.name), \(b.downloadPercent)%")
        } else if b.chosenId != nil, !b.ready {
            brainSub = L("не настроен, нажми, чтобы настроить", "not set up, click to set it up")
        } else if b.usesServer {
            brainSub = L("правит по команде «Писарь, …» · в облаке", "edits on “Pisar, …” · in the cloud")
        } else if let m = b.chosenModel {
            brainSub = L("правит по команде «Писарь, …» · \(m.name)", "edits on “Pisar, …” · \(m.name)")
        } else {
            brainSub = L("нейросеть правит текст по команде «Писарь, …»", "an AI model edits text on “Pisar, …”")
        }
        let brainItem = mkItem(L("Мозг", "Brain"), sub: brainSub, icon: "brain", action: #selector(toggleBrain))
        brainItem.state = b.chosenId != nil ? .on : .off
        if b.downloadingId != nil { dlMenuItem = brainItem }
        menu.addItem(brainItem)

        let fly = mkItem(L("Править на лету", "Edit on the Fly"),
                         sub: L("причёсывает каждую диктовку сама", "tidies every take by itself"),
                         icon: "text.badge.checkmark", action: #selector(toggleEveryTake))
        fly.state = b.everyTake ? .on : .off
        fly.isEnabled = b.ready
        menu.addItem(fly)

        let editSel = mkItem(L("Править выделенный текст", "Edit Selected Text"),
                             sub: L("выдели, зажми \(hotkeyInText()) и скажи, что сделать",
                                    "select, hold \(hotkeyInText()), say what to do"),
                             icon: "character.cursor.ibeam", action: #selector(toggleEditSelection))
        editSel.state = b.onSelection ? .on : .off
        editSel.isEnabled = b.ready
        menu.addItem(editSel)
        menu.addItem(NSMenuItem.separator())

        if SelfUpdate.inProgress, let upd = SelfUpdate.version {
            let item = mkItem(L("Качаю версию \(upd)…", "Downloading version \(upd)…"),
                              sub: L("нажми, чтобы посмотреть ход дела", "click to see progress"),
                              icon: "arrow.down.circle", action: #selector(startSelfUpdate))
            menu.addItem(item)
            updMenuItem = item
        } else if let upd = updateAvailable {
            let item = mkItem(L("Доступна версия \(upd), обновить", "Version \(upd) Available, Update"),
                              icon: "arrow.down.circle", action: #selector(offerUpdate))
            // The same red dot as on the menu bar icon: this row is what it is about.
            if let title = item.attributedTitle.map(NSMutableAttributedString.init(attributedString:)) {
                title.append(NSAttributedString(string: "  ●", attributes: [
                    .font: NSFont.menuFont(ofSize: 9), .baselineOffset: 1, .foregroundColor: NSColor.systemRed]))
                item.attributedTitle = title
            }
            menu.addItem(item)
        }
        if commandLineControl {
            // Seen every time the menu opens: whoever turned it on and forgot is reminded.
            let item = mkItem(L("Управление из командной строки включено", "Control from the Command Line Is On"),
                              sub: L("любая программа может включить запись · нажми, чтобы открыть настройки",
                                     "any program can start a recording · click to open Settings"),
                              icon: "exclamationmark.triangle.fill", action: #selector(openGeneralSettings))
            let yellow = NSImage.SymbolConfiguration(paletteColors: [.systemYellow])
            if let image = item.image?.withSymbolConfiguration(yellow) {
                image.isTemplate = false
                item.image = image
            }
            menu.addItem(item)
        }
        let prefs = mkItem(L("Настройки…", "Settings…"), sub: L("клавиша, звук, облако и всё остальное", "key, sound, cloud and everything else"),
                           icon: "gearshape", action: #selector(openSettings))
        prefs.keyEquivalent = ","
        menu.addItem(prefs)
        menu.addItem(NSMenuItem.separator())
        let quit = mkItem(L("Выйти", "Quit"))
        quit.action = #selector(NSApplication.terminate(_:))
        quit.target = nil
        quit.keyEquivalent = "q"
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc func pickHotkey(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        selectHotkey(id)
    }

    func selectHotkey(_ id: String) {
        UserDefaults.standard.set(id, forKey: "hotkey")
        installCustomHotkeyTap()
        settingsChanged()
    }

    /// A combination recorded in Settings (#43): remembered and chosen at once.
    func setCustomHotkey(code: UInt16, modifiers: NSEvent.ModifierFlags, name: String) {
        let d = UserDefaults.standard
        d.set(Int(code), forKey: "customKeyCode")
        d.set(Int(modifiers.rawValue), forKey: "customKeyFlags")
        d.set(name, forKey: "customKeyName")
        selectHotkey("custom")
    }

    /// Settings is waiting for a new combination: the current one must not start a take meanwhile.
    var capturingHotkey = false

    /// Menu and Settings show the same state: after any change both are redrawn.
    func settingsChanged() {
        buildMenu()
        settings.refresh()
    }

    lazy var settings = SettingsWindow(app: self)

    @objc func openSettings() { settings.show() }
    @objc func openBrainSettings() { settings.show(tab: .brain) }

    /// The menu switch: off, or back to what was chosen last. Never set up: open the Brain tab.
    @objc func toggleBrain() {
        let b = Brain.shared
        if b.chosenId != nil, !b.ready, b.downloadingId == nil {
            settings.show(tab: .brain)   // chosen but not set up: the grey line promised to open settings
            return
        }
        if let id = b.chosenId {
            UserDefaults.standard.set(id, forKey: "brainLast")
            selectBrain("off")
            return
        }
        let last = UserDefaults.standard.string(forKey: "brainLast")
        let usable: (String) -> Bool = { id in
            id == BrainServer.id ? BrainServer.configured : (BRAIN_MODELS.first { $0.id == id }.map(b.downloaded) ?? false) && b.engineAvailable
        }
        if let last, usable(last) { selectBrain(last); return }
        if let m = BRAIN_MODELS.first(where: { b.engineAvailable && b.downloaded($0) }) { selectBrain(m.id); return }
        if BrainServer.configured { selectBrain(BrainServer.id); return }
        settings.show(tab: .brain)
    }

    /// «Доступы» в настройках: только два шага про разрешения — всё
    /// остальное знакомство человек уже прошёл.
    @objc func showPermissions() { startSetup(steps: [.microphone, .accessibility], closable: true) }

    /// «Рассказать другу»: родная шторка «Поделиться» с готовым текстом и
    /// ссылкой на сайт. Сайт не меняется от версии к версии, там оба зеркала.
    static let siteURL = URL(string: "https://gigapisar.github.io")!
    @objc func shareApp() {
        let text = L("Гига Писарь: диктовка на маке по правому ⌘, русский распознаёт на ура, всё локально, бесплатно. Скачать: gigapisar.github.io",
                     "Giga Pisar: hold right ⌘ and dictate on your Mac. Russian and English, fully offline, free. Download: gigapisar.github.io")
        let picker = NSSharingServicePicker(items: [text, App.siteURL])
        sharePicker = picker
        NSApp.activate(ignoringOtherApps: true)
        // меню ещё закрывается — даём ему секунду-другую кадров
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let button = self.statusItem.button else { return }
            picker.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    /// Приглушить звук на время диктовки, если это выбрано в меню.
    private func hushSound() {
        // Уже тихо — значит человек приглушил звук сам, и возвращать его
        // после диктовки не наше дело. Не глушим, не запоминаем.
        guard Sound.muteWhileDictating, !Sound.isSilent else { return }
        Sound.setMuted(true)
        soundHushed = true
    }

    /// Вернуть звук. Возвращаем только если глушили сами: если человек
    /// приглушил динамики до диктовки, включать их обратно не наше дело.
    private func restoreSound() {
        guard soundHushed else { return }
        Sound.setMuted(false)
        soundHushed = false
    }

    @objc func toggleHush() {
        Sound.muteWhileDictating.toggle()
        settingsChanged()
    }

    var waveChoice: String { waveEnabled ? WavePanel.place.rawValue : "off" }

    func selectWave(_ id: String) {
        UserDefaults.standard.set(id != "off", forKey: "wavePanel")
        if let p = WavePanel.Place(rawValue: id) { WavePanel.place = p }
        if !waveEnabled {
            wave.hide()
        } else if state == .rec {
            // выбрали прямо во время диктовки — плашка переезжает сразу
            wave.show(near: typingAnchor())
        }
        settingsChanged()
    }

    /// Окно «Вышла версия X»: что нового, «Позже» / «Обновить».
    @objc func offerUpdate() {
        if SelfUpdate.inProgress { startSelfUpdate(); return }
        guard let ver = updateAvailable else { return }
        updateWindow.offer(version: ver, current: APP_VERSION, notes: updateNotes) { [weak self] in
            self?.startSelfUpdate()
        }
    }

    /// Само: скачает выпуск, проверит подпись, подменит себя и перезапустится.
    @objc func startSelfUpdate() {
        // уже идёт — не запускаем второе, а показываем, как идёт первое
        if SelfUpdate.inProgress, let ver = SelfUpdate.version {
            updateWindow.show(version: ver)
            return
        }
        guard !updateDownloads.isEmpty, let ver = updateAvailable else {
            updateWindow.hide()
            openReleases() // выпуск без архива — только руками
            return
        }
        // Запущено прямо из архива или «Загрузок»: macOS держит приложение
        // во временной копии, подменить её нельзя. Раньше тут вылетало
        // «нет прав заменить /private/var/…AppTranslocation…» и кнопка на
        // страницу со списком файлов. Правильный выход один: переехать в
        // Программы и обновиться уже оттуда.
        if !canUpdateInPlace {
            updateWindow.hide()
            let a = NSAlert()
            a.messageText = L("Сначала перенесу в Программы", "Moving to Applications first")
            a.informativeText = L("Приложение запущено прямо из архива или «Загрузок», и macOS не даёт обновить его на месте. Я перенесу себя в Программы, перезапущусь оттуда и сразу обновлюсь до \(ver).",
                                  "The app is running straight from the archive or Downloads, and macOS won't let it update in place. I'll move to Applications, relaunch from there and update to \(ver) right away.")
            a.addButton(withTitle: L("Перенести и обновиться", "Move and update"))
            a.addButton(withTitle: L("Позже", "Later"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
            UserDefaults.standard.set(true, forKey: "updateAfterMove")
            moveToApplicationsAndRelaunch()
            return
        }
        updateWindow.onCancel = { [weak self] in
            SelfUpdate.cancel()
            self?.buildMenu()
        }
        updateWindow.show(version: ver, notes: updateNotes)
        updateWindow.downloading(percent: 0)
        buildMenu() // пункт «Доступна версия…» превращается в «Качаю…»
        SelfUpdate.run(zips: updateDownloads, version: ver, report: { [weak self] stage in
            guard let self else { return }
            switch stage {
            case .downloading(let p):
                self.updateWindow.downloading(percent: p)
                self.updMenuItem?.attributedTitle = self.menuAttrTitle(
                    L("Качаю версию \(ver)… \(p)%", "Downloading version \(ver)… \(p)%"),
                    sub: L("нажми, чтобы посмотреть ход дела", "click to see progress"))
            case .verifying:
                self.updateWindow.onCancel = nil // дальше отменять нечего
                self.updateWindow.busy(L("Проверяю подпись…", "Verifying the signature…"))
            }
        }, ready: { [weak self] in
            self?.updateWindow.busy(L("Перезапускаюсь…", "Relaunching…"))
            self?.quitForUpdateWhenIdle()
        }, fail: { [weak self] reason in
            self?.updateWindow.hide()
            self?.buildMenu()
            let a = NSAlert()
            a.messageText = L("Обновиться само не получилось", "Self-update didn't work")
            a.informativeText = L("Причина: \(reason).\nМожно переустановить вручную: скачать образ, открыть его и перетащить Гига Писаря в Программы поверх старого.",
                                  "Reason: \(reason).\nYou can reinstall by hand: download the image, open it and drag Giga Pisar into Applications over the old one.")
            a.addButton(withTitle: L("Скачать образ", "Download the image"))
            a.addButton(withTitle: L("Позже", "Later"))
            if a.runModal() == .alertFirstButtonReturn { self?.openDmg() }
        })
    }

    /// Обновление скачано и проверено; выходим на подмену, но вежливо:
    /// посреди диктовки или распознавания не дёргаемся — ждём покоя.
    func quitForUpdateWhenIdle() {
        guard state == .idle, !mic.isRecording, !rightCmdDown, !clipboard.isBusy,
              pendingOperations == 0, deferredOperations == 0, !selectionPending else {
            updateWindow.busy(L("Дождусь конца диктовки и перезапущусь…",
                                "Waiting for the dictation to finish, then relaunching…"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.quitForUpdateWhenIdle()
            }
            return
        }
        NSApp.terminate(nil)
    }

    @objc func openReleases() {
        if let url = URL(string: RELEASES_PAGE) { NSWorkspace.shared.open(url) }
    }

    /// Браузер сразу качает образ последнего выпуска.
    func openDmg() {
        if let url = URL(string: DMG_URL) { NSWorkspace.shared.open(url) }
    }

    /// Можно ли подменить работающее приложение на месте: не временная
    /// карантинная копия и папка доступна на запись.
    var canUpdateInPlace: Bool {
        let path = Bundle.main.bundlePath
        let fm = FileManager.default
        return !path.contains("/AppTranslocation/")
            && fm.isWritableFile(atPath: path)
            && fm.isWritableFile(atPath: (path as NSString).deletingLastPathComponent)
    }

    @objc func checkUpdatesManual() { checkUpdates(silent: false) }

    /// silent — фоновая проверка: молчит, если новостей нет, и об одной и той
    /// же версии напоминает окном только один раз (дальше — пункт в меню).
    func checkUpdates(silent: Bool, autoInstall: Bool = false) {
        // Обновление уже качается: предлагать его ещё раз бессмысленно,
        // вместо этого показываем, как оно идёт.
        if SelfUpdate.inProgress, let ver = SelfUpdate.version {
            if !silent { updateWindow.show(version: ver) }
            return
        }
        fetchLatestRelease { [weak self] info in
            DispatchQueue.main.async {
                guard let self else { return }
                self.updateDownloads = info?.downloads ?? []
                self.updateNotes = info?.notes ?? []
                let latest = info?.version
                guard let latest else {
                    if !silent {
                        let a = NSAlert()
                        a.messageText = L("Не удалось проверить", "Couldn't check")
                        a.informativeText = L("GitHub не ответил. Попробуй позже.",
                                              "GitHub didn't respond. Try again later.")
                        a.runModal()
                    }
                    return
                }
                guard isNewerVersion(latest, than: APP_VERSION) else {
                    if self.updateAvailable != nil {
                        self.updateAvailable = nil
                        self.buildMenu() // убрать устаревшее «доступна версия…»
                        self.setState(self.state)   // и точку со значка
                    }
                    if !silent {
                        let a = NSAlert()
                        a.messageText = L("У тебя последняя версия", "You're up to date")
                        a.informativeText = L("Версия \(APP_VERSION), новее нет.",
                                              "Version \(APP_VERSION) is the latest.")
                        a.accessoryView = whatsNewView(version: APP_VERSION, notes: WHATS_NEW)
                        a.runModal()
                    }
                    return
                }
                self.updateAvailable = latest
                self.buildMenu()
                // Точка на значке вместо окна: проверка идёт сама по себе,
                // и выскакивать поверх чужой работы ей незачем.
                self.setState(self.state)
                if autoInstall { self.startSelfUpdate(); return } // человек уже сказал «обновиться»
                if !silent {
                    UserDefaults.standard.set(latest, forKey: "lastUpdateNotified")
                    self.offerUpdate()
                }
            }
        }
    }

    /// Автозапуск при входе включён по умолчанию (с 3.9.1): диктовка нужна
    /// сразу после включения мака, а не после того, как вспомнил открыть Писаря.
    /// Включаем один раз и только из «Программ» (иначе macOS запомнит копию
    /// из «Загрузок»). Выключил сам — больше не трогаем.
    func enableLoginByDefault() {
        guard !UserDefaults.standard.bool(forKey: "loginItemDecided"),
              Bundle.main.bundlePath.hasPrefix("/Applications/") else { return }
        UserDefaults.standard.set(true, forKey: "loginItemDecided")
        let svc = SMAppService.mainApp
        guard svc.status != .enabled else { return }
        do {
            try svc.register()
            NSLog("Гига Писарь: автозапуск при входе включён по умолчанию")
        } catch {
            NSLog("Гига Писарь: автозапуск не включился — \(error)")
        }
    }

    @objc func toggleLogin() {
        UserDefaults.standard.set(true, forKey: "loginItemDecided")   // решение человека важнее умолчания
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled {
                try svc.unregister()
            } else {
                try svc.register()
            }
        } catch {
            let a = NSAlert()
            a.messageText = L("Не получилось изменить автозапуск", "Couldn't change the login setting")
            a.informativeText = L("Добавь вручную: System Settings → General → Login Items. (\(error.localizedDescription))",
                                  "Add it manually: System Settings → General → Login Items. (\(error.localizedDescription))")
            a.runModal()
        }
        settingsChanged()
    }

    // MARK: знакомство

    /// Знакомиться надо только новичкам. Тем, у кого модель на месте и
    /// оба доступа выданы, окно уже ни к чему — отмечаем, что прошли.
    func needsSetup() -> Bool {
        if UserDefaults.standard.bool(forKey: "setupDone") { return false }
        // В режиме снимков доступы подделаны — настоящую отметку по ним
        // ставить нельзя.
        if Access.demo != nil { return true }
        if findModelDir() != nil, Access.allGranted {
            UserDefaults.standard.set(true, forKey: "setupDone")
            return false
        }
        return true
    }

    /// Каких доступов не хватает прямо сейчас.
    var missingAccess: [SetupStep] {
        var steps: [SetupStep] = []
        if !Access.micGranted { steps.append(.microphone) }
        if !Access.axGranted { steps.append(.accessibility) }
        return steps
    }

    /// Окно знакомства сейчас показывает ход загрузки. На шагах про
    /// доступы его показывать негде, поэтому туда отчёт не отдаём —
    /// иначе он пропадает в никуда.
    var setupShowsProgress: Bool {
        setupRunning && setup.state.steps.contains(.welcome)
    }

    func startSetup(steps: [SetupStep] = SetupStep.allCases, closable: Bool = false) {
        let s = setup.state
        s.steps = steps
        s.step = steps.first ?? .welcome
        s.autoSkipped = []
        s.autoAdvancing = false
        s.note = ""
        s.failed = false
        s.tryText = ""
        s.progress = 0
        s.done = 0
        s.total = 0
        s.ready = findModelDir() != nil
        s.micGranted = Access.micGranted
        s.micDenied = micRefused
        s.axGranted = Access.axGranted
        s.hotkeyId = currentHotkey().id
        s.waveChoice = waveChoice
        s.askMic = { [weak self] in self?.setupAskMic() }
        s.retry = { [weak self] in
            guard let self, self.modelDL == nil else { return }
            self.setup.state.failed = false
            self.setup.state.note = ""
            self.downloadSpeechModel()
        }
        s.restart = { [weak self] in self?.relaunch() }
        s.askAX = { [weak self] in self?.setupAskAX() }
        s.pickHotkey = { [weak self] id in self?.selectHotkey(id) }
        s.pickWave = { [weak self] id in self?.selectWave(id) }
        s.finish = { [weak self] in self?.finishSetup() }
        s.openBrain = { [weak self] in
            self?.finishSetup()
            self?.openBrainSettings()
        }
        setupRunning = true
        setup.show(closable: closable)
        // Модель качаем только в полном знакомстве: когда пришли из-за
        // доступа, она давно на месте.
        if steps.contains(.welcome), !s.ready, modelDL == nil { downloadSpeechModel() }
        // Универсальный доступ система выдаёт молча: узнать о нём можно
        // только спрашивая. Микрофон заодно — его могли выдать в обход.
        setupPoll?.invalidate()
        setupPoll = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self, self.setupRunning else { return }
            let s = self.setup.state
            if s.micGranted != Access.micGranted { s.micGranted = Access.micGranted }
            if s.micDenied != self.micRefused { s.micDenied = self.micRefused }
            if s.axGranted != Access.axGranted { s.axGranted = Access.axGranted }
        }
    }

    /// В микрофоне отказали — или его запретил кто-то за человека
    /// (родительский присмотр, политика).
    private var micRefused: Bool {
        let st = AVCaptureDevice.authorizationStatus(for: .audio)
        return st == .denied || st == .restricted
    }

    /// Выйти и подняться заново: тумблер микрофона начинает действовать
    /// только для заново запущенного приложения.
    func relaunch() {
        let me = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.3; done; /usr/bin/open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), me]
        try? p.run()
        NSApp.terminate(nil)
    }

    private func setupAskMic() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] ok in
                DispatchQueue.main.async { self?.setup.state.micGranted = ok }
            }
        case .authorized:
            setup.state.micGranted = true
        default:
            // Отказали раньше — своим окном это уже не исправить.
            openPrivacyPane("Privacy_Microphone")
        }
    }

    /// Первый раз — системным окном: оно же заносит Писаря в список.
    /// Дальше — прямо в раздел настроек, тумблер человек включает сам.
    /// Раз за запуск: системное окно заодно заносит Писаря в список, и
    /// после подмены приложения (обновление, перезапуск) туда надо
    /// попасть снова — поэтому не запоминаем навсегда.
    private var axAskedInSetup = false

    private func setupAskAX() {
        guard !AXIsProcessTrusted() else {
            setup.state.axGranted = true
            return
        }
        if axAskedInSetup {
            openPrivacyPane("Privacy_Accessibility")
        } else {
            axAskedInSetup = true
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        }
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    func finishSetup() {
        if setup.state.steps.contains(.brain) {
            UserDefaults.standard.set(true, forKey: "setupDone")
        }
        setupPoll?.invalidate()
        setupPoll = nil
        setupRunning = false
        setup.hide()
        settingsChanged()
    }

    // MARK: сервер

    func loadModel() {
        guard let dir = findModelDir() else {
            DispatchQueue.main.async { [weak self] in self?.complainNoModel() }
            return
        }
        recognizerQueue.async { [weak self] in
            do {
                self?.recognizer = try Recognizer.open(modelDir: dir)
                self?.scheduleModelUnload()
            } catch {
                NSLog("Гига Писарь: модель не загрузилась — \(error)")
                DispatchQueue.main.async { self?.complainNoModel() }
            }
        }
    }

    /// Модель перед распознаванием: после выгрузки её в памяти нет.
    /// Отказ не поднимает окно про скачивание: файлы могут быть на месте,
    /// а человек в этот момент диктует. recognizerQueue only.
    private func loadedRecognizer() -> Recognizer? {
        if recognizer == nil, let dir = findModelDir() {
            do { recognizer = try Recognizer.open(modelDir: dir) }
            catch { NSLog("Гига Писарь: модель не загрузилась — \(error)") }
        }
        return recognizer
    }

    /// Выгружать ли модель при простое и нехватке памяти. Off by default.
    var unloadModel: Bool {
        get { UserDefaults.standard.bool(forKey: "unloadModel") }
        set { UserDefaults.standard.set(newValue, forKey: "unloadModel") }
    }

    @objc func toggleUnloadModel() {
        unloadModel.toggle()
        settingsChanged()
        recognizerQueue.async { [weak self] in
            guard let self else { return }
            self.scheduleModelUnload()
            // Выключили: модель снова всё время в памяти, как до выгрузки.
            if !self.unloadModel { _ = self.loadedRecognizer() }
        }
    }

    /// Recognize finished chunks of a take while it is still being recorded. Off by default.
    var recognizeWhileSpeaking: Bool {
        get { UserDefaults.standard.bool(forKey: "recognizeWhileSpeaking") }
        set { UserDefaults.standard.set(newValue, forKey: "recognizeWhileSpeaking") }
    }

    /// The longest chunk recognized while speaking, seconds.
    static let earlyChunkRange = 10...24
    var earlyChunkSeconds: Int {
        get {
            let saved = UserDefaults.standard.object(forKey: "earlyChunkSeconds") as? Int ?? 24
            return min(max(saved, Self.earlyChunkRange.lowerBound), Self.earlyChunkRange.upperBound)
        }
        set { UserDefaults.standard.set(newValue, forKey: "earlyChunkSeconds") }
    }

    @objc func toggleRecognizeWhileSpeaking() {
        recognizeWhileSpeaking.toggle()
        settingsChanged()
    }

    /// Выгружает модель после пяти минут простоя. Сработать посреди записи
    /// не страшно: перед распознаванием модель загрузится снова, а посреди
    /// распознавания не может, очередь одна. recognizerQueue only.
    private func scheduleModelUnload() {
        modelUnload?.cancel()
        guard unloadModel else { return }
        let unload = DispatchWorkItem { [weak self] in self?.recognizer = nil }
        modelUnload = unload
        recognizerQueue.asyncAfter(deadline: .now() + 300, execute: unload)
    }

    /// Памяти мало, не ждём таймера. Обработчик идёт через ту же очередь,
    /// так что посреди распознавания модель не исчезнет.
    private func watchMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical],
                                                             queue: recognizerQueue)
        source.setEventHandler { [weak self] in
            guard let self, self.unloadModel, self.recognizer != nil else { return }
            self.recognizer = nil
            NSLog("Гига Писарь: памяти мало, модель выгружена")
        }
        source.resume()
        memoryPressure = source
    }

    /// Модели нет ни в бандле, ни в ~/.giga/model: так бывает у тонкого
    /// выпуска на свежем маке. Никаких «запусти скрипт» — качаем сами.
    /// Один раз: дальше модель живёт в ~/.giga/model и переживает
    /// любые обновления (swap.sh её ещё и подстраховывает).
    func complainNoModel() {
        // Во время знакомства про это написано прямо в окне.
        guard !setupRunning, !askingForModel else { return }
        askingForModel = true
        defer { askingForModel = false }
        let a = NSAlert()
        a.messageText = L("Остался один шаг — модель распознавания",
                          "One last piece — the speech model")
        let size = SpeechModel.v4.megabytes
        a.informativeText = L("Это «уши» Писаря: \(size) МБ, качается один раз и переживает все обновления. Ход дела будет виден в отдельном окне.",
                              "Pisar's ears: a one-time \(size) MB download that survives every update. Progress shows in its own window.")
        a.addButton(withTitle: L("Скачать", "Download"))
        a.addButton(withTitle: L("Позже", "Later"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        downloadSpeechModel()
    }

    var modelDL: Downloader?
    private var modelChosenInFlight = false

    /// The model being downloaded: its tarball is checked against this one's digest.
    private var modelInFlight = SpeechModel.v4

    /// A person's pick in Settings or in the offer. A model already on the disk is switched
    /// to at once, another one is downloaded first; the old files stay for the way back.
    func useSpeechModel(_ model: SpeechModel) {
        let dirs = [Bundle.main.resourcePath.map { $0 + "/model" }, NSHomeDirectory() + "/.giga/model"].compactMap { $0 }
        guard dirs.contains(where: { Recognizer.isPresent(model, in: $0) }) else {
            downloadSpeechModel(model, chosen: true)
            return
        }
        SpeechModel.chosen = model
        settingsChanged()
        recognizerQueue.async { [weak self] in
            self?.recognizer = nil
            self?.loadModel()
        }
        Toast.shared.show(L("Диктовка теперь на \(model.title)", "Dictation now runs on \(model.title)"))
    }

    /// Once, to people who came with an update and still run v3. Fresh installs get v4 at once.
    func offerNewSpeechModel() {
        guard !setupRunning, modelDL == nil, SpeechModel.chosen == nil, speechModelInUse() == .v3,
              !UserDefaults.standard.bool(forKey: "speechModelV4Offered") else { return }
        UserDefaults.standard.set(true, forKey: "speechModelV4Offered")
        let a = NSAlert()
        a.messageText = L("Появилась новая модель распознавания", "A new speech model is out")
        a.informativeText = SpeechModelText.offer
        a.addButton(withTitle: L("Попробовать", "Try It"))
        a.addButton(withTitle: L("Не сейчас", "Not Now"))
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        useSpeechModel(.v4)
    }

    func downloadSpeechModel(_ model: SpeechModel = .v4, chosen: Bool = false) {
        guard modelDL == nil else { return }
        modelInFlight = model
        modelChosenInFlight = chosen
        let url = URL(string: model.url)!
        // Раньше проценты дописывались к значку в строке меню, значок
        // раздувался и на маках с чёлкой прятался за ней: «поставил, а
        // значка нет». Теперь окно с полоской, значок не трогаем.
        modelWindow.onCancel = { [weak self] in
            self?.modelDL?.cancel()
            self?.modelDL = nil
        }
        if !setupShowsProgress {
            modelWindow.show(title: L("Модель распознавания", "Speech model"))
            modelWindow.downloading(percent: 0)
        }
        modelDL = Downloader(onPercent: { [weak self] p in
            guard let self else { return }
            if self.setupShowsProgress { return }   // в окне знакомства свои мегабайты
            self.modelWindow.downloading(percent: p)
        }, onDone: { [weak self] file, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.modelDL = nil
                guard let file else {
                    self.modelWindow.hide()
                    if self.setupShowsProgress {
                        self.setup.state.failed = true
                        self.setup.state.note = L("Не скачалась (\(error ?? "сеть"))",
                                                  "Download failed (\(error ?? "network"))")
                        return
                    }
                    Toast.shared.show(L("Модель не скачалась (\(error ?? "сеть")) — попробуй позже, окно появится снова при запуске",
                                        "Model download failed (\(error ?? "network")) — try again later, the prompt returns on launch"))
                    return
                }
                self.unpackSpeechModel(file)
            }
        })
        modelDL?.onBytes = { [weak self] done, total in
            guard let s = self?.setup.state, self?.setupShowsProgress == true else { return }
            // Раз на мегабайт: в строке всё равно целые мегабайты, а
            // каждая запись перерисовывает окно.
            guard done >= s.done + 1_048_576 || done == total else { return }
            s.note = ""
            s.done = done
            s.total = total
            s.progress = total > 0 ? Double(done) / Double(total) : 0
        }
        modelDL?.download(url)
    }

    private func unpackSpeechModel(_ file: URL) {
        modelWindow.onCancel = nil
        modelUnpacking = true
        if setupShowsProgress {
            setup.state.note = L("Распаковываю…", "Unpacking…")
        } else {
            modelWindow.busy(L("Распаковываю…", "Unpacking…"))
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let dest = NSHomeDirectory() + "/.giga/model"
            // The same tarball as on GitHub (its own digest says so); anything else is not unpacked.
            guard let model = self?.modelInFlight else { return }
            guard sha256Hex(ofFile: file.path) == model.sha256 else {
                try? FileManager.default.removeItem(at: file)
                DispatchQueue.main.async {
                    self?.modelUnpacking = false
                    self?.modelWindow.hide()
                    Toast.shared.show(L("Модель скачалась повреждённой, попробуй ещё раз",
                                        "The model arrived damaged, try again"))
                }
                return
            }
            try? FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["xzf", file.path, "-C", dest, "--strip-components=1"]
            var ok = false
            do {
                try tar.run()
                tar.waitUntilExit()
                ok = tar.terminationStatus == 0 && Recognizer.isPresent(model, in: dest)
            } catch {}
            if ok, self?.modelChosenInFlight == true { SpeechModel.chosen = model }
            try? FileManager.default.removeItem(at: file)
            DispatchQueue.main.async {
                guard let self else { return }
                self.modelUnpacking = false
                self.modelWindow.hide()
                if ok {
                    self.recognizerQueue.async { self.recognizer = nil }
                    self.loadModel()
                    self.settingsChanged()
                    if self.setupShowsProgress {
                        self.setup.state.note = ""
                        self.setup.state.ready = true
                    } else {
                        Toast.shared.show(L("Модель на месте — зажимай \(currentHotkey().title) и диктуй!",
                                            "Model is in — hold \(currentHotkey().title) and dictate!"))
                    }
                } else if self.setupShowsProgress {
                    self.setup.state.failed = true
                    self.setup.state.note = L("Архив не распаковался", "Could not unpack")
                } else {
                    Toast.shared.show(L("Архив модели не распаковался — попробуй ещё раз",
                                        "Couldn't unpack the model — try again"))
                }
            }
        }
    }

    // MARK: запуск не из «Программ»
    //
    // Приложение, открытое прямо из «Загрузок» или архива, macOS подменяет
    // временной карантинной копией (App Translocation): путь каждый раз
    // другой, и разрешения прилипают не к той копии. Человек видит
    // «тумблер включён, а всё равно ругается». Лечение одно — жить
    // в «Программах», поэтому предлагаем переехать сразу, до онбординга.

    func offerMoveToApplications() {
        let path = Bundle.main.bundlePath
        let dest = "/Applications/Giga Pisar.app"
        guard path != dest else { return }

        // Откуда запущено, по-человечески: не путь, а место.
        let from: String
        if path.contains("/AppTranslocation/") {
            from = L("прямо из архива или «Загрузок»", "straight from the archive or Downloads")
        } else if path.hasPrefix("/Volumes/") {
            from = L("из образа диска", "from the disk image")
        } else {
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            from = L("из папки «\(folder)»", "from the “\(folder)” folder")
        }
        let a = NSAlert()
        a.messageText = L("Перенести Гига Писаря в Программы?", "Move Giga Pisar to Applications?")
        a.informativeText = L(
            "Приложение запущено \(from). Из Программ оно работает надёжнее: macOS привязывает разрешения к месту на диске. Перенесу и перезапущусь, это секунда.",
            "The app was launched \(from). It runs more reliably from Applications: macOS ties permissions to the location on disk. I'll move over and relaunch, it takes a second.")
        a.addButton(withTitle: L("Перенести", "Move"))
        a.addButton(withTitle: L("Не сейчас", "Not now"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        moveToApplicationsAndRelaunch()
    }

    /// Скопировать себя в Программы, снять карантин и перезапуститься оттуда.
    func moveToApplicationsAndRelaunch() {
        let path = Bundle.main.bundlePath
        let dest = "/Applications/Giga Pisar.app"
        let fm = FileManager.default
        try? fm.removeItem(atPath: dest)
        do {
            try fm.copyItem(atPath: path, toPath: dest)
        } catch {
            let b = NSAlert()
            b.messageText = L("Не получилось перенести", "Couldn't move the app")
            b.informativeText = L("Перетащи Giga Pisar.app в папку «Программы» Финдером и запусти оттуда. (\(error.localizedDescription))",
                                  "Drag Giga Pisar.app into the Applications folder in Finder and launch it from there. (\(error.localizedDescription))")
            b.runModal()
            return
        }
        // снять карантин с новой копии, чтобы система не подменяла её снова
        let x = Process()
        x.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        x.arguments = ["-dr", "com.apple.quarantine", dest]
        try? x.run()
        x.waitUntilExit()
        // запустить копию из «Программ» после нашего выхода
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.3; done; /usr/bin/open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), dest]
        try? p.run()
        NSApp.terminate(nil)
    }

    // MARK: перехват правого ⌘ — без разрешения «Мониторинг ввода»
    //
    // macOS охраняет СОДЕРЖИМОЕ набора: следить за обычными клавишами без
    // Input Monitoring нельзя. А состояние модификаторов (⌘/⌥/⌃/Fn)
    // содержимым не считается — NSEvent отдаёт его любому приложению.
    // Наши клавиши-рации все модификаторы, так что перехватчик всей
    // клавиатуры был избыточен; проверено опытом: flagsChanged приходит
    // без разрешений, keyDown — нет.

    func selectLang(_ code: String) {
        UserDefaults.standard.set(code, forKey: "uiLang")
        settingsChanged()
    }

    func setChipsMenu(_ on: Bool) {
        Brain.shared.chipsEnabled = on
        settingsChanged()
    }

    /// Инструкция к Мозгу: по пункту меню и один раз сама, когда модель
    /// докачалась, потому что именно в этот момент человек не знает, что дальше.
    @objc func showBrainHelp() {
        let a = NSAlert()
        a.messageText = L("Мозг Писаря", "Pisar's Brain")
        a.informativeText = L("Нейронка причёсывает, сокращает и переводит текст по твоей команде. GigaChat и Qwen работают на этом маке, в интернет ничего не уходит. Можно подключить и свой сервер или облако по ключу.",
                              "A neural net that tidies, shortens and translates text on your command. GigaChat and Qwen run on this Mac, nothing goes online. You can also plug in your own server or a cloud model with a key.")
        a.accessoryView = bulletsView(header: L("Как пользоваться", "How to use it"), lines: uiIsRussian ? [
            "Голосом: в конце диктовки скажи «Писарь, исправь», «Писарь, сократи» или «Писарь, переведи на английский»",
            "Менюшкой: после вставки у курсора появляются 1 причесать · 2 сократить · 3 перевести, жми цифру. Включается в настройках, вкладка «Мозг»",
            "На лету: включи «Править на лету» в меню, и нейросеть будет причёсывать каждую диктовку сама",
            "Над готовым текстом: выдели его, зажми \(currentHotkey().title) и скажи, что сделать («сделай короче», «переведи»). Результат встанет вместо выделенного, ⌘Z вернёт как было",
            "GigaChat: родной русский, 6,5 ГБ, маки от 16 ГБ. Qwen: лёгкая, 2,5 ГБ, русский неродной, но аккуратная",
            "Первый ответ ждёт секунд десять: нейронка поднимается с диска, дальше быстро",
            "В облаке: DeepSeek, OpenRouter, OpenAI или свой LM Studio, по ключу. Быстрее и умнее, работает и на маках с Intel, но текст уходит на сервер (звук нет)",
        ] : [
            "By voice: end your dictation with “Pisar, fix this”, “Pisar, make it shorter” or “Pisar, translate to English”",
            "By menu: after pasting, 1 tidy up · 2 shorten · 3 translate appear at the cursor, press the digit. Turned on in Settings, Brain tab",
            "On the fly: turn on “Edit on the Fly” in the menu and the model tidies every take by itself",
            "On existing text: select it, hold \(currentHotkey().title) and say what to do (“make it shorter”, “translate”). The result replaces the selection, ⌘Z brings it back",
            "GigaChat: native Russian, 6.5 GB, Macs with 16 GB+. Qwen: light, 2.5 GB, non-native Russian but tidy",
            "The first reply takes about ten seconds while the model loads from disk, then it's fast",
            "In the cloud: DeepSeek, OpenRouter, OpenAI or your LM Studio, with a key. Faster and smarter, works on Intel Macs too, but the text goes to the server (audio does not)",
        ], width: 360)
        a.runModal()
    }

    @objc func toggleEditSelection() {
        Brain.shared.onSelection.toggle()
        settingsChanged()
    }

    @objc func toggleEveryTake() {
        Brain.shared.everyTake.toggle()
        settingsChanged()
    }

    @objc func toggleSkipShort() {
        Brain.shared.skipShort.toggle()
        settingsChanged()
    }

    /// The cloud Brain is set up right on the Brain tab of Settings.
    @objc func showBrainServer() { settings.show(tab: .brain) }

    @objc func pickBrain(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        selectBrain(id)
    }

    /// Off, a local model (downloading it first, with a memory warning) or the cloud.
    /// Выбрать, где думать, ничего не скачивая: в настройках выбор и
    /// загрузка теперь разведены — сначала выбираешь, потом отдельной
    /// кнопкой качаешь.
    func chooseBrain(_ id: String) {
        if id == "off" { selectBrain("off"); return }
        if id == BrainServer.id {
            Brain.shared.chosenId = id
            Brain.shared.stopServer()
            settingsChanged()
            return
        }
        guard BRAIN_MODELS.contains(where: { $0.id == id }) else { return }
        Brain.shared.chosenId = id
        settingsChanged()
    }

    /// Качать по кнопке. Если памяти впритык — честно предупреждаем.
    func downloadBrain(_ id: String) {
        guard let m = BRAIN_MODELS.first(where: { $0.id == id }) else { return }
        guard !Brain.shared.downloaded(m) else { return }
        let ramGB = ProcessInfo.processInfo.physicalMemory / (1 << 30)
        if ramGB < m.minRAMGB {
            let a = NSAlert()
            a.messageText = L("Может быть тесно", "Might be a tight fit")
            a.informativeText = L("У этого мака \(ramGB) ГБ памяти, а \(m.name) просит от \(m.minRAMGB) ГБ. Заработает, но медленно и прожорливо. Всё равно скачать?",
                                  "This Mac has \(ramGB) GB of RAM and \(m.name) wants \(m.minRAMGB)+. It will run, but slowly. Download anyway?")
            a.addButton(withTitle: L("Скачать", "Download"))
            a.addButton(withTitle: L("Отмена", "Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        Brain.shared.startDownload(m)
    }

    /// Удалить скачанную модель: место на диске освобождается сразу,
    /// выбор остаётся — появится кнопка «Скачать».
    func deleteBrainModel(_ id: String) {
        guard let m = BRAIN_MODELS.first(where: { $0.id == id }) else { return }
        let size = Memory.gb(UInt64(max(0, Brain.shared.fileSize(m))))
        let a = NSAlert()
        a.messageText = L("Удалить \(m.name)?", "Delete \(m.name)?")
        a.informativeText = L("Освободится \(size) ГБ. Скачать заново можно в любой момент.",
                              "This frees \(size) GB. You can download it again at any time.")
        a.addButton(withTitle: L("Удалить", "Delete"))
        a.addButton(withTitle: L("Отмена", "Cancel"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        Brain.shared.deleteFile(m)
        settingsChanged()
    }

    func selectBrain(_ id: String) {
        if id == "off" {
            Brain.shared.chosenId = nil
            Brain.shared.stopServer()
            settingsChanged()
            return
        }
        if id == BrainServer.id {
            Brain.shared.chosenId = id
            Brain.shared.stopServer()
            settingsChanged()
            if !BrainServer.configured { settings.show(tab: .brain) }   // service and key are filled in there
            return
        }
        guard let m = BRAIN_MODELS.first(where: { $0.id == id }) else { return }
        if Brain.shared.downloadingId == m.id {
            Brain.shared.cancelDownload()
            return
        }
        guard Brain.shared.downloaded(m) else {
            // Честно предупредить, если памяти впритык.
            let ramGB = ProcessInfo.processInfo.physicalMemory / (1 << 30)
            if ramGB < m.minRAMGB {
                let a = NSAlert()
                a.messageText = L("Может быть тесно", "Might be a tight fit")
                a.informativeText = L("У этого мака \(ramGB) ГБ памяти, а \(m.name) просит от \(m.minRAMGB) ГБ. Заработает, но медленно и прожорливо. Всё равно скачать?",
                                      "This Mac has \(ramGB) GB of RAM and \(m.name) wants \(m.minRAMGB)+. It will run, but slowly. Download anyway?")
                a.addButton(withTitle: L("Скачать", "Download"))
                a.addButton(withTitle: L("Отмена", "Cancel"))
                guard a.runModal() == .alertFirstButtonReturn else { return }
            }
            Brain.shared.startDownload(m)
            return
        }
        Brain.shared.chosenId = id
        settingsChanged()
    }

    /// Строка меню для наших окон. Писарь живёт в статус-баре и обычно
    /// это «аксессуар» без иконки в доке — а у аксессуара нет строки меню,
    /// и поля ввода остаются без ⌘V, ⌘C и ⌘Z: печатать можно, вставить
    /// нельзя. Меню собираем сразу, а показываем его вместе с окном
    /// настроек, переключая политику (см. SettingsWindow).
    func installEditMenu() { installMainMenu() }

    func startKeyMonitors() {
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.handleFlags(e)
        }
        // когда активны мы сами (открыто наше меню) — события идут локально
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.handleFlags(e)
            return e
        }
        // Буква, нажатая при зажатой рации, значит «это шорткат, не диктовка» —
        // тогда запись отменяется. Такие события система отдаёт только
        // с разрешением «Универсальный доступ» (оно и так нужно для вставки);
        // пока его нет, просто не работает эта мелочь, а диктовка работает.
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, Date() > self.syntheticKeyUntil else { return }
            // The custom combination itself is the dictation key, not a shortcut.
            if currentHotkey().isCustom, e.keyCode == currentHotkey().keycode { return }
            // Without the key tap, Esc still cancels a hands-free recording.
            if self.locked, !self.rightCmdDown {
                if e.keyCode == 53 { self.finishHandsFree(abort: true) }
                return
            }
            guard self.rightCmdDown else { return }
            self.stopRecording(abort: true)
        }
        // A custom combination (#43) is a regular key: key-down and key-up. The tap
        // catches it before the app in front and swallows it; these monitors are the
        // fallback when the tap could not be made, minus the swallowing.
        NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            guard let self, self.hotkeyTap == nil else { return }
            self.handleCustomKey(e)
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] e in
            guard let self, self.hotkeyTap == nil, self.handleCustomKey(e) else { return e }
            return nil
        }
        installCustomHotkeyTap()
    }

    func handleFlags(_ e: NSEvent) {
        let key = currentHotkey()
        guard !key.isCustom else { return }
        handleEdge(RecordingStart.edge(hotkey: key.keycode, eventKey: e.keyCode,
                                       flags: e.modifierFlags.rawValue, isDown: rightCmdDown))
    }

    /// Key-down and key-up of the custom combination. True when the event was ours
    /// and must not reach anyone else: the press, the release, and repeats while held.
    @discardableResult
    func handleCustomKey(_ e: NSEvent) -> Bool {
        let key = currentHotkey()
        guard key.isCustom, !capturingHotkey, Date() > syntheticKeyUntil else { return false }
        if e.type == .keyDown, e.isARepeat, e.keyCode == key.keycode, rightCmdDown { return true }
        let edge = RecordingStart.customEdge(code: key.keycode, modifiers: key.modifiers.rawValue,
                                             eventCode: e.keyCode, eventFlags: e.modifierFlags.rawValue,
                                             keyDown: e.type == .keyDown, isRepeat: e.type == .keyDown && e.isARepeat,
                                             isDown: rightCmdDown)
        guard edge != .none else { return false }
        handleEdge(edge)
        return true
    }

    private var hotkeyTap: CFMachPort?

    /// The custom combination is caught before the app in front sees it (#43):
    /// ⌃⌥Space must start a take, not whatever that app has on those keys.
    /// Needs the Accessibility grant, the same one pasting needs.
    func installCustomHotkeyTap() {
        guard currentHotkey().isCustom else { removeCustomHotkeyTap(); return }
        guard hotkeyTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<App>.fromOpaque(refcon).takeUnretainedValue()
            return me.handleTappedHotkey(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: cb,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        hotkeyTap = tap
    }

    private func removeCustomHotkeyTap() {
        guard let tap = hotkeyTap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        hotkeyTap = nil
    }

    private func handleTappedHotkey(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let hotkeyTap { CGEvent.tapEnable(tap: hotkeyTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp, let e = NSEvent(cgEvent: event) else {
            return Unmanaged.passUnretained(event)
        }
        return handleCustomKey(e) ? nil : Unmanaged.passUnretained(event)
    }

    /// A press and a release of the dictation key, whichever key it is.
    func handleEdge(_ edge: RecordingStart.Edge) {
        switch edge {
        case .press:
            rightCmdDown = true
            if locked {
                // A single press ends a hands-free recording; its release is ours too.
                swallowRelease = true
                lastTapUp = nil
                finishHandsFree(abort: false)
                return
            }
            let now = Date()
            let double = handsFree && lastTapUp.map { now.timeIntervalSince($0) < Self.doubleTapWindow } == true
            lastTapUp = nil
            pressAt = now
            startRecording()
            if double { lockRecording() }
        case .release:
            rightCmdDown = false
            if swallowRelease { swallowRelease = false; return }
            let quick = pressAt.map { Date().timeIntervalSince($0) < Self.tapMax } == true
            lastTapUp = quick ? Date() : nil
            pressAt = nil
            if locked { return }
            recordingStart.cancel()
            stopRecording(abort: false)
        case .none:
            break
        }
    }

    // MARK: запись (родной AVAudioRecorder, 16 кГц моно wav)

    /// No speech model on disk: a take would be recorded and then lost,
    /// so recording does not start at all. Says why, or offers the download.
    private func refuseWithoutModel() -> Bool {
        guard findModelDir() == nil else { return false }
        if modelDL != nil || modelUnpacking {
            Toast.shared.show(L("Модель распознавания ещё качается. Диктовка заработает, как только она скачается.",
                                "The speech model is still downloading. Dictation will work as soon as it is here."))
        } else {
            complainNoModel()
        }
        return true
    }
    /// The download offer is on screen: a second one must not pile on top. Main-queue only.
    private var askingForModel = false
    /// Downloaded and being unpacked: the files are not all on disk yet. Main-queue only.
    private var modelUnpacking = false

    func startRecording() {
        guard !mic.isRecording else { return }
        guard !refuseWithoutModel() else { return }
        let start = recordingStart.schedule { [weak self] in
            guard let self, self.rightCmdDown || self.locked else { return }
            self.beginRecording()
        }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                guard granted else {
                    Toast.shared.show(L("Разреши Giga Pisar микрофон в настройках конфиденциальности.",
                                        "Allow Giga Pisar microphone access in Privacy settings."))
                    return
                }
                DispatchQueue.main.async(execute: start)
            }
        }
    }

    func beginRecording() {
        guard !mic.isRecording else { return }
        let recording = TakeContext()
        recording.target = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        recording.focus = dictationFocus()
        // Chromium answers nothing until asked once: by the first words it will.
        if recording.focus == nil, SpeechModel.chosen == .tiny, typeIntoField { _ = textFocus() }
        recordingContext = recording
        recStart = nil
        listenLive(recording)
        mic.start { [weak self] error in
            guard let self, self.recordingContext === recording else { return }
            if let error {
                self.recordingContext = nil
                self.dropLive(recording)
                // Nothing is being recorded: the command line's hands-free state must not linger.
                if self.commandRecording { self.endHandsFree() }
                NSLog("Гига Писарь: микрофон не завёлся — \(error)")
                self.refreshWorkState()
                Toast.shared.show(L("Микрофон не завёлся — звук не идёт. Проверь микрофон в настройках системы.",
                                    "The microphone didn't start — no audio. Check the microphone in System Settings."))
                return
            }
            guard self.mic.isRecording else { return }
            guard self.rightCmdDown || self.locked else { self.stopRecording(abort: true); return }
            self.recStart = Date()
            // TinyASR listens on its own while the person speaks: chunks would only be empty passes.
            if self.recognizeWhileSpeaking, SpeechModel.chosen != .tiny {
                recording.early.maxChunk = Double(self.earlyChunkSeconds)
                self.recognizeEarly(recording, from: 0)
            }
            self.cancelled = false
            self.hushSound()
            self.setState(.rec)
            // A recording from the command line always shows the pill, wave switched off or not.
            if self.waveEnabled || self.commandRecording {
                self.wave.show(near: WavePanel.place == .cursor ? typingAnchor() : NSEvent.mouseLocation)
                if self.locked { self.wave.lock(since: self.lockedAt, fromCommandLine: self.commandRecording) }
                if self.commandRecording {
                    Toast.shared.show(L("Запись начата из командной строки", "Recording started from the command line"), seconds: 6)
                } else if self.locked {
                    self.hintHandsFree()
                }
            }
        }
        captureSelection(recording)
    }

    /// TinyASR hears the recording as it goes: the words show up at once, and on release only the tail is left.
    private func listenLive(_ recording: TakeContext) {
        guard SpeechModel.chosen == .tiny else { mic.listen(nil); return }
        recording.secret = isSecureField(recording.focus)
        recognizerQueue.async { [weak self] in
            guard let model = self?.loadedRecognizer()?.tiny else { return }
            do {
                // Weak: the take owns the session, and a thrown away one must free it.
                recording.live = try LiveTake(model) { [weak recording] settled, tentative in
                    DispatchQueue.main.async {
                        guard let self, let recording, !recording.secret, self.recordingContext === recording else { return }
                        self.showLive(settled, tentative, of: recording)
                    }
                }
            } catch { NSLog("Гига Писарь: live recognition did not start: \(error)") }
        }
        mic.listen { [weak self] mono, rate in
            self?.recognizerQueue.async { recording.live?.feed(mono, rate: rate) }
        }
    }

    var typeIntoField: Bool {
        get { UserDefaults.standard.object(forKey: "liveTyping") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "liveTyping") }
    }

    /// The words so far: into the field itself when it can be edited reliably, otherwise by the wave.
    private func showLive(_ settled: String, _ tentative: String, of recording: TakeContext) {
        recording.draft = (settled, tentative)
        switch recording.typing {
        case .off: wave.live(settled, tentative)
        case .deciding: break
        case .on where recording.stuck: wave.live(settled, tentative)
        case .on(let typing):
            let target = recording.target
            let text = Recognizer.withoutDashes([settled, tentative].filter { !$0.isEmpty }.joined(separator: " "))
            typing.show(text, allowed: {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == target
            }, failed: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.recordingContext === recording else { return }
                    NSLog("Гига Писарь: this field cannot be followed, the words go by the wave")
                    if typing.isEmpty { recording.typing = .off } else { recording.stuck = true }
                    self.wave.live(recording.draft.settled, recording.draft.tentative)
                }
            })
        case .undecided:
            guard !(settled.isEmpty && tentative.isEmpty) else { return }
            // Selected text is edited by voice, not typed over; in terminals and virtual machines
            // a draft could not be taken back; our own windows hold settings.
            guard typeIntoField, AXIsProcessTrusted(), !frontIsTerminal, !frontIsVirtualMachine,
                  recording.selection == nil, !recording.pending, !recording.failed,
                  recording.target != ProcessInfo.processInfo.processIdentifier,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == recording.target else {
                recording.typing = .off
                wave.live(settled, tentative)
                return
            }
            // Chromium wakes up for a second or two after the first question: until then by the wave.
            var found = recording.focus
            if found == nil, Date() > recording.nextLook {
                recording.nextLook = Date().addingTimeInterval(0.4)
                found = dictationFocus()
            }
            guard let field = found else { wave.live(settled, tentative); return }
            guard !isSecureField(field) else {
                recording.secret = true
                recording.typing = .off
                wave.live("", "")
                return
            }
            if recording.focus == nil { recording.focus = field }
            recording.typing = .deciding
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let typing = LiveTyping(field)
                DispatchQueue.main.async {
                    guard let self, self.recordingContext === recording, !recording.recognizing else {
                        recording.typing = .off; return
                    }
                    recording.typing = typing.map { .on($0) } ?? .off
                    if typing != nil { self.wave.live("", "") }
                    self.showLive(recording.draft.settled, recording.draft.tentative, of: recording)
                }
            }
        }
    }

    /// Что выделено в момент нажатия рации. Только при включённом мозге
    /// и не в терминале (там выделения через Accessibility нет).
    private func captureSelection(_ recording: TakeContext) {
        guard !frontIsTerminal, Brain.shared.ready, Brain.shared.onSelection else { return }
        let (text, length, silent) = selectedTextViaAX()
        if let text {
            recording.selection = text
            NSLog("Гига выделение: AX, \(text.count) знаков")
            hintSelection(text.count)
            return
        }
        // Диапазон выделен, а сам текст приложение не отдаёт (Chrome,
        // Electron). Берём через ⌘C за пользователя, буфер возвращаем
        // как был: момент наш, никакой гонки с чужой вставкой тут нет.
        // Pages, Keynote и Numbers не отдают даже диапазон. У них о выделении
        // говорит пункт «Скопировать» в меню: включён, значит есть что брать.
        // If AX cannot inspect the menu within its budget, try bounded Cmd-C
        // instead of silently disabling selection commands in iWork.
        guard AXIsProcessTrusted() else { return }
        let copyEnabled = length == 0 && silent && frontMenuShortcutEnabled("C")
        let uncertainIWork = length == 0 && silent && !copyEnabled && AXBudget.sawCannotComplete
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.hasPrefix("com.apple.iWork.") == true
        guard length > 0 || copyEnabled || uncertainIWork else { return }
        recording.pending = true
        clipboard.selection(allowed: { [weak self] in
            guard let self else { return false }
            return (self.recordingContext === recording || self.context === recording || recording.recognizing)
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == recording.target
        }, copy: { [weak self] in self?.pressKey(8, .maskCommand) }) { [weak self] s in
            guard let self else { return }
            recording.pending = false
            if case .text(let s) = s, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                recording.selection = s
                if self.mic.isRecording && self.recordingContext === recording { self.hintSelection(s.count) }
            } else { recording.failed = s != .noChange || length > 0 || uncertainIWork }
            let ready = recording.ready; recording.ready = nil
            ready?()
        }
    }

    func hintSelection(_ n: Int) {
        Toast.shared.show(L("Выделено \(n) знаков. Скажи, что с ними сделать",
                            "\(n) characters selected. Say what to do with them"), seconds: 2.5)
    }

    /// Речь как команда над выделенным текстом: результат встаёт поверх
    /// выделения, редактор сам его заменяет. Возвращает false, если это
    /// обычная диктовка.
    func runSelectionCommand(_ speech: String) -> Bool {
        guard let sel = selectionAtStart else { return false }
        selectionAtStart = nil
        let cmd = Brain.stripAddress(speech)
        guard !cmd.isEmpty, Brain.shared.ready else {
            setState(.idle); notifySavedDictation(); return true
        }
        NSLog("Гига выделение: команда (\(cmd.count) знаков) над \(sel.count) знаками")
        let current = take
        pendingOperations += 1
        Brain.shared.transform(sel, command: cmd, mode: .selection) { [weak self] out in
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.pendingOperations -= 1 }
                if let out { self.saveDictation(out, take: current) }
                guard self.take == current else { if out != nil { self.notifySavedDictation() }; return }
                self.setState(.idle)
                guard let out else {
                    Toast.shared.show(Brain.shared.failureText(
                        L("Писарь не справился. Выделенное не тронул",
                          "Pisar could not do it. The selection is untouched")))
                    return
                }
                // Ответ заменяет выделенное — только там, где оно было, при любой галочке.
                self.paste(out, spacing: false, checkTarget: true) {
                    guard self.take == current else { return }
                    if Brain.shared.chipsEnabled {
                        let p = typingAnchorIfKnown() ?? NSEvent.mouseLocation
                        Chips.shared.showRevert(near: p, terminal: false) { [weak self] in
                            guard let self, self.take == current,
                                  NSWorkspace.shared.frontmostApplication?.processIdentifier == self.takeTarget,
                                  matchesDictationFocus(self.takeFocus) else { return }
                            // ⌘Z откатывает вставку, редактор сам возвращает выделенное
                            self.undoInsert(chars: out.count)
                        }
                    } else {
                        Toast.shared.show(L("Готово. Вернуть как было: ⌘Z", "Done. Undo with ⌘Z"))
                    }
                }
            }
        }
        return true
    }

    // MARK: hands-free recording

    var handsFree: Bool {
        get { UserDefaults.standard.object(forKey: "handsFree") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "handsFree") }
    }

    @objc func toggleHandsFree() {
        handsFree.toggle()
        settingsChanged()
    }

    /// The recording goes on by itself: the key may be released.
    func lockRecording() {
        guard !locked else { return }
        locked = true
        lockedAt = Date()
        NSLog("Гига Писарь: hands-free recording")
        if waveEnabled || commandRecording { wave.lock(since: lockedAt, fromCommandLine: commandRecording) }
        if state == .rec, !commandRecording { hintHandsFree() }
        startKeyTap()
        handsFreeTimer?.invalidate()
        handsFreeTimer = Timer.scheduledTimer(withTimeInterval: Self.handsFreeLimit, repeats: false) { [weak self] _ in
            guard let self, self.locked else { return }
            NSLog("Гига Писарь: hands-free limit reached")
            self.finishHandsFree(abort: false)
        }
    }

    /// The first few times, say how to stop: the lock alone does not tell.
    private func hintHandsFree() {
        let shown = UserDefaults.standard.integer(forKey: "handsFreeHints")
        guard shown < 3, waveEnabled else { return }
        UserDefaults.standard.set(shown + 1, forKey: "handsFreeHints")
        Toast.shared.show(L("Запись идёт сама. Остановить: \(hotkeyInText()), отменить: Esc",
                            "Recording on its own. Stop: \(hotkeyInText()), cancel: Esc"), seconds: 3)
    }

    func finishHandsFree(abort: Bool) {
        endHandsFree()
        stopRecording(abort: abort)
    }

    private func endHandsFree() {
        commandRecording = false
        locked = false
        lockedAt = nil
        handsFreeTimer?.invalidate()
        handsFreeTimer = nil
        wave.lock(since: nil)
        stopKeyTap()
    }

    /// While a hands-free recording runs, Esc is caught before any app sees it:
    /// it cancels the recording and must not also close a dialog there.
    private func startKeyTap() {
        guard handsFree, keyTap == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<App>.fromOpaque(refcon).takeUnretainedValue()
            return me.handleTappedKey(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: mask, callback: cb,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        keyTap = tap
    }

    private func stopKeyTap() {
        guard let tap = keyTap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        keyTap = nil
    }

    private func handleTappedKey(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        guard Date() > syntheticKeyUntil else { return Unmanaged.passUnretained(event) }
        if code == 53, locked {
            finishHandsFree(abort: true)
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    func stopRecording(abort: Bool) {
        recordingStart.cancel()
        if locked { endHandsFree() }
        guard mic.isRecording else { return }
        restoreSound()
        cancelled = abort
        let held = Date().timeIntervalSince(recStart ?? Date())
        let recording = recordingContext
        mic.stop { [weak self] samples in
            guard let self else { return }
            if self.recordingContext === recording { self.recordingContext = nil }
            guard let samples, RecordingStart.shouldTranscribe(sampleCount: samples.count, aborted: abort,
                                                               minimumSamples: Int(MIN_SECONDS * 16000)) else {
                if let recording { self.dropLive(recording) }
                self.refreshWorkState()
                if !abort, held >= MIN_SECONDS {
                    Toast.shared.show(L("Микрофон не передал достаточно звука — проверь выбранный микрофон",
                                        "Not enough audio reached the recording — check the selected microphone"))
                }
                return
            }
            self.prepareTranscription(samples, recording: recording ?? TakeContext())
        }
        mic.listen(nil) // after the tail of this take: stop() is already in the same queue
        setState(.busy)
    }

    private var recognizingCandidates = 0
    private var deferredOperations = 0
    private var recordingInProgress: Bool {
        mic.isRecording || rightCmdDown || recordingContext != nil || recognizingCandidates > 0
    }
    private func refreshWorkState() {
        guard !mic.isRecording, recordingContext == nil else { return }
        setState(pendingOperations > 0 || selectionPending || deferredOperations > 0 ? .busy : .idle)
    }

    /// Once a second looks whether the next chunk of the take is ready and recognizes it.
    /// The rest is recognized after stop, on the same queue, so after a chunk still running.
    private func recognizeEarly(_ recording: TakeContext, from: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.mic.isRecording, self.recordingContext === recording else { return }
            self.mic.recorded(from: from) { samples, rate, lead in
                self.recognizerQueue.async {
                    if Double(samples.count) / rate > Audio.wholeLimit(recording.early.maxChunk) {
                        do {
                            let tail = Array(Mic.resample(samples, from: rate, to: 16000).dropFirst(lead))
                            try self.loadedRecognizer()?.transcribeNext(tail, into: &recording.early)
                        } catch {
                            // The chunk is not lost: everything after early.end is recognized after stop.
                            NSLog("Гига Писарь: кусок на лету не распознан — \(error)")
                            return
                        }
                        self.scheduleModelUnload()
                    }
                    let end = recording.early.end
                    DispatchQueue.main.async { self.recognizeEarly(recording, from: end) }
                }
            }
        }
    }

    private func prepareTranscription(_ samples: [Float], recording: TakeContext) {
        pendingOperations += 1
        recognizingCandidates += 1
        recording.recognizing = true
        recognizerQueue.async { [weak self] in
            let silent = samples.reduce(Float(0)) { max($0, abs($1)) } <= 0.0015
            var text: String?
            if !silent {
                do {
                    // Already heard while it was being spoken; anew only if some of it was missed.
                    if let heard = recording.live?.finish(expecting: Double(samples.count) / 16000) {
                        text = Recognizer.withoutDashes(heard)
                    } else {
                        text = try self?.loadedRecognizer()?.transcribe(samples: samples, rate: 16000, early: recording.early)
                    }
                }
                catch { NSLog("Гига Писарь: не распознал — \(error)") }
                if let raw = text, Hesitations.enabled { text = Hesitations.removed(raw) }
                self?.scheduleModelUnload()
            }
            recording.live = nil
            let output = text
            var corrected = text
            var dictionaryProblem: String?
            if let raw = text, DictionaryEditor.enabled {
                let (rules, problem) = self?.dictionary.refresh() ?? (ReplacementDictionary().compile(), nil)
                corrected = rules.apply(raw)
                dictionaryProblem = problem
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pendingOperations -= 1
                self.recognizingCandidates -= 1
                recording.recognizing = false
                guard let output, self.recordingStart.acceptTranscription(output) else {
                    self.dropLive(recording)
                    self.refreshWorkState()
                    if silent {
                        Toast.shared.show(L("Микрофон отдал тишину — звук до записи не дошёл",
                                            "The microphone delivered silence — no audio reached the recording"))
                    } else if self.state == .idle, !self.recordingInProgress { self.flashError() }
                    return
                }
                if let body = Brain.cancelledBody(output) {
                    self.dropLive(recording)
                    // Said "Писарь, отмена": paste nothing, but keep the words recoverable.
                    if !body.isEmpty { self.saveDictation(body, take: self.take, audio: samples) }
                    self.refreshWorkState()
                    Toast.shared.show(body.isEmpty
                        ? L("Отменено", "Canceled")
                        : L("Отменено, ничего не вставил. Текст в настройках → Последние диктовки",
                            "Canceled, nothing pasted. The text is in Settings → Recent dictations"))
                    return
                }
                Chips.shared.hide()
                if self.selectionReady != nil { self.notifySavedDictation() }
                self.context.ready = nil
                self.context = recording
                if let problem = dictionaryProblem {
                    Toast.shared.show(L("Словарь не прочитан, работают прежние правила: \(problem)",
                                        "Dictionary not loaded, previous rules stay: \(problem)"))
                }
                self.saveDictation(output, take: self.take, audio: samples)
                let text = corrected ?? output
                if text != output { self.saveDictation(text, take: self.take) }
                // At once, before the next recording can start after it; the Brain's edit comes over it.
                if text.isEmpty {
                    self.dropLive(recording)   // the dictionary cut everything out
                } else if let typed = recording.typed,
                   NSWorkspace.shared.frontmostApplication?.processIdentifier == recording.target {
                    typed.settle(self.spaced(self.simplified(text))) { _ in }
                }
                self.deliverTranscription(text, take: self.take)
            }
        }
    }

    private func deliverTranscription(_ text: String, take current: Int, until: Date = Date().addingTimeInterval(60)) {
                guard self.take == current else { if !text.isEmpty { self.notifySavedDictation() }; return }
                guard Date() < until else { notifySavedDictation(); refreshWorkState(); return }
                if recordingInProgress {
                    deferredOperations += 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        guard let self else { return }
                        self.deferredOperations -= 1
                        self.deliverTranscription(text, take: current, until: until)
                    }
                    return
                }
                guard !text.isEmpty else { refreshWorkState(); flashError(); return }
                if selectionPending {
                    selectionReady = { [weak self] in self?.deliverTranscription(text, take: current, until: until) }
                    return
                }
                guard !selectionFailed else {
                    setState(.idle)
                    if keepOnClipboard {
                        clipboard.paste(text, keepOnClipboard: true, stale: { [weak self] in self?.take != current }, allowed: { false },
                                        action: { _, done in done(false) }, failed: {})
                    }
                    notifySavedDictation(); return
                }
                // Было выделение при нажатии рации? Тогда это команда над ним.
                if self.runSelectionCommand(text) { return }
                // Keep raw text available in the menu even if Brain/clipboard stalls.
                // Обращение «Писарь, …» в конце? Сперва текст идёт в мозг.
                if let (body, cmd) = Brain.parseCommand(text) {
                    guard Brain.shared.ready else {
                        self.setState(.idle)
                        self.paste(text, simplify: true)
                        if Brain.shared.chosenId == nil {
                            Toast.shared.show(L("Похоже на команду Писарю. Включи Мозг: меню Гиги, пункт «Мозг»",
                                                "Sounded like a Pisar command. Turn on the Brain: Giga menu, Brain"))
                        }
                        return
                    }
                    // остаёмся в .busy: точки в строке меню, серая волна — «думаю»
                    self.pendingOperations += 1
                    Brain.shared.transform(body, command: cmd) { out in
                        DispatchQueue.main.async {
                            defer { self.pendingOperations -= 1 }
                            self.saveDictation(out ?? text, take: current)
                            guard self.take == current else { self.notifySavedDictation(); return }
                            self.setState(.idle)
                            if let out {
                                self.paste(out)
                            } else {
                                self.paste(text)
                                Toast.shared.show(Brain.shared.failureText(
                                    L("Писарь не справился — вставил как есть",
                                      "Pisar could not do it — pasted as is")))
                            }
                        }
                    }
                    return
                }
                // "Edit every take": no address needed, the whole take goes through the Brain.
                if Brain.shared.everyTake, Brain.shared.ready, !Brain.shared.tooShortToEdit(text) {
                    self.pendingOperations += 1
                    Brain.shared.transform(text, command: "исправь") { out in
                        DispatchQueue.main.async {
                            defer { self.pendingOperations -= 1 }
                            // The Brain answered the question in the take instead of fixing
                            // it (Windows #13): the take goes in as recognized, the answer
                            // stays in recent dictations.
                            let answered = out.map { BrainCheck.looksLikeAnswer(to: text, result: $0) } ?? false
                            if let out { self.saveDictation(out, take: current) }
                            let final = answered ? text : (out ?? text)
                            self.saveDictation(final, take: current)
                            guard self.take == current else { self.notifySavedDictation(); return }
                            self.setState(.idle)
                            self.paste(final, simplify: true)
                            if out == nil {
                                Toast.shared.show(Brain.shared.failureText(
                                    L("Писарь не справился, вставил как есть",
                                      "Pisar could not do it, pasted as is")))
                            } else if answered {
                                Toast.shared.show(L("Мозг ответил вместо правки, вставил как распознано",
                                                    "The Brain answered instead of editing, pasted as recognized"), seconds: 3)
                            }
                        }
                    }
                    return
                }
                self.setState(.idle)
                self.paste(text, offerChips: true, simplify: true)
    }

    func flashError() {
        // короткая красная вспышка иконки вместо алерта
        statusItem.button?.image = barsImage([13, 4, 13, 4, 13], color: recColor)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            // за эти секунды могла начаться новая запись — её не сбиваем
            guard let self, self.state == .idle else { return }
            self.setState(.idle)
        }
    }

    private func notifySavedDictation() {
        Toast.shared.show(L("Текст готов: меню → Скопировать последнюю диктовку. Автоматически не вставлял.",
                            "Text ready: menu → Copy Last Dictation. Not pasted automatically."))
    }

    /// Терминалы: ⌘Z там не откатывает текст, поэтому подмена другая —
    /// стираем вставленное побуквенно (см. undoInsert), а меню Писаря
    /// одевается в терминальный костюм.
    static let terminalApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "co.zeit.hyper",
        "com.mitchellh.ghostty",
    ]
    var frontIsTerminal: Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        else { return false }
        return App.terminalApps.contains(id)
    }

    /// Нажать клавишу с модификаторами за пользователя (⌘V, ⌘Z…).
    /// Virtual machines and remote desktops forward real key presses to the
    /// guest. A V that only carries the ⌘ flag arrives there as a bare V
    /// (a stray "v" or "м" instead of the text), so press ⌘ as its own key
    /// with short pauses, the way a person does.
    var frontIsVirtualMachine: Bool {
        guard let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { return false }
        return Self.vmBundles.contains(id) || Self.vmBundlePrefixes.contains { id.hasPrefix($0) }
    }
    static let vmBundles: Set<String> = [
        "com.utmapp.UTM", "com.vmware.fusion", "org.virtualbox.app.VirtualBoxVM",
        "org.virtualbox.app.VirtualBox", "com.microsoft.rdc.macos", "com.apple.ScreenSharing",
    ]
    static let vmBundlePrefixes = ["com.parallels."]

    func pressPasteSlowly() {
        syntheticKeyUntil = Date().addingTimeInterval(0.6)
        let src = CGEventSource(stateID: .combinedSessionState)
        func post(_ vk: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
            let e = CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cgSessionEventTap)
            usleep(30_000)
        }
        post(55, true, .maskCommand)   // ⌘ down
        post(9, true, .maskCommand)    // V down
        post(9, false, .maskCommand)   // V up
        post(55, false, [])            // ⌘ up
    }

    func pressKey(_ vk: CGKeyCode, _ flags: CGEventFlags) {
        syntheticKeyUntil = Date().addingTimeInterval(0.4)
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: true)
        down?.flags = flags
        let up = CGEvent(keyboardEventSource: src, virtualKey: vk, keyDown: false)
        up?.flags = flags
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    /// Убрать только что вставленный текст перед подменой. В обычных
    /// полях — откат ⌘Z. В терминале отката нет, а ⌃U работает не везде
    /// (в поле ввода Claude Code — нет), поэтому надёжнее стереть
    /// вставленное побуквенно: Backspace ровно столько раз, сколько
    /// символов вставили. Курсор после вставки стоит в конце — попадаем.
    func undoInsert(chars: Int, done: @escaping (Bool) -> Void = { _ in }) {
        let current = take, target = takeTarget
        var deletionStarted = false
        func interrupted() {
            Toast.shared.show(deletionStarted
                ? L("Откат прерван: прежний текст мог быть стёрт частично. Диктовки — в настройках → Последние диктовки.",
                    "Undo interrupted: previous text may be partly removed. Dictations: Settings → Recent dictations.")
                : L("Откат отменён до удаления. Диктовки — в настройках → Последние диктовки.",
                    "Undo canceled before deletion. Dictations: Settings → Recent dictations."))
            done(false)
        }
        if frontIsTerminal {
            guard chars <= 4000 else { interrupted(); return }
            var remaining = max(0, chars)
            func batch() {
                guard self.take == current, !self.recordingInProgress,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
                      matchesDictationFocus(self.takeFocus, strict: true) else { interrupted(); return }
                if remaining > 0 { deletionStarted = true }
                for _ in 0..<min(25, remaining) { self.pressKey(51, []) }
                remaining -= min(25, remaining)
                if remaining > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.008, execute: batch) }
                else { done(true) }
            }
            batch()
        } else {
            guard !recordingInProgress, NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
                  matchesDictationFocus(takeFocus, strict: true) else { interrupted(); return }
            pressKey(6, .maskCommand) // ⌘Z
            deletionStarted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard self.take == current, !self.recordingInProgress,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
                      matchesDictationFocus(self.takeFocus, strict: true) else { interrupted(); return }
                done(true)
            }
        }
    }

    /// Меню Писаря у точки набора. В терминале — в терминальном костюме.
    func showChipsMenu() {
        let current = take
        let p = typingAnchorIfKnown() ?? NSEvent.mouseLocation
        Chips.shared.show(near: p, terminal: frontIsTerminal) { [weak self] cmd in
            guard self?.take == current else { return }
            self?.applyChip(cmd)
        }
    }

    /// Клик по кнопочке: прогнать вставленное через мозг и подменить
    /// (откатываем свою вставку через ⌘Z и вставляем причёсанное).
    func applyChip(_ command: String) {
        guard let text = lastText else { return }
        let current = take, target = takeTarget
        setState(.busy)
        pendingOperations += 1
        Brain.shared.transform(text, command: command) { [weak self] out in
            DispatchQueue.main.async {
                guard let self else { return }
                defer { self.pendingOperations -= 1 }
                if let out { self.saveDictation(out, take: current) }
                guard self.take == current else {
                    if out != nil { self.notifySavedDictation() }; return
                }
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else {
                    self.setState(.idle)
                    if out != nil { self.notifySavedDictation() }; return
                }
                self.setState(.idle)
                guard let out else {
                    Toast.shared.show(Brain.shared.failureText(
                        L("Писарь не справился — оставил как было",
                          "Pisar could not do it — left it as is")))
                    return
                }
                let original = text
                self.paste(out, replacing: text.count) {
                    // рядом повисает «Вернуть как было» — вдруг не понравилось
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        let p = typingAnchorIfKnown() ?? NSEvent.mouseLocation
                        guard self.take == current else { return }
                        Chips.shared.showRevert(near: p, terminal: self.frontIsTerminal) { [weak self] in
                            guard let self, self.take == current else { return }
                            // считаем по вставленному, а не по ответу мозга:
                            // paste мог дописать пробел, и в терминале мы
                            // стираем ровно столько символов, сколько вставили
                            self.paste(original, replacing: self.lastText?.count ?? out.count) {
                                // вернули — и снова предлагаем команды:
                                // меню живёт до Enter или крестика
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                                    guard self.take == current else { return }
                                    self.showChipsMenu()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// spacing — дописать пробел в конец. Так следующая фраза не слипается
    /// с предыдущей, если диктовать подряд. Выключаем там, где текст встаёт
    /// не в конец, а на место выделенного куска.
    /// Упрощённый синтаксис: одно предложение вставляется как реплика в
    /// переписке — со строчной буквы и без точки в конце. По умолчанию
    /// выключено: в письмах и документах точка нужна.
    var simpleSyntax: Bool {
        get { UserDefaults.standard.bool(forKey: "simpleSyntax") }
        set { UserDefaults.standard.set(newValue, forKey: "simpleSyntax") }
    }

    @objc func toggleSimpleSyntax() {
        simpleSyntax.toggle()
        settingsChanged()
    }

    /// Cut "э-э" and "м-м" out of every take, with the Brain off too (#52). On by default.
    var dropHesitations: Bool { Hesitations.enabled }

    @objc func toggleDropHesitations() {
        Hesitations.enabled.toggle()
        settingsChanged()
    }

    /// Keep each dictation on the clipboard as an ordinary copy instead of giving back what was
    /// there: for virtual machines and remote desktops, where it is pasted by hand. Off by default.
    var keepOnClipboard: Bool {
        get { UserDefaults.standard.bool(forKey: "keepOnClipboard") }
        set { UserDefaults.standard.set(newValue, forKey: "keepOnClipboard") }
    }

    @objc func toggleKeepOnClipboard() {
        keepOnClipboard.toggle()
        settingsChanged()
    }

    /// Paste only where the take started: same app, same focused field. When off, a plain
    /// paste goes wherever the focus is now. Replacing text keeps the check either way. On by default.
    var pasteOnlyIntoOriginal: Bool {
        get { UserDefaults.standard.object(forKey: "pasteOnlyIntoOriginal") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pasteOnlyIntoOriginal") }
    }

    @objc func togglePasteOnlyIntoOriginal() {
        pasteOnlyIntoOriginal.toggle()
        settingsChanged()
    }

    /// Одно ли это предложение. Знак конца внутри текста (а не в самом
    /// конце) значит, что предложений несколько: тогда не трогаем ничего.
    /// Сокращения вроде «т.д.» тоже попадают под это правило — и хорошо,
    /// угадывать за человека не берёмся.
    func simplified(_ text: String) -> String {
        guard simpleSyntax else { return text }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains("\n") else { return text }
        let ends: Set<Character> = [".", "!", "?", "…", ";"]
        guard !t.dropLast().contains(where: { ends.contains($0) }) else { return text }

        var out = t
        // Вопрос и восклицание несут смысл — убираем только точку.
        if out.hasSuffix(".") { out.removeLast() }
        // Аббревиатуру и имя не трогаем: строчной делаем только там, где
        // заглавная стоит просто как начало предложения.
        let firstWord = out.split(separator: " ").first.map(String.init) ?? out
        let allCaps = firstWord.count > 1 && firstWord == firstWord.uppercased()
        if !allCaps, let first = out.first, String(first) != String(first).lowercased() {
            out = String(first).lowercased() + out.dropFirst()
        }
        return out
    }

    /// simplify: only plain dictation goes through «Упрощать синтаксис»; Brain answers,
    /// edits of a selection and «Вернуть как было» are put in exactly as they are.
    /// checkTarget: only into the field where the recording started, whatever «Paste only into the original field» says.
    func paste(_ text: String, offerChips: Bool = false, spacing: Bool = true, simplify: Bool = false,
               checkTarget: Bool = false, replacing: Int? = nil, completion: (() -> Void)? = nil, until: Date = Date().addingTimeInterval(60)) {
        guard Date() < until else { saveDictation(text, take: take); notifySavedDictation(); refreshWorkState(); return }
        if recordingInProgress {
            deferredOperations += 1
            let current = take
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.deferredOperations -= 1
                guard self.take == current else { self.notifySavedDictation(); return }
                self.paste(text, offerChips: offerChips, spacing: spacing, simplify: simplify,
                           checkTarget: checkTarget, replacing: replacing, completion: completion, until: until)
            }
            return
        }
        var text = simplify ? simplified(text) : text
        if spacing { text = spaced(text) }
        saveDictation(text, take: take)
        if let typed = context.typed {
            settle(typed, text, offerChips: offerChips, checkTarget: checkTarget, replacing: replacing,
                   completion: completion, until: until)
            return
        }

        // Вставляем через буфер (быстро и надёжно), но берём его взаймы:
        // прежнее содержимое запоминаем и вернём, как только текст встанет
        // в поле. Если вставить не выйдет — диктовка в буфере и останется,
        // чтобы её можно было вставить самому.
        let current = take
        let target = takeTarget
        let focus = takeFocus
        // Стирание (replacing) в чужом окне снесло бы чужой текст — там сверка остаётся всегда.
        let anywhere = replacing == nil && !checkTarget && !pasteOnlyIntoOriginal
        func atTarget() -> Bool {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == target && matchesDictationFocus(focus)
        }
        func sameTarget() -> Bool { anywhere || atTarget() }
        var interruptedByRecording = false
        func retryAfterRecording() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.take == current else { self.notifySavedDictation(); return }
                self.paste(text, offerChips: offerChips, spacing: false, checkTarget: checkTarget, replacing: replacing,
                           completion: completion, until: until)
            }
        }
        clipboard.paste(text, keepOnClipboard: keepOnClipboard, stale: { [weak self] in self?.take != current }, allowed: { [weak self] in
            guard let self else { return false }
            if self.recordingInProgress { interruptedByRecording = true; return false }
            return self.take == current && sameTarget()
        }, action: { [weak self] isOurs, done in
            guard let self else { done(false); return }
            if self.recordingInProgress { done(true); retryAfterRecording(); return }
            let insert = {
                guard self.take == current, !self.recordingInProgress, sameTarget() else {
                    if replacing == nil && self.take == current && self.recordingInProgress {
                        done(true); retryAfterRecording(); return
                    } else if replacing != nil {
                        Toast.shared.show(L("Старый текст мог быть удалён; вставка остановлена. Новый текст — в меню → Скопировать последнюю диктовку.",
                                            "Previous text may be removed; paste stopped. New text: menu → Copy Last Dictation."))
                    } else { self.notifySavedDictation() }
                    done(true); return
                }
                guard isOurs() else {
                    Toast.shared.show(L("Буфер изменился, вставка остановлена. Прежний текст мог быть удалён при замене; диктовка — в меню → Скопировать последнюю диктовку.",
                                        "Clipboard changed; paste stopped. Previous text may have been removed during replacement; dictation: menu → Copy Last Dictation."))
                    done(false); return
                }
                // Команды из менюшки правят текст по месту начала записи — в другом месте не предлагаем.
                let result = self.finishPaste(offerChips: offerChips && atTarget(), isOurs: isOurs)
                if result { self.lastText = text; completion?() }
                done(result)
            }
            if let replacing, AXIsProcessTrusted() || CGPreflightPostEventAccess() {
                self.undoInsert(chars: replacing) { success in
                    if success { insert() } else { done(true) }
                }
            } else { insert() }
        }, failed: {
            if interruptedByRecording { retryAfterRecording(); return }
            Toast.shared.show(L("Вставка недоступна. Текст сохранён: меню → Скопировать последнюю диктовку.",
                                "Paste unavailable. Text saved: menu → Copy Last Dictation."))
        })
    }

    private func spaced(_ text: String) -> String {
        guard let last = text.last, !last.isWhitespace else { return text }
        return text + " "
    }

    private func draftStays() {
        Toast.shared.show(L("В поле остался черновик: его правили во время диктовки. Готовый текст: меню → Скопировать последнюю диктовку.",
                            "The draft stays in the field: it was edited meanwhile. Final text: menu → Copy Last Dictation."))
    }

    /// The take is not going in: its session is freed and its draft leaves the field.
    private func dropLive(_ recording: TakeContext) {
        recognizerQueue.async { recording.live = nil }
        recording.typed?.settle("") { [weak self] outcome in if outcome == .lost { self?.draftStays() } }
    }

    /// The take is already in the field as a draft: the final text replaces it there, without the clipboard.
    private func settle(_ typed: LiveTyping, _ text: String, offerChips: Bool, checkTarget: Bool, replacing: Int?,
                        completion: (() -> Void)?, until: Date) {
        let recording = context, current = take
        let here = NSWorkspace.shared.frontmostApplication?.processIdentifier == recording.target
            && matchesDictationFocus(recording.focus)
        // Gone to another place, and the text is to go where the cursor is now: the draft leaves the old one.
        let moving = !here && replacing == nil && !checkTarget && !pasteOnlyIntoOriginal
        typed.settle(moving ? "" : text) { [weak self] outcome in
            guard let self, self.take == current, self.context === recording else { return }
            NSLog("Гига Писарь: live text \(outcome), moving \(moving)")
            if moving, outcome == .lost { self.draftStays() }
            if moving || (outcome == .untouched && replacing == nil) {
                recording.typing = .off
                self.paste(text, offerChips: offerChips, spacing: false, checkTarget: checkTarget,
                           replacing: replacing, completion: completion, until: until)
                return
            }
            guard outcome == .done else {
                self.draftStays()
                return
            }
            if self.keepOnClipboard { putDictation(text, on: .general, transient: false) }
            self.lastText = text
            completion?()
            if offerChips, here, Brain.shared.ready, Brain.shared.chipsEnabled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard self?.take == current else { return }
                    self?.showChipsMenu()
                }
            }
        }
    }

    private func finishPaste(offerChips: Bool, isOurs: () -> Bool) -> Bool {
        let current = take

        // Есть ли куда вставлять? Спрашиваем про сам фокус в текстовом поле,
        // а не про координаты каретки: терминалы и Electron часто скрывают,
        // ГДЕ каретка, но поле-то у них есть и ⌘V сработает. Если поля нет —
        // ⌘V всё равно нажмём, но буфер НЕ затираем и подсказываем.
        // Молчание Accessibility — не отказ: в Electron дерево может быть
        // ещё не построено, а ⌘V там прекрасно работает. Ругаемся, только
        // когда точно знаем, что фокус не в тексте.
        let inField = textFocus() != .notField
        // Нажать ⌘V за пользователя можно только с разрешением Accessibility.
        let trusted = AXIsProcessTrusted() || CGPreflightPostEventAccess()
        guard trusted else {
            // Системный промпт «Giga Pisar would like to control this computer…»
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            Toast.shared.show(L("Текст в буфере. Для вставки разреши Giga Pisar Универсальный доступ.",
                                "Text is on the clipboard. Allow Giga Pisar Accessibility access to paste."))
            return false
        }
        guard isOurs() else {
            Toast.shared.show(L("Буфер изменился: вставка остановлена. После замены проверь прежний текст; диктовка сохранена в меню.",
                                "Clipboard changed: paste stopped. Check previous text after replacement; dictation is saved in the menu."))
            return false
        }
        if frontIsVirtualMachine { pressPasteSlowly() } else { pressKey(9, .maskCommand) } // ⌘V
        if inField {
            // Буфер возвращаем человеку. Проверять, дошла ли вставка на самом
            // деле, мы пробовали — по каретке и числу символов в поле, — и от
            // этого пришлось отказаться: Electron (VS Code и плагины в нём)
            // отвечает Accessibility как попало, и проверка объявляла неудачу
            // поверх удавшейся вставки.
            // Менюшка: сырой текст вставлен, предложить причесать.
            // Not in Pisar's own windows: there the text is a setting, not a message.
            let intoOurWindow = NSWorkspace.shared.frontmostApplication?.processIdentifier
                == ProcessInfo.processInfo.processIdentifier
            if offerChips, !intoOurWindow, Brain.shared.ready, Brain.shared.chipsEnabled {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard self?.take == current else { return }
                    self?.showChipsMenu()
                }
            }
        } else {
            Toast.shared.show(L("Курсор был не в тексте — диктовка в буфере, нажми ⌘V",
                                "The cursor wasn't in a text field — your dictation is on the clipboard, press ⌘V"))
        }
        return inField
    }
}

// Предпросмотр окна первого запуска: `Giga --setup-preview`. Полоска
// идёт понарошку, ничего не качается и не меняется — окно можно смотреть,
// пока установленный Писарь работает рядом.
if CommandLine.arguments.contains("--setup-preview") {
    final class SetupPreview: NSObject, NSApplicationDelegate {
        let setup = SetupWindow()
        func applicationDidFinishLaunching(_ n: Notification) {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            setup.show(closable: true)
            setup.state.askMic = { [self] in
                SwiftUI.withAnimation(.easeInOut(duration: 0.18)) {
                    setup.state.micGranted = true
                }
            }
            setup.state.askAX = { [self] in
                // В настоящем приложении тут откроются системные настройки,
                // а доступ появится через несколько секунд ожидания.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [self] in
                    SwiftUI.withAnimation(.easeInOut(duration: 0.18)) {
                        setup.state.axGranted = true
                    }
                }
            }
            setup.state.finish = { [self] in restart() }
            setup.state.openBrain = { NSLog("Гига: тут откроются настройки на «Мозге»") }
            setup.state.onReset = { [self] in restart() }
            restart()
        }

        private var timer: Timer?

        /// Прогнать всё с самого начала: шаг первый, загрузка с нуля,
        /// доступы сброшены.
        private func restart() {
            timer?.invalidate()
            let s = setup.state
            SwiftUI.withAnimation(.easeInOut(duration: 0.3)) {
                s.step = .welcome
                s.ready = false
                s.micGranted = false
                s.axGranted = false
            }
            s.autoSkipped = []
        s.autoAdvancing = false
        s.note = ""
        s.failed = false
        s.tryText = ""
        s.progress = 0
        s.done = 0
        s.total = 0
            s.autoAdvancing = false
            s.progress = 0
            s.done = 0
            s.note = ""
            let total = Int64(SpeechModel.v4.megabytes) * 1_048_576
            s.total = total
            timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { t in
                s.progress = min(1, s.progress + 0.004)
                s.done = Int64(Double(total) * s.progress)
                if s.progress >= 1 {
                    s.note = L("Распаковываю…", "Unpacking…")
                    t.invalidate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        SwiftUI.withAnimation(.easeInOut(duration: 0.3)) { s.ready = true }
                    }
                }
            }
        }
    }
    let app = NSApplication.shared
    let delegate = SetupPreview()
    app.delegate = delegate
    app.run()
    exit(0)
}

// Diagnostics: `Giga --brain-test in.txt` runs the saved Brain settings on the text
// ("… Писарь, <command>" or plain text as "исправь") and prints the answer.
DictationClipboard.runReaderIfRequested()
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--brain-test" {
    let input = ((try? String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !input.isEmpty, Brain.shared.ready else {
        print("brain-test: empty input or the Brain is not set up (choice: \(Brain.shared.chosenId ?? "off"))")
        exit(2)
    }
    let parsed = Brain.parseCommand(input)
    let started = Date()
    var result: String?
    var finished = false
    Brain.shared.transform(parsed?.body ?? input, command: parsed?.command ?? "исправь") { out in
        result = out
        finished = true
    }
    while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    let ms = Int(Date().timeIntervalSince(started) * 1000)
    print("brain=\(Brain.shared.chosenId ?? "off") command=\(parsed?.command ?? "(every take)") ms=\(ms)")
    print(result ?? "FAILED: \(Brain.shared.failureText("no answer"))")
    Brain.shared.stopServer()
    exit(result == nil ? 1 : 0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory) // без иконки в доке
app.run()
