import Foundation

// Standalone server for scripts/test-command-socket.sh: answers like the app would,
// without the app. "slow" answers after 3 seconds, "stop" removes the socket.
@main struct CommandSocketTestServer {
    static func main() {
        let up = CommandSocket.serve { request, reply in
            switch request {
            case "last": reply(true, "hello")
            case "slow": DispatchQueue.main.asyncAfter(deadline: .now() + 3) { reply(true, "late") }
            case "stop": reply(true, ""); DispatchQueue.main.async { CommandSocket.stop(); exit(0) }
            default: reply(false, "unknown")
            }
        }
        guard up else { print("NOT SERVING"); exit(2) }
        print("SERVING"); fflush(stdout)
        dispatchMain()
    }
}
