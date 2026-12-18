// The replacement dictionary from the command line: pisar-cli dict and the old giga-dict.
// Built by build.sh together with swift/Dictionary.swift.

import Foundation

enum DictCommand {
    /// What to call itself in the help and in errors.
    static var tool = "pisar-cli dict"

    static var usage: String { """
    \(tool) [--file ПУТЬ] КОМАНДА

      path                                  где лежит словарь
      list                                  все правила
      add --variant ФРАЗА [--variant ФРАЗА…] (--replacement ЗАМЕНА | --drop) [--note ЗАМЕТКА]
                                            добавить; --drop — вырезать фразу из текста вместе
                                            с лишней запятой; вариант с той же заменой — ничего
                                            не делает, с другой — ошибка
      remove ФРАЗА                          убрать вариант из всех правил; опустевшее правило уходит целиком
      test ТЕКСТ                            что получится после замен

    Варианты сравниваются без учёта регистра и только целыми словами;
    замена вставляется как написана. Файл — JSON, читается с комментариями JSON5,
    но add и remove перезаписывают его обычным JSON без комментариев.
    """ }

    static func run(_ arguments: [String]) {
        var args = arguments
        var url = DictionaryStore.defaultURL
        if args.first == "--file" {
            guard args.count >= 2 else { fail("после --file нужен путь") }
            url = URL(fileURLWithPath: (args[1] as NSString).expandingTildeInPath)
            args.removeFirst(2)
        }
        guard let command = args.first else { print(usage); exit(0) }
        let rest = Array(args.dropFirst())
        do {
            switch command {
            case "path":
                guard rest.isEmpty else { fail("path без аргументов") }
                print(url.path)
            case "list":
                guard rest.isEmpty else { fail("list без аргументов; --file пишется до команды") }
                let dictionary = try read(url)
                for (i, rule) in dictionary.rules.enumerated() {
                    let note = rule.note.map { "  # \($0)" } ?? ""
                    let effect = rule.drop ? "✂ вырезать" : "→ \(rule.replacement)"
                    print("\(i + 1). \(rule.variants.joined(separator: ", ")) \(effect)\(note)")
                }
            case "test":
                guard rest.count == 1 else { fail("test принимает один текст в кавычках") }
                print(try read(url).compile().apply(rest[0]))
            case "add":
                let (variants, replacement, note) = try parseAdd(rest)
                try DictionaryStore.update(url, read: read) { dictionary in try add(&dictionary, variants, replacement, note) }
            case "remove":
                guard rest.count == 1 else { fail("remove принимает одну фразу") }
                try DictionaryStore.update(url, read: read) { dictionary in try remove(&dictionary, rest[0]) }
            case "-h", "--help", "help":
                print(usage)
            default:
                fail("неизвестная команда \(command)\n\n\(usage)")
            }
        } catch {
            fail(String(describing: error))
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(tool): \(message)\n".utf8))
        exit(1)
    }

    static func note(_ message: String) {
        FileHandle.standardError.write(Data("\(tool): \(message)\n".utf8))
    }

    // MARK: file

    /// No file: an empty dictionary. A broken one is an error: neither read on nor overwritten.
    static func read(_ url: URL) throws -> ReplacementDictionary {
        guard let data = try DictionaryStore.read(url) else { return ReplacementDictionary() }
        do { return try ReplacementDictionary.decode(data) } catch {
            throw DictionaryError("\(url.path): \(error) — исправь файл руками, \(tool) его не перезапишет")
        }
    }

    // MARK: commands

    /// Replacement nil — the phrase is cut out (--drop).
    static func parseAdd(_ args: [String]) throws -> ([String], String?, String?) {
        var variants: [String] = [], replacement: String?, note: String?, drop = false
        var i = 0
        while i < args.count {
            if args[i] == "--drop" {
                drop = true
                i += 1
                continue
            }
            guard i + 1 < args.count else { throw DictionaryError("у \(args[i]) нет значения") }
            switch args[i] {
            case "--variant": variants.append(args[i + 1])
            case "--replacement":
                guard replacement == nil else { throw DictionaryError("--replacement указан дважды") }
                replacement = args[i + 1]
            case "--note":
                guard note == nil else { throw DictionaryError("--note указан дважды") }
                note = args[i + 1]
            default: throw DictionaryError("неизвестный ключ \(args[i])")
            }
            i += 2
        }
        guard !variants.isEmpty else { throw DictionaryError("нужен хотя бы один --variant") }
        guard drop != (replacement != nil) else { throw DictionaryError("нужен либо --replacement, либо --drop") }
        return (variants, replacement, note)
    }

    /// New variants join the rule with the same replacement and the same note,
    /// otherwise a new rule is made: the note is not lost.
    /// Replacement nil — cut the phrase out.
    static func add(_ dictionary: inout ReplacementDictionary, _ variants: [String],
                    _ replacement: String?, _ note: String?) throws {
        func effect(_ rule: DictionaryRule) -> String? { rule.drop ? nil : rule.replacement }
        func said(_ e: String?) -> String { e.map { "заменяется на «\($0)»" } ?? "вырезается" }
        var fresh: [String] = []
        for variant in variants {
            let key = ReplacementDictionary.key(variant)
            if let rule = dictionary.rules.first(where: { $0.variants.contains { ReplacementDictionary.key($0) == key } }) {
                guard effect(rule) == replacement else {
                    throw DictionaryError("«\(variant)» уже \(said(effect(rule))); сначала remove")
                }
                let unchanged = note.map { $0 != rule.note ? "; заметка не изменена" : "" } ?? ""
                self.note("«\(variant)» уже \(said(replacement))\(unchanged)")
            } else if !fresh.contains(where: { ReplacementDictionary.key($0) == key }) {
                fresh.append(variant)
            }
        }
        guard !fresh.isEmpty else { return }
        if let i = dictionary.rules.firstIndex(where: { effect($0) == replacement && $0.note == note }) {
            dictionary.rules[i].variants += fresh
        } else {
            dictionary.rules.append(DictionaryRule(variants: fresh, replacement: replacement ?? "", note: note,
                                                   drop: replacement == nil))
        }
        try dictionary.validate()
    }

    /// Removes the variant from every rule: the same variant with one replacement may stand in several.
    static func remove(_ dictionary: inout ReplacementDictionary, _ variant: String) throws {
        let key = ReplacementDictionary.key(variant)
        let before = dictionary.rules
        for i in dictionary.rules.indices {
            dictionary.rules[i].variants.removeAll { ReplacementDictionary.key($0) == key }
        }
        guard dictionary.rules != before else { throw DictionaryError("«\(variant)» в словаре нет") }
        dictionary.rules.removeAll { $0.variants.isEmpty }
    }
}
