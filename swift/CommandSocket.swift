// The channel between the app and pisar-cli: a local socket only the user's own processes can
// open. A request is one line; the answer is "ok" or "error" on the first line, then the text.
//
// The app listens only while "Control from the command line" is on in Settings: any program
// run by the user can ask through this socket, so by default there is no socket at all.

import Foundation

enum CommandSocket {
    static let path = NSHomeDirectory() + "/.giga/pisar.sock"

    struct Failure: Error, CustomStringConvertible { let description: String }

    /// How long a client may take to send its one line, and the app to write the answer.
    private static let ioTimeout: TimeInterval = 2
    /// The longest a request may run in the app: a cold local Brain takes a minute and a half.
    private static let answerTimeout: TimeInterval = 120
    /// Clients served at once; one more is turned away at once.
    private static let maxClients = 4

    private static var listener: DispatchSourceRead?
    private static let acceptQueue = DispatchQueue(label: "ru.panda.giga.command-socket.accept")
    private static let clientQueue = DispatchQueue(label: "ru.panda.giga.command-socket.clients", attributes: .concurrent)
    private static var clients = 0 // acceptQueue only

    static var isServing: Bool { acceptQueue.sync { listener != nil } }

    /// The app: start listening. `handle` is called on the main thread and answers exactly once,
    /// whenever it likes: the request waits for the answer on a thread of its own.
    /// False if the socket could not be set up.
    @discardableResult
    static func serve(_ handle: @escaping (String, @escaping (Bool, String) -> Void) -> Void) -> Bool {
        acceptQueue.sync {
            guard listener == nil else { return true }
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                     withIntermediateDirectories: true)
            // Another running copy of the app owns the socket: it is not taken away from it.
            if let other = connected() {
                close(other)
                NSLog("Гига Писарь: command socket is already served by another copy")
                return false
            }
            unlink(path)
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            // Owner-only from the first moment, not after a chmod.
            let mask = umask(0o077)
            let bound = fd >= 0 && withAddress({ bind(fd, $0, $1) }) == 0
            umask(mask)
            guard bound, chmod(path, 0o600) == 0, listen(fd, 8) == 0,
                  fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else {
                NSLog("Гига Писарь: command socket did not come up: \(String(cString: strerror(errno)))")
                if fd >= 0 { close(fd) }
                return false
            }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
            source.setEventHandler {
                // No loop on errors: the source fires again when there is something to accept.
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                guard clients < maxClients else { close(client); return }
                clients += 1
                clientQueue.async {
                    answer(client, handle)
                    acceptQueue.async { clients -= 1 }
                }
            }
            source.setCancelHandler {
                close(fd)
                unlink(path)
            }
            source.resume()
            listener = source
            return true
        }
    }

    /// The app: stop listening and remove the socket. Requests under way finish.
    static func stop() {
        acceptQueue.sync {
            listener?.cancel()
            listener = nil
        }
    }

    private static func answer(_ client: Int32, _ handle: @escaping (String, @escaping (Bool, String) -> Void) -> Void) {
        defer { close(client) }
        prepare(client, timeout: ioTimeout)
        guard let line = readLine(client, limit: 4096) else { return }
        let request = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var reply: String?
        DispatchQueue.main.async {
            handle(request) { ok, text in
                lock.lock(); if reply == nil { reply = (ok ? "ok\n" : "error\n") + text }; lock.unlock()
                done.signal()
            }
        }
        _ = done.wait(timeout: .now() + answerTimeout)
        lock.lock(); let text = reply ?? "error\ntimeout"; reply = text; lock.unlock()
        writeAll(client, Data(text.utf8))
    }

    /// pisar-cli: send a request and wait for the answer. An "error" answer is thrown with its text.
    static func send(_ request: String) throws -> String {
        guard let fd = connected() else {
            throw Failure(description: "Гига Писарь не запущен, или в его настройках выключено «Управление из командной строки»")
        }
        defer { close(fd) }
        prepare(fd, timeout: answerTimeout + 10)
        writeAll(fd, Data((request + "\n").utf8))
        shutdown(fd, SHUT_WR)
        let reply = String(decoding: readAll(fd, limit: 1 << 20), as: UTF8.self)
        guard let newline = reply.firstIndex(of: "\n") else { throw Failure(description: "Гига Писарь не ответил") }
        let text = String(reply[reply.index(after: newline)...])
        guard reply[..<newline] == "ok" else { throw Failure(description: text) }
        return text
    }

    /// A socket connected to whoever listens at the path, or nil if nobody does.
    private static func connected() -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        guard withAddress({ connect(fd, $0, $1) }) == 0 else { close(fd); return nil }
        return fd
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

    /// No SIGPIPE when the other side has gone, and no waiting forever on a silent one.
    private static func prepare(_ fd: Int32, timeout: TimeInterval) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var time = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        // An accepted socket inherits the listener's non-blocking mode; the timeouts need blocking calls.
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
    }

    /// The first line, without waiting for the client to close its side. Nil on a timeout or an empty read.
    private static func readLine(_ fd: Int32, limit: Int) -> String? {
        var data = Data(), buffer = [UInt8](repeating: 0, count: 512)
        while data.count < limit, !data.contains(0x0A) {
            let n = read(fd, &buffer, buffer.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            data.append(contentsOf: buffer[..<n])
        }
        guard !data.isEmpty else { return nil }
        return String(decoding: data.prefix(while: { $0 != 0x0A }), as: UTF8.self)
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
