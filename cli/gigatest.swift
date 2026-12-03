// Recognizes the given wav files with the app's own core, one line of text per file.
// For checking the Swift core against the Python one: scripts/сверка-swift.py.
import Foundation

@main
struct GigaTest {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--dashes" {
            for text in CommandLine.arguments.dropFirst(2) { print(Recognizer.withoutDashes(text)) }
            return
        }
        let dir = ProcessInfo.processInfo.environment["PISAR_MODEL_DIR"] ?? NSHomeDirectory() + "/.giga/model"
        do {
            let recognizer = try Recognizer.open(modelDir: dir)
            FileHandle.standardError.write("model: \(recognizer.modelName)\n".data(using: .utf8)!)
            for path in CommandLine.arguments.dropFirst() {
                let start = Date()
                let text = try recognizer.transcribe(wavPath: path)
                FileHandle.standardError.write(String(format: "%.2fs %@\n", Date().timeIntervalSince(start), path).data(using: .utf8)!)
                print(text)
            }
        } catch {
            FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
}
