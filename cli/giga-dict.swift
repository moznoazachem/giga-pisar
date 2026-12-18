// giga-dict: outdated, pisar-cli dict does the same. Kept for old calls.
// Lives in the bundle: "/Applications/Giga Pisar.app/Contents/MacOS/giga-dict".

import Foundation

@main struct GigaDict {
    static func main() {
        FileHandle.standardError.write(Data("giga-dict устарела, используй pisar-cli dict\n".utf8))
        DictCommand.tool = "giga-dict"
        DictCommand.run(Array(CommandLine.arguments.dropFirst()))
    }
}
