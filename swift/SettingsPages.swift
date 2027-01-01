// Страницы настроек: что показывает каждый раздел. Сами настройки живут
// там же, где и раньше (App, Brain, UserDefaults) — здесь только вид.

import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

private func sys(_ c: NSColor) -> Color { Color(nsColor: c) }

// MARK: основные

struct GeneralPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let app = model.app
        VStack(spacing: 18) {
            SettingsCard {
                SettingsRow(icon: "globe", color: sys(.systemBlue),
                            title: L("Язык приложения", "App Language")) {
                    Picker("", selection: Binding(
                        get: { UserDefaults.standard.string(forKey: "uiLang") ?? "auto" },
                        set: { id in model.act { app.selectLang(id) } })) {
                        Text(L("Как в системе", "Same as System")).tag("auto")
                        Text("Русский").tag("ru")
                        Text("English").tag("en")
                    }
                    .labelsHidden().fixedSize()
                }
            }

            SettingsCard {
                SettingsRow(icon: "power", color: sys(.systemGreen),
                            title: L("Запускать при входе в систему", "Open at Login")) {
                    Toggle("", isOn: Binding(get: { SMAppService.mainApp.status == .enabled },
                                             set: { _ in model.act { app.toggleLogin() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }

            SettingsCard {
                SettingsRow(icon: "lock.shield.fill", color: sys(.systemTeal),
                            title: L("Доступы", "Permissions"),
                            subtitle: L("Микрофон и вставка текста", "Microphone and text insertion")) {
                    Button(L("Открыть…", "Open…")) { app.showPermissions() }
                }
            }

            // Last and apart: almost nobody needs it, and it is not to be switched on in passing.
            SettingsGroup(L("Для опытных", "Advanced")) {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRow(icon: "exclamationmark.triangle.fill", color: sys(.systemYellow),
                                title: L("Управление из командной строки", "Control from the Command Line"),
                                subtitle: L("Позволяет запускать и останавливать запись и получать текст последней диктовки командой pisar-cli. Удобно для своих сочетаний клавиш и скриптов.",
                                            "Lets the pisar-cli command start and stop a recording and get the text of the last dictation. Handy for your own shortcuts and scripts.")) {
                        Toggle("", isOn: Binding(get: { app.commandLineControl },
                                                 set: { on in model.act { app.askCommandLineControl(on) } }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }
                    Text(L("Пока это включено, любая программа на вашем маке может включить запись и прочитать распознанный текст без отдельного разрешения на микрофон. Включайте, только если пользуетесь pisar-cli и доверяете программам, которые у вас установлены.",
                           "While this is on, any program on your Mac can start a recording and read the recognized text without a microphone permission of its own. Turn it on only if you use pisar-cli and trust the programs you have installed."))
                        .font(.callout)
                        .foregroundStyle(sys(.systemOrange))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 49)   // row padding 16 + icon 22 + gap 11
                        .padding(.trailing, 16)
                        .padding(.bottom, 10)
                }
            }
        }
    }
}

// MARK: диктовка

struct DictationPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let app = model.app
        VStack(spacing: 18) {
            // Сцена — отдельной карточкой без заголовка: она не настройка,
            // а картинка к ней.
            SettingsCard {
                // Поля внутри карточки держит сама камера, а не отступ:
                // сцена занимает её целиком, клавиатура в кадре — 88 pt
                // из 120, то есть по 16 сверху и снизу.
                KeyboardView(hotkeyId: chosenHotkeyId())
                    .frame(height: 120)
            }

            SettingsGroup(L("Клавиша диктовки", "Dictation Key")) {
                KeyPicker(chosen: chosenHotkeyId(), customTitle: customHotkey()?.title, allowCustom: true) { id in
                    model.act { app.selectHotkey(id) }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 16)
                if chosenHotkeyId() == "custom" {
                    // Any key with modifiers (#43): Logitech and the like do not tell a right ⌘
                    // from a left one, so a mouse button can only send an ordinary combination.
                    HotkeyRecorder(current: customHotkey()?.title,
                                   onRecord: { code, modifiers, name in
                                       model.act { app.setCustomHotkey(code: code, modifiers: modifiers, name: name) }
                                   },
                                   onCapturing: { app.capturingHotkey = $0 })
                        .frame(height: 40)
                        .padding(.horizontal, 16)
                    Text(L("Любая клавиша вместе с ⌘, ⌥, ⌃ или ⇧, или одна клавиша F1–F19. Пока сочетание зажато, идёт запись. Его можно назначить на кнопку мыши в её программе.",
                           "Any key together with ⌘, ⌥, ⌃ or ⇧, or a single F1–F19 key. The recording runs while the combination is held. It can be assigned to a mouse button in the mouse software."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 4)
                }
                // How to back out of a take (#19): nobody finds Esc on their own.
                Text(L("Передумал во время диктовки: нажми Esc, ничего не вставится. Или скажи в конце «Писарь, отмена».",
                       "Changed your mind while dictating: press Esc and nothing is pasted. Or say “Писарь, отмена” at the end."))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                if currentHotkey().id == "rctrl" {
                    // Клавиши нет ни на встроенной клавиатуре, ни на Magic
                    // Keyboard без блока цифр — на сцене её и не покажешь.
                    Text(L("Правый ⌃ есть только на широких клавиатурах Apple с блоком цифр.",
                           "A right ⌃ exists only on full-size Apple keyboards with a numeric keypad."))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }

            MicCard(model: model)

            SettingsGroup(L("Последние диктовки", "Recent Dictations")) {
                SettingsRow(icon: "clock.arrow.circlepath", color: sys(.systemIndigo),
                            title: L("Помнить последние диктовки", "Remember Recent Dictations"),
                            subtitle: L("До 20 последних, только пока Писарь запущен. На диск не пишутся. Пригодятся, если текст не вставился. Если выключить, Писарь помнит только последнюю, для пункта «Скопировать последнюю диктовку».",
                                        "Up to 20, only while Pisar is running. Never written to disk. Handy when a text did not get pasted. When off, Pisar keeps only the latest one, for Copy Last Dictation.")) {
                    Toggle("", isOn: Binding(get: { model.app.rememberDictations },
                                             set: { _ in model.act { app.toggleRememberDictations() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "list.bullet.rectangle", color: sys(.systemGray),
                            title: L("Сейчас в памяти: \(model.app.recentDictationCount)", "In memory now: \(model.app.recentDictationCount)"),
                            subtitle: L("Посмотреть их или стереть все сразу.", "View them or erase them all at once.")) {
                    HStack(spacing: 6) {
                        Button(L("Показать…", "Show…")) { app.showLastDictation() }
                        Button(L("Стереть", "Erase")) { model.act { app.clearDictations() } }
                    }
                    .disabled(model.app.recentDictationCount == 0)
                }
            }

            SettingsCard {
                SettingsRow(icon: "lock.fill", color: sys(.systemBlue),
                            title: L("Запись без удержания", "Hands-Free Recording"),
                            subtitle: L("Дважды быстро нажми \(hotkeyInText()), и запись пойдёт сама, держать клавишу не нужно. Удобно для длинного текста. Остановить: нажать \(hotkeyInText()) ещё раз, отменить: Esc. Пока запись идёт сама, на волне видны замочек и время. Через 10 минут запись остановится сама.",
                                        "Quickly double-press \(hotkeyInText()) and the recording keeps going on its own, no need to hold the key. Handy for long text. Press \(hotkeyInText()) again to stop, Esc to cancel. While it runs on its own, the wave shows a lock and the time. It stops by itself after 10 minutes.")) {
                    Toggle("", isOn: Binding(get: { model.app.handsFree },
                                             set: { _ in model.act { app.toggleHandsFree() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "textformat.size.smaller", color: sys(.systemBrown),
                            title: L("Упрощать синтаксис", "Simplify Punctuation"),
                            subtitle: L("Если надиктовано одно предложение — вставлять его со строчной буквы и без точки в конце, как реплику в переписке.",
                                        "When the take is a single sentence, insert it in lowercase and without the final period, like a line in a chat.")) {
                    Toggle("", isOn: Binding(get: { model.app.simpleSyntax },
                                             set: { _ in model.act { app.toggleSimpleSyntax() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "scissors", color: sys(.systemPink),
                            title: L("Убирать «э-э» и «м-м»", "Remove “Uh” and “Um”"),
                            subtitle: L("Вырезает из диктовки звуки-запинки: «э-э», «а-а», «м-м». Работает на самом маке, без Мозга и без интернета.",
                                        "Cuts hesitation sounds like «э-э», «а-а», «м-м» out of the take. Works on the Mac itself, without the Brain and offline.")) {
                    Toggle("", isOn: Binding(get: { model.app.dropHesitations },
                                             set: { _ in model.act { app.toggleDropHesitations() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "doc.on.clipboard", color: sys(.systemTeal),
                            title: L("Оставлять надиктованное в буфере", "Keep Dictation on the Clipboard"),
                            subtitle: L("Текст вставляется как обычно и остаётся в буфере обмена. Удобно для виртуальных машин и удалённых рабочих столов: вставить его там через ⌘V.",
                                        "The text is inserted as usual and stays on the clipboard. Handy for virtual machines and remote desktops: paste it there with ⌘V.")) {
                    Toggle("", isOn: Binding(get: { model.app.keepOnClipboard },
                                             set: { _ in model.act { app.toggleKeepOnClipboard() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "scope", color: sys(.systemIndigo),
                            title: L("Вставлять только в исходное поле", "Paste Only into the Original Field"),
                            subtitle: L("Если сменить программу или поле, пока идёт диктовка, текст не вставится, а останется в меню → Скопировать последнюю диктовку. Выключи, чтобы вставлять туда, где курсор сейчас.",
                                        "If you switch to another app or field while dictating, the text is not pasted and stays in the menu → Copy Last Dictation. Turn off to paste wherever the cursor is now.")) {
                    Toggle("", isOn: Binding(get: { model.app.pasteOnlyIntoOriginal },
                                             set: { _ in model.act { app.togglePasteOnlyIntoOriginal() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "music.note.slash", color: sys(.systemRed),
                            title: L("Приглушать звук во время диктовки", "Mute Sound While Dictating"),
                            subtitle: L("Громкость вернётся сама, как только отпустишь клавишу.",
                                        "The volume comes back as soon as you release the key.")) {
                    Toggle("", isOn: Binding(get: { Sound.muteWhileDictating },
                                             set: { _ in model.act { app.toggleHush() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                RowDivider()
                SettingsRow(icon: "ear", color: sys(.systemOrange),
                            title: L("Модель распознавания", "Speech Model"),
                            subtitle: SpeechModelText.about(speechModelInUse())) {
                    // Stays while the person is on v3: the offer window comes only once.
                    if speechModelInUse() == .v3 {
                        Text(L("есть новая", "new one out"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(Color(nsColor: .systemOrange)))
                    }
                    Picker("", selection: Binding(get: { speechModelInUse()?.id ?? SpeechModel.v4.id },
                                                  set: { id in
                                                      guard let picked = SpeechModel.all.first(where: { $0.id == id }),
                                                            picked != speechModelInUse() else { return }
                                                      model.act { app.useSpeechModel(picked) }
                                                  })) {
                        ForEach(SpeechModel.all.reversed(), id: \.id) { Text($0.title).tag($0.id) }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                if speechModelInUse() == .tiny {
                    RowDivider()
                    SettingsRow(icon: "character.cursor.ibeam", color: sys(.systemBlue),
                                title: L("Печатать сразу в поле", "Type Right into the Field"),
                                subtitle: L("Слова появляются в поле, пока ты говоришь, и уточняются на ходу. Где так нельзя, например в терминале, они видны рядом с волной, а текст встаёт в конце.",
                                            "The words appear in the field while you speak and get refined on the way. Where that is not possible, such as in a terminal, they are shown by the wave, and the text goes in at the end.")) {
                        Toggle("", isOn: Binding(get: { model.app.typeIntoField },
                                                 set: { on in model.act { app.typeIntoField = on } }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }
                }
                RowDivider()
                SettingsRow(icon: "bolt.fill", color: sys(.systemYellow),
                            title: L("Распознавание на лету", "Recognize While Speaking"),
                            subtitle: L("Длинная диктовка распознаётся по частям, пока ты говоришь, и после остановки ждать остаётся только последнюю часть. Короткие диктовки работают как раньше. TinyASR это не нужно: она и так слушает, пока ты говоришь.",
                                        "A long take is recognized in parts while you speak, so after you stop only the last part is left to wait for. Short takes work as before. TinyASR does not need it: it listens while you speak anyway.")) {
                    Toggle("", isOn: Binding(get: { model.app.recognizeWhileSpeaking },
                                             set: { _ in model.act { app.toggleRecognizeWhileSpeaking() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
                if model.app.recognizeWhileSpeaking {
                    RowDivider()
                    SettingsRow(icon: "ruler", color: sys(.systemYellow),
                                title: L("Длина куска", "Chunk Length"),
                                subtitle: L("Короче кусок — меньше ждать после остановки, особенно когда Mac загружен. Слишком короткий может чуть ухудшить пунктуацию на стыках.",
                                            "A shorter chunk means less waiting after you stop, especially when the Mac is busy. Too short may slightly hurt punctuation where chunks meet.")) {
                        // No step: on macOS it draws a tick for every second.
                        Slider(value: Binding(get: { Double(model.app.earlyChunkSeconds) },
                                              set: { value in
                                                  let seconds = Int(value.rounded())
                                                  guard seconds != model.app.earlyChunkSeconds else { return }
                                                  model.act { app.earlyChunkSeconds = seconds }
                                              }),
                               in: Double(App.earlyChunkRange.lowerBound)...Double(App.earlyChunkRange.upperBound))
                            .labelsHidden().controlSize(.small).frame(width: 150)
                            .accessibilityLabel(L("Длина куска", "Chunk Length"))
                        Text(L("\(model.app.earlyChunkSeconds) с", "\(model.app.earlyChunkSeconds) s"))
                            .monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                }
                RowDivider()
                SettingsRow(icon: "memorychip", color: sys(.systemGreen),
                            title: L("Выгружать модель из памяти", "Unload the Model from Memory"),
                            subtitle: L("Через 5 минут без диктовки или когда памяти мало. Освобождает сотни мегабайт. Следующая диктовка загрузит модель заново, и текст появится чуть позже.",
                                        "After 5 minutes without dictation, or when memory runs low. Frees hundreds of megabytes. The next dictation loads the model again, so the text appears a little later.")) {
                    Toggle("", isOn: Binding(get: { model.app.unloadModel },
                                             set: { _ in model.act { app.toggleUnloadModel() } }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }
        }
    }
}

struct MicCard: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let devices = Mic.inputDevices()
        let preferred = Mic.preferredInputs
        let active = Mic.preferredInput(preferred, available: devices)
        let addable = devices.filter { d in !preferred.contains { $0.uid == d.uid } }
        SettingsGroup(L("Порядок микрофонов", "Microphone Order"), trailing: {
            Menu(L("Добавить", "Add")) {
                Section(L("Подключены, не в списке", "Connected, not in the list")) {
                    ForEach(addable, id: \.uid) { d in
                        Button(d.name) { model.act {
                            Mic.preferredInputs = Mic.preferredInputs + [Mic.PreferredInput(uid: d.uid, name: d.name)]
                        } }
                    }
                }
            }
            .fixedSize()
            .disabled(addable.isEmpty)
        }, footer: {
            Text(preferred.isEmpty
                 ? L("Добавь микрофоны кнопкой «Добавить». Пока список пуст, Писарь пишет с системного входа.",
                     "Add microphones with the Add button. While the list is empty, Pisar records from the system input.")
                 : L("Перетащи строку, чтобы поменять порядок. Писарь пишет с первого подключённого.",
                     "Drag a row to change the order. Pisar records from the first connected one."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }) {
            ForEach(preferred) { entry in
                let connected = devices.contains { $0.uid == entry.uid }
                MicListRow(title: entry.name,
                           subtitle: connected ? nil : L("Не подключён", "Not connected"),
                           dimmed: !connected) {
                    RowIcon(systemName: "mic.fill",
                            backgroundColor: connected ? sys(.systemOrange) : sys(.systemGray),
                            sideLength: 22, reservesHeight: true)
                } trailing: {
                    HStack(spacing: 10) {
                        if active?.uid == entry.uid { ActiveMark() }
                        Button { model.act {
                            Mic.preferredInputs = Mic.preferredInputs.filter { $0.uid != entry.uid }
                        } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help(L("Убрать из списка", "Remove from the list"))
                    }
                }
                // Порядок меняют, перетаскивая саму строку: ручки нет,
                // как в списках системных настроек.
                .contentShape(Rectangle())
                .onDrag {
                    dragging = entry.uid
                    return NSItemProvider(object: entry.uid as NSString)
                }
                .onDrop(of: [.text], delegate: MicDrop(target: entry.uid, dragging: $dragging) { from, to in
                    model.act {
                        var list = Mic.preferredInputs
                        guard let i = list.firstIndex(where: { $0.uid == from }),
                              let j = list.firstIndex(where: { $0.uid == to }) else { return }
                        list.move(fromOffsets: IndexSet(integer: i), toOffset: j > i ? j + 1 : j)
                        Mic.preferredInputs = list
                    }
                })
                RowDivider()
            }
            // Запасной вход — всегда последним: его нельзя убрать или сдвинуть,
            // зато видно, куда пойдёт запись, когда из списка никого нет.
            MicListRow(title: L("Системный вход", "System Input"),
                       subtitle: preferred.isEmpty ? nil : L("Если из списка никого нет",
                                                             "When none in the list is connected")) {
                RowIcon(systemName: "slider.horizontal.3", backgroundColor: sys(.systemGray),
                        sideLength: 22, reservesHeight: true)
            } trailing: {
                if active == nil { ActiveMark() }
            }
        }
    }

    @State private var dragging: String?
}

/// Пока строку тащат, список перестраивается сразу, как она наезжает
/// на другую, — бросить её остаётся только формальностью.
private struct MicDrop: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let move: (_ from: String, _ to: String) -> Void

    func dropEntered(info: DropInfo) {
        guard let from = dragging, from != target else { return }
        move(from, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

/// Строка списка микрофонов: геометрия как у SettingsRow, но имя
/// неподключённого тусклое, а не вся строка.
private struct MicListRow<Leading: View, Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var dimmed = false
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 11) {
                leading.frame(width: 22, height: 22)
                Text(title).foregroundStyle(dimmed ? .secondary : .primary)
                Spacer(minLength: 12)
                trailing
            }
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 33)   // колонка 22 + просвет 11
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }
}

/// Пометка «с этого сейчас пишем»: зелёная капсула с точкой.
private struct ActiveMark: View {
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(sys(.systemGreen)).frame(width: 6, height: 6)
            Text(L("Сейчас", "Active"))
        }
        .font(.caption)
        .foregroundStyle(sys(.systemGreen))
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(sys(.systemGreen).opacity(0.16)))
    }
}

// MARK: волна голоса

struct WavePage: View {
    @ObservedObject var model: SettingsModel

    /// Куда вернуться, когда волну включают обратно.
    @AppStorage("waveLastChoice") private var lastChoice = "cursor"

    var body: some View {
        let app = model.app
        let on = app.waveChoice != "off"
        VStack(spacing: 18) {
            SettingsCard {
                SettingsRow(icon: "waveform", color: sys(.systemIndigo),
                            title: L("Волна голоса", "Voice Wave"),
                            subtitle: L("Полоска со столбиками скачет в такт голосу: видно, что Писарь слышит.",
                                        "A bar of columns jumps along with your voice, so you can see that Pisar hears you.")) {
                    Toggle("", isOn: Binding(get: { on }, set: { want in
                        guard want != on else { return }
                        model.act { app.selectWave(want ? lastChoice : "off") }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }

            if on {
                SettingsCard {
                    WavePicker(choice: app.waveChoice) { id in
                        lastChoice = id
                        model.act { app.selectWave(id) }
                    }
                    .padding(16)
                }

            }
        }
    }
}

// MARK: мозг

struct BrainPage: View {
    @ObservedObject var model: SettingsModel

    /// Куда вернуться, когда Мозг включают обратно.
    @AppStorage("brainLastChoice") private var lastChoice = "qwen"
    @State private var editingPrompt = false
    @State private var editingChips = false

    var body: some View {
        let app = model.app
        let b = Brain.shared
        let on = b.chosenId != nil
        VStack(spacing: 18) {
            SettingsCard {
                SettingsRow(icon: "brain.head.profile", color: sys(.systemPurple),
                            title: L("Мозг", "The Brain"),
                            subtitle: L("Нейросеть правит надиктованное по команде «Писарь, …». Без обращения текст вставляется сразу.",
                                        "An AI model edits the dictation on a “Pisar, …” command. Without the address the text goes in at once.")) {
                    Toggle("", isOn: Binding(get: { on }, set: { want in
                        // Свитч иногда пишет в привязку то же значение, что
                        // и читает; без этой проверки такой «пустой» вызов
                        // сбрасывал выбор на запомненный.
                        guard want != on else { return }
                        model.act { app.chooseBrain(want ? lastChoice : "off") }
                    }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                }
            }

            if on {
                SettingsGroup(L("Где думает", "Runs On")) {
                    Button(L("Как пользоваться…", "How to Use It…")) { app.showBrainHelp() }
                        .buttonStyle(.link)
                        .font(.system(size: 12))
                } content: {
                    BrainPicker(chosen: b.chosenId ?? "") { id in
                        lastChoice = id
                        model.act { app.chooseBrain(id) }
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 16)
                    Divider().padding(.horizontal, 16)
                    Text(BrainAdvice.describe(b.chosenId ?? "off"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }

                if let m = b.chosenModel, !b.downloaded(m) {
                    let loading = b.downloadingId == m.id
                    SettingsCard {
                        SettingsRow(icon: "arrow.down.circle.fill", color: sys(.systemBlue),
                                    title: L("\(m.name) ещё не скачана", "\(m.name) is not downloaded yet"),
                                    subtitle: L("Весит \(m.sizeText). Пока её нет, Мозг не работает.",
                                                "It weighs \(m.sizeText). Until it is here the Brain does nothing.")) {
                            if loading {
                                Button(L("Стоп", "Stop")) { model.act { b.cancelDownload() } }
                            } else {
                                Button(L("Скачать", "Download")) { model.act { app.downloadBrain(m.id) } }
                            }
                        }
                        if loading {
                            RowDivider()
                            VStack(alignment: .leading, spacing: 6) {
                                ProgressView(value: Double(b.downloadPercent), total: 100)
                                HStack {
                                    Text(progressText(b))
                                    Spacer(minLength: 12)
                                    Text("\(b.downloadPercent)%")
                                }
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            }
                            // Ровно под названием строки: 16 отступа
                            // карточки + значок 22 + просвет 11.
                            .padding(.leading, 49)
                            .padding(.trailing, 16)
                            .padding(.vertical, 10)
                        }
                    }
                }

                if b.usesServer {
                    CloudBrainView(state: model.cloud)
                }

                // Пока модели нет на диске (или облако не настроено),
                // этим настройкам нечем управлять — не показываем их
                // вовсе, вместо ряда серых строк.
                if b.ready {
                    SettingsCard {
                        SettingsRow(icon: "wand.and.stars", color: sys(.systemPink),
                                    title: L("Править на лету", "Edit on the Fly"),
                                    subtitle: L("Нейросеть причёсывает каждую диктовку сама, без команды «Писарь, …»",
                                                "The model tidies every take by itself, no “Pisar, …” needed")) {
                            Toggle("", isOn: Binding(get: { b.everyTake },
                                                     set: { _ in model.act { app.toggleEveryTake() } }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }
                        RowDivider()
                        if b.everyTake {
                            SettingsRow(icon: "hare.fill", color: sys(.systemGreen),
                                        title: L("Короткие без правки", "Short Takes as Dictated"),
                                        subtitle: L("Диктовка короче \(Brain.skipShortWords) слов вставляется сразу и никуда не отправляется. Команды после слова «Писарь» выполняются всегда.",
                                                    "A take shorter than \(Brain.skipShortWords) words goes in at once and is sent nowhere. Commands after “Pisar” always run.")) {
                                Toggle("", isOn: Binding(get: { b.skipShort },
                                                         set: { _ in model.act { app.toggleSkipShort() } }))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                            }
                            RowDivider()
                        }
                        SettingsRow(icon: "text.cursor", color: sys(.systemOrange),
                                    title: L("Править выделенный текст", "Edit Selected Text"),
                                    subtitle: L("Выдели текст в любой программе, зажми клавишу и скажи, что с ним сделать: «сделай короче», «переведи на английский». ⌘Z вернёт как было.",
                                                "Select text in any app, hold the key and say what to do with it: “make it shorter”, “translate to English”. ⌘Z brings it back.")) {
                            Toggle("", isOn: Binding(get: { b.onSelection },
                                                     set: { _ in model.act { app.toggleEditSelection() } }))
                                .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        }
                        RowDivider()
                        SettingsRow(icon: "ellipsis.bubble.fill", color: sys(.systemBlue),
                                    title: L("Команды", "Commands"),
                                    subtitle: L("Как просить правку: кнопками в менюшке, которая всплывает после вставки, или голосом — «…Писарь, исправь».",
                                                "How to ask for an edit: buttons in a menu that pops up after the paste, or by voice — “…Pisar, fix this”.")) {
                            Picker("", selection: Binding(get: { b.chipsEnabled },
                                                          set: { on in model.act { app.setChipsMenu(on) } })) {
                                Text(L("Менюшка у курсора", "A Menu at the Cursor")).tag(true)
                                Text(L("Только голосом", "Voice Only")).tag(false)
                            }
                            .labelsHidden().fixedSize()
                        }
                    }

                    // Optional: nobody has to touch these, defaults work as before.
                    SettingsCard {
                        SettingsRow(icon: "text.quote", color: sys(.systemGray),
                                    title: L("Инструкция для Мозга", "Instruction for the Brain"),
                                    subtitle: Brain.customPrompt == nil
                                        ? L("Стандартная: убрать слова-паразиты и повторы, расставить знаки. Можно посмотреть и написать свою.",
                                            "Standard: remove filler words and repeats, fix punctuation. You can view it and write your own.")
                                        : L("Своя.", "Your own.")) {
                            Button(L("Изменить…", "Edit…")) { editingPrompt = true }
                        }
                        if b.chipsEnabled {
                            RowDivider()
                            SettingsRow(icon: "list.number", color: sys(.systemGray),
                                        title: L("Пункты менюшки", "Menu Items"),
                                        subtitle: Chips.all.map(\.title).joined(separator: " · ")) {
                                Button(L("Изменить…", "Edit…")) { editingChips = true }
                            }
                        }
                    }
                    .sheet(isPresented: $editingPrompt, onDismiss: { model.bump() }) { PromptSheet() }
                    .sheet(isPresented: $editingChips, onDismiss: { model.bump() }) { ChipsSheet() }
                }
            }

            // Освободить место: модели весят гигабайтами, а удалить
            // скачанную больше негде. Секция внизу и не зависит от того,
            // включён ли Мозг: место занято в любом случае.
            let onDisk = BRAIN_MODELS.filter { b.downloaded($0) }
            if !onDisk.isEmpty {
                SettingsGroup(L("Место на диске", "Disk Space")) {
                    ForEach(Array(onDisk.enumerated()), id: \.element.id) { pair in
                        if pair.offset > 0 { RowDivider() }
                        SettingsRow(icon: "internaldrive.fill", color: sys(.systemGray),
                                    title: pair.element.name,
                                    subtitle: L("Занимает \(sizeText(b, pair.element)) на диске.",
                                                "Takes \(sizeText(b, pair.element)) on disk.")) {
                            Button(L("Удалить…", "Delete…")) {
                                model.act { app.deleteBrainModel(pair.element.id) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func sizeText(_ b: Brain, _ m: BrainModel) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: b.fileSize(m))
    }

    /// «2,1 из 6,5 ГБ» — понятнее голых процентов.
    private func progressText(_ b: Brain) -> String {
        guard b.downloadTotalBytes > 0 else { return L("Считаю размер…", "Sizing it up…") }
        let f = ByteCountFormatter()
        f.countStyle = .file
        let done = f.string(fromByteCount: b.downloadedBytes)
        let total = f.string(fromByteCount: b.downloadTotalBytes)
        return L("\(done) из \(total)", "\(done) of \(total)")
    }
}

/// Где думает Мозг — картинками, как выбор клавиши: значки моделей
/// узнаются быстрее, чем их названия.
struct BrainPicker: View {
    let chosen: String
    let pick: (String) -> Void

    private static let places: [(id: String, asset: String, width: CGFloat, height: CGFloat)] = [
        ("gigachat", "brain-gigachat", 48, 48),
        ("qwen", "brain-qwen", 49, 48),
        (BrainServer.id, "brain-cloud", 63, 42),
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Self.places, id: \.id) { place in
                let on = place.id == chosen
                VStack(spacing: 6) {
                    Image(place.asset)
                        .resizable()
                        .frame(width: place.width, height: place.height)
                        .frame(height: 48)
                    Image(systemName: on ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(on ? Color.accentColor : Color.secondary)
                    Text(title(place.id))
                        .font(.system(size: 11, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { pick(place.id) }
            }
        }
    }

    private func title(_ id: String) -> String {
        if id == BrainServer.id { return L("В облаке", "In the Cloud") }
        return BRAIN_MODELS.first { $0.id == id }?.name ?? id
    }
}

// MARK: о программе

struct AboutPage: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let app = model.app
        VStack(spacing: 18) {
            SettingsCard {
                SettingsRow(icon: "app.badge.fill", color: sys(.systemBlue),
                            title: L("Гига Писарь \(APP_VERSION)", "Giga Pisar \(APP_VERSION)"),
                            subtitle: updateNote) {
                    if SelfUpdate.inProgress, let v = SelfUpdate.version {
                        Text(L("Качаю \(v)…", "Downloading \(v)…")).foregroundStyle(.secondary)
                    } else if let v = app.updateAvailable {
                        Button(L("Обновить до \(v)", "Update to \(v)")) { app.startSelfUpdate() }
                    } else {
                        Button(L("Проверить", "Check")) { app.checkUpdatesManual() }
                    }
                }
                RowDivider()
                SettingsRow(icon: "square.and.arrow.up.fill", color: sys(.systemGreen),
                            title: L("Рассказать другу", "Tell a Friend")) {
                    Button(L("Поделиться…", "Share…")) { app.shareApp() }
                }
            }

            SettingsCard {
                SettingsRow(icon: "safari.fill", color: sys(.systemBlue),
                            title: "gigapisar.github.io") {
                    Button(L("Открыть", "Open")) {
                        NSWorkspace.shared.open(URL(string: "https://gigapisar.github.io")!)
                    }
                }
                RowDivider()
                SettingsRow(icon: "chevron.left.forwardslash.chevron.right", color: sys(.systemGray),
                            title: L("Исходный код", "Source Code")) {
                    Button(L("Открыть", "Open")) {
                        NSWorkspace.shared.open(URL(string: "https://github.com/moznoazachem/giga-pisar")!)
                    }
                }
                RowDivider()
                SettingsRow(icon: "doc.text.fill", color: sys(.systemGray),
                            title: L("Лицензии", "Licenses"),
                            subtitle: L("Распознавание: GigaAM, TinyASR от Telegram, Silero VAD",
                                        "Speech recognition: GigaAM, TinyASR by Telegram, Silero VAD")) {
                    Button(L("Открыть", "Open")) {
                        NSWorkspace.shared.open(URL(string: "https://github.com/moznoazachem/giga-pisar/blob/main/THIRD_PARTY.md")!)
                    }
                }
            }
        }
    }

    private var updateNote: String {
        if let v = model.app.updateAvailable {
            return L("Доступна версия \(v)", "Version \(v) is available")
        }
        return L("Обновления проверяются сами раз в несколько часов",
                 "Updates are checked automatically every few hours")
    }
}


/// Где показывать волну — картинками, как выбор оформления в системных
/// настройках: словами это место на экране не объяснишь. Картинки идут
/// под названием во всю ширину карточки — так они крупнее и видно, что
/// на них нарисовано.
struct WavePicker: View {
    let choice: String
    let pick: (String) -> Void

    private static let options = [
        ("cursor", "wave-cursor"), ("bottom", "wave-bottom"),
    ]

    var body: some View {
        // Ширину делят поровну три колонки, картинка занимает свою целиком —
        // просветы между ними тянутся сами, под ширину окна.
        HStack(alignment: .top, spacing: 12) {
            ForEach(Self.options, id: \.0) { id, asset in
                let chosen = id == choice
                VStack(spacing: 6) {
                    // Свой размер, один к одному: картинки нарисованы
                    // под @2x (368×238 точек = 184×119 пунктов), и любое
                    // растягивание тут же видно мылом.
                    Image(asset)
                        .resizable()
                        .frame(width: 184, height: 119)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    // Выбор показывает радиокнопка под картинкой: обводка
                    // спорила бы с тем, что на картинке нарисовано.
                    Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                    Text(title(id))
                        .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                        .foregroundStyle(chosen ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { pick(id) }
            }
        }
        .padding(.top, 4)
    }

    private func title(_ id: String) -> String {
        id == "bottom" ? L("Внизу экрана", "Bottom of Screen") : L("У курсора", "Near Cursor")
    }
}


/// Какой клавишей диктовать — картинками самих клавиш: так видно, что
/// нажимать, не разбирая значки ⌘ и ⌥ в строке списка.
/// The id Settings shows as chosen: "custom" even before a combination is recorded,
/// while currentHotkey() already falls back to right ⌘.
func chosenHotkeyId() -> String {
    UserDefaults.standard.string(forKey: "hotkey") ?? "rcmd"
}

struct KeyPicker: View {
    let chosen: String
    var customTitle: String? = nil
    /// The "Custom" choice lives in Settings only; the first-run window keeps the four keys.
    var allowCustom = false
    let pick: (String) -> Void

    /// Ширина в пунктах у каждой: ⌘ шире остальных, как на клавиатуре.
    /// Fn крайняя слева — как и на самой клавиатуре.
    private static let keys: [(id: String, asset: String, width: CGFloat)] = [
        ("fn", "key-fn", 58), ("rcmd", "key-cmd", 75), ("ropt", "key-option", 58),
    ]
    private static let apart = (id: "rctrl", asset: "key-control", width: CGFloat(58))

    var body: some View {
        // Ряд читается как нижний ряд клавиатуры: Fn, пробел, правые
        // модификаторы — в том же порядке и с теми же просветами.
        HStack(alignment: .top, spacing: 8) {
            choice(Self.keys[0])
            // Пробел рисуем сами и тянем по остатку ширины: картинкой он
            // задавал ряду минимальную ширину, и раздел «Диктовка» из-за
            // этого был шире прочих. Выбрать пробел нельзя, он тут только
            // чтобы ряд читался как ряд клавиатуры.
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(.white)
                .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                .frame(minWidth: 40, maxWidth: .infinity)
                .frame(height: 55)
            choice(Self.keys[1])
            choice(Self.keys[2])
            // Правого ⌃ на клавиатурах Apple нет — он тут для сторонних,
            // поэтому стоит за чертой, отдельно от остальных.
            Divider().frame(height: 57)
            choice(Self.apart)
            if allowCustom { custom }
        }
    }

    /// A key drawn like the others, with the recorded combination written on it.
    private var custom: some View {
        let on = chosen == "custom"
        return VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(.white)
                .shadow(color: .black.opacity(0.08), radius: 1, y: 1)
                .frame(width: 58, height: 57)
                .overlay {
                    if let customTitle {
                        Text(customTitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.black)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.6)
                            .padding(4)
                    } else {
                        Image(systemName: "keyboard")
                            .font(.system(size: 18))
                            .foregroundStyle(.black.opacity(0.7))
                    }
                }
            Image(systemName: on ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
            Text(L("Своё", "Custom"))
                .font(.system(size: 11, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Color.primary : Color.secondary)
        }
        .frame(minWidth: 58)
        .contentShape(Rectangle())
        .onTapGesture { pick("custom") }
    }

    private func choice(_ key: (id: String, asset: String, width: CGFloat)) -> some View {
        let on = key.id == chosen
        return VStack(spacing: 6) {
            Image(key.asset)
                .resizable()
                .frame(width: key.width, height: 57)
            Image(systemName: on ? "largecircle.fill.circle" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(on ? Color.accentColor : Color.secondary)
            Text(title(key.id))
                .font(.system(size: 11, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? Color.primary : Color.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: key.width)
        .contentShape(Rectangle())
        .onTapGesture { pick(key.id) }
    }

    /// Значок клавиши и так нарисован на картинке, поэтому в подписи
    /// оставляем только название: «Fn», а не «Fn (🌐)».
    private func title(_ id: String) -> String {
        let full = HOTKEYS.first { $0.id == id }?.title ?? id
        guard let bracket = full.firstIndex(of: "(") else { return full }
        return String(full[full.startIndex..<bracket]).trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - Своё сочетание клавиш (#43)

/// A box that waits for a key combination: click it, press the keys, done.
/// Esc leaves the old one. ⌘-combinations come as key equivalents, so those
/// are taken there too, before the menu bar gets to act on them.
struct HotkeyRecorder: NSViewRepresentable {
    let current: String?
    let onRecord: (UInt16, NSEvent.ModifierFlags, String) -> Void
    let onCapturing: (Bool) -> Void

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.onRecord = onRecord
        view.onCapturing = onCapturing
        view.current = current
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.onRecord = onRecord
        view.onCapturing = onCapturing
        view.current = current
    }

    final class RecorderView: NSView {
        var onRecord: (UInt16, NSEvent.ModifierFlags, String) -> Void = { _, _, _ in }
        var onCapturing: (Bool) -> Void = { _ in }
        var current: String? { didSet { refresh() } }
        private var capturing = false { didSet { onCapturing(capturing); refresh() } }
        private let label = NSTextField(labelWithString: "")

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 6
            layer?.borderWidth = 1
            label.alignment = .center
            label.font = .systemFont(ofSize: 12)
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            ])
            refresh()
        }

        required init?(coder: NSCoder) { nil }

        private func refresh() {
            let active = capturing
            layer?.borderColor = (active ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
            layer?.backgroundColor = (active ? NSColor.controlAccentColor.withAlphaComponent(0.08)
                                             : NSColor.textBackgroundColor).cgColor
            label.textColor = active ? .controlAccentColor : (current == nil ? .secondaryLabelColor : .labelColor)
            label.stringValue = active
                ? L("Нажми сочетание клавиш… (Esc оставит прежнее)", "Press a key combination… (Esc keeps the old one)")
                : (current ?? L("Нажми сюда и затем своё сочетание", "Click here, then press your combination"))
        }

        override var acceptsFirstResponder: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
        override func becomeFirstResponder() -> Bool { capturing = true; return true }
        override func resignFirstResponder() -> Bool { capturing = false; return true }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, capturing { capturing = false }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard capturing else { return super.performKeyEquivalent(with: event) }
            take(event); return true
        }

        override func keyDown(with event: NSEvent) {
            guard capturing else { super.keyDown(with: event); return }
            take(event)
        }

        private func take(_ e: NSEvent) {
            if e.keyCode == 53 { window?.makeFirstResponder(nil); return } // Esc
            let modifiers = e.modifierFlags.intersection([.command, .option, .control, .shift])
            guard let key = Self.keyName(e), modifiers.isEmpty == false || Self.isFunctionKey(e.keyCode) else {
                NSSound.beep(); return
            }
            var name = ""
            if modifiers.contains(.control) { name += "⌃" }
            if modifiers.contains(.option) { name += "⌥" }
            if modifiers.contains(.shift) { name += "⇧" }
            if modifiers.contains(.command) { name += "⌘" }
            name += key
            onRecord(e.keyCode, modifiers, name)
            window?.makeFirstResponder(nil)
        }

        private static let functionKeys: [UInt16: String] = [
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15",
            106: "F16", 64: "F17", 79: "F18", 80: "F19",
        ]

        static func isFunctionKey(_ code: UInt16) -> Bool { functionKeys[code] != nil }

        /// What to write on the key: special keys by name, the rest by their character.
        static func keyName(_ e: NSEvent) -> String? {
            if let f = functionKeys[e.keyCode] { return f }
            switch e.keyCode {
            case 49: return L("Пробел", "Space")
            case 36: return "↩"
            case 76: return "⌤"
            case 48: return "⇥"
            case 51: return "⌫"
            case 117: return "⌦"
            case 123: return "←"
            case 124: return "→"
            case 125: return "↓"
            case 126: return "↑"
            case 115: return "↖"
            case 119: return "↘"
            case 116: return "⇞"
            case 121: return "⇟"
            default: break
            }
            guard let chars = e.charactersIgnoringModifiers, chars.count == 1,
                  let c = chars.first, !c.isWhitespace, !(c.unicodeScalars.first.map { $0.value < 32 } ?? true)
            else { return nil }
            return chars.uppercased()
        }
    }
}
