// pisar-cli: Giga Pisar from the command line: the dictionary, the last dictation, recording.
// Built by build.sh, lives in the bundle:
// "/Applications/Giga Pisar.app/Contents/MacOS/pisar-cli".

import Foundation

@main struct PisarCLI {
    static let usage = """
    pisar-cli КОМАНДА

      dict …                  словарь замен; справка: pisar-cli dict --help
      last                    текст последней диктовки — как он сейчас в «Истории»,
                              с учётом прошлых «Улучшить»
      last --improve          прогнать его через мозг командой «исправь», как кнопка «Улучшить»
                              в «Истории»: результат станет новой версией диктовки и выводится
      record start            начать запись без рук, как двойное нажатие клавиши диктовки
      record stop             остановить и распознать; текст вставится туда, где был курсор при старте
      record cancel           отменить запись, ничего не вставлять
      record toggle           записи нет — начать, идёт — остановить и распознать

    Полный путь: "/Applications/Giga Pisar.app/Contents/MacOS/pisar-cli".
    Удобно для горячих клавиш в Karabiner или Alfred: на одну клавишу — record toggle;
    «держу — пишет» — record start на нажатие и record stop на отпускание.

    dict работает с файлом словаря напрямую. Остальным командам нужен запущенный Писарь,
    в настройках которого включено «Управление из командной строки» (раздел «Основные»,
    по умолчанию выключено): диктовки он хранит только в памяти, запись ведёт сам.

    Пока экран заблокирован или погашен, запись из командной строки не начинается,
    а начатая отменяется.

    Запись из pisar-cli всегда идёт без рук, независимо от галочки «Запись без удержания».
    Её останавливает и клавиша диктовки; Esc отменяет, только если галочка включена.
    Через 10 минут запись останавливается сама.

    Вывод — в stdout; ошибка — текст в stderr и код выхода 1.
    """

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else { print(usage); exit(0) }
        let rest = Array(args.dropFirst())
        switch (command, rest) {
        case ("dict", _): DictCommand.run(rest)
        case ("last", []): ask("last")
        case ("last", ["--improve"]): ask("improve")
        case ("record", ["start"]), ("record", ["stop"]), ("record", ["cancel"]), ("record", ["toggle"]):
            ask("record " + rest[0])
        case ("-h", _), ("--help", _), ("help", _): print(usage)
        default: fail("непонятная команда: \(args.joined(separator: " "))\n\n\(usage)")
        }
    }

    static func ask(_ request: String) {
        do {
            let text = try CommandSocket.send(request)
            if !text.isEmpty { print(text) }
        } catch {
            fail(String(describing: error))
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("pisar-cli: \(message)\n".utf8))
        exit(1)
    }
}
