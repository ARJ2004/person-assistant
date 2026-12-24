import AssistantCore
import Darwin
import Foundation

/// A way to a database through a host the user can reach with ssh. It uses their own keys and settings, and never asks for a password.
final class Tunnel: Sendable {
    let port: Int
    private let host: String
    private let process: KeptProcess

    private init(port: Int, host: String, process: KeptProcess) { self.port = port; self.host = host; self.process = process }

    var isOpen: Bool { process.lastWords == nil }
    func close() { process.stop() }
    func ended() async { await process.waitForExit() }

    static func arguments(through host: String, to place: (host: String, port: Int), port: Int) -> [String] {
        let target = place.host.contains(":") ? "[\(place.host)]" : place.host
        return ["-N", "-L", "127.0.0.1:\(port):\(target):\(place.port)", "-o", "BatchMode=yes", "-o", "ExitOnForwardFailure=yes", "-o", "ConnectTimeout=10",
                // Notices a connection that has died, and doesn't lean on one the user has open.
                "-o", "ServerAliveInterval=15", "-o", "ControlPath=none", host]
    }

    /// Starts ssh. Whoever holds the result can close it from this moment on, also while it's still finding its way.
    static func start(through host: String, to place: (host: String, port: Int), program: String, notes: URL?) throws -> Tunnel {
        guard !host.hasPrefix("-"), !host.contains(where: \.isWhitespace) else { throw DatabaseProblem(.connection, "That SSH host can't be used.") }
        let port = try freePort(), own = ProcessInfo.processInfo.environment
        var environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"]
        for name in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "SSH_AUTH_SOCK"] { environment[name] = own[name] }
        do {
            return Tunnel(port: port, host: host, process: try KeptProcess(program, arguments(through: host, to: place, port: port), environment: environment, notes: notes))
        } catch { throw DatabaseProblem(.connection, "ssh couldn't be started: \(error.localizedDescription)") }
    }

    /// Comes back when ssh is through.
    func ready() async throws {
        for _ in 0..<300 {
            if let words = process.lastWords { throw DatabaseProblem(.connection, Self.reason(words, host)) }
            // ssh holds the port once it's through. Looking this way doesn't open a connection to the database.
            if !Self.isFree(port) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw DatabaseProblem(.connection, "The SSH host \(host) didn't answer in time.")
    }

    static func reason(_ errors: String, _ host: String) -> String {
        let last = errors.split(whereSeparator: \.isNewline).map(String.init).last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        if errors.contains("Permission denied") {
            return "SSH to \(host) needs a password or a key that isn't unlocked. Check that \"ssh \(host)\" works in Terminal without asking for anything."
        }
        if errors.contains("Host key verification failed") || errors.contains("REMOTE HOST IDENTIFICATION") {
            return "This Mac doesn't know the SSH host \(host) yet, or its key has changed. Run \"ssh \(host)\" once in Terminal and answer its question."
        }
        return "SSH to \(host) didn't work" + (last.isEmpty ? "." : ": \(last.prefix(200))")
    }

    private static func freePort() throws -> Int {
        guard let port = bound(to: 0) else { throw DatabaseProblem(.connection, "This Mac has no free port for the SSH connection.") }
        return port
    }
    private static func isFree(_ port: Int) -> Bool { bound(to: UInt16(port)) != nil }

    /// Takes a port on this Mac for a moment, and says which. Nil when someone else has it.
    private static func bound(to port: UInt16) -> Int? {
        let handle = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard handle >= 0 else { return nil }
        defer { Darwin.close(handle) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(handle, $0, size) == 0 && getsockname(handle, $0, &size) == 0 }
        }
        return isBound ? Int(UInt16(bigEndian: address.sin_port)) : nil
    }
}
