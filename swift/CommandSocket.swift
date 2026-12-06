// Канал между приложением и pisar-cli: локальный сокет, доступный только своему пользователю.
// Запрос — одна строка; ответ — «ok» или «error» первой строкой, дальше текст.

import Foundation

enum CommandSocket {
    static let path = NSHomeDirectory() + "/.giga/pisar.sock"

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// Приложение: слушать запросы. handle зовётся на главном потоке и отвечает ровно один раз,
    /// когда угодно позже: запрос ждёт ответа в своём потоке.
    static func serve(_ handle: @escaping (String, @escaping (Bool, String) -> Void) -> Void) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, withAddress({ bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            NSLog("Гига Писарь: сокет для pisar-cli не поднялся — \(String(cString: strerror(errno)))")
            if fd >= 0 { close(fd) }
            return
        }
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                DispatchQueue.global().async { answer(client, handle) }
            }
        }
    }

    private static func answer(_ client: Int32, _ handle: @escaping (String, @escaping (Bool, String) -> Void) -> Void) {
        defer { close(client) }
        noSigpipe(client)
        let request = String(decoding: readAll(client, limit: 4096), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let done = DispatchSemaphore(value: 0)
        var reply = ""
        DispatchQueue.main.async {
            handle(request) { ok, text in
                reply = (ok ? "ok\n" : "error\n") + text
                done.signal()
            }
        }
        done.wait()
        writeAll(client, Data(reply.utf8))
    }

    /// pisar-cli: отправить запрос и дождаться ответа. Ответ «error» — исключение с его текстом.
    static func send(_ request: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(description: String(cString: strerror(errno))) }
        defer { close(fd) }
        noSigpipe(fd)
        guard withAddress({ connect(fd, $0, $1) }) == 0 else {
            throw Failure(description: "Гига Писарь не запущен (\(String(cString: strerror(errno))))")
        }
        writeAll(fd, Data((request + "\n").utf8))
        shutdown(fd, SHUT_WR)
        let reply = String(decoding: readAll(fd, limit: .max), as: UTF8.self)
        guard let newline = reply.firstIndex(of: "\n") else { throw Failure(description: "Гига Писарь не ответил") }
        let text = String(reply[reply.index(after: newline)...])
        guard reply[..<newline] == "ok" else { throw Failure(description: text) }
        return text
    }

    private static func withAddress(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { errno = ENAMETOOLONG; return -1 }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Собеседник ушёл раньше ответа — без этого запись в сокет убьёт процесс сигналом.
    private static func noSigpipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func readAll(_ fd: Int32, limit: Int) -> Data {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let n = read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            data.append(contentsOf: buffer[..<n])
        }
        return data
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return }
                offset += n
            }
        }
    }
}
