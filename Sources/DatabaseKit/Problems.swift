import AssistantCore
import Foundation
import NIO
import NIOSSL

/// How strict to be about a server's certificate, and what to say when it can't be checked.
enum Certificates {
    static func settings(_ target: DatabaseTarget) -> TLSConfiguration {
        var settings = TLSConfiguration.makeClientConfiguration()
        settings.certificateVerification = switch target.tls {
        case .checkAll: .fullVerification
        case .checkAuthority: .noHostnameVerification
        case .off, .prefer, .require: .none
        }
        if let file = target.rootCertificate { settings.trustRoots = .file(file) }
        return settings
    }

    static func problem(_ error: any Error, _ target: DatabaseTarget) -> DatabaseProblem? {
        let words = String(reflecting: error).lowercased()
        guard words.contains("certificate") || words.contains("handshakefailed") || words.contains("unabletovalidate") || words.contains("hostname") else { return nil }
        guard target.tls == .checkAll || target.tls == .checkAuthority else {
            return DatabaseProblem(.connection, "The encrypted connection to the server couldn't be set up.")
        }
        let way = target.rootCertificate == nil
            ? "If your provider gives you its certificate as a file, add \(target.kind == .mysql ? "ssl-ca" : "sslrootcert")=<path of the file> to the string."
            : "Check that the file named in the string is the one for this server."
        return DatabaseProblem(.connection, "The server's certificate can't be checked, so the app didn't sign in. \(way) "
                               + "To encrypt without the check, use \(target.kind == .mysql ? "ssl-mode=REQUIRED" : "sslmode=require").")
    }
}

/// Why a server couldn't be reached.
enum Network {
    static func problem(_ error: any Error, _ target: DatabaseTarget) -> DatabaseProblem {
        let place = target.sshHost == nil ? "\(target.host), port \(target.port)" : "\(target.host), port \(target.port), through \(target.sshHost ?? "")"
        let vpn = "If it's behind a VPN, check that the VPN is on."
        var causes: [any Error] = [error]
        if let error = error as? NIOConnectionError {
            if error.connectionErrors.isEmpty, error.dnsAError != nil || error.dnsAAAAError != nil {
                return DatabaseProblem(.connection, "This Mac can't find a server named \(target.host). \(vpn)")
            }
            causes = error.connectionErrors.map(\.error)
        }
        for cause in causes {
            if let code = (cause as? IOError)?.errnoCode {
                switch code {
                case ECONNREFUSED: return DatabaseProblem(.connection, "Nothing answers at \(place). Check the port, and that the database is running.")
                case EHOSTUNREACH, ENETUNREACH, ENETDOWN, EHOSTDOWN: return DatabaseProblem(.connection, "This Mac can't reach \(place). \(vpn)")
                case ECONNRESET, EPIPE: return DatabaseProblem(.connection, "The server closed the connection.")
                default: break
                }
            }
            if case .connectTimeout? = cause as? ChannelError { return DatabaseProblem(.connection, "\(place) didn't answer in time. \(vpn)") }
        }
        if error is SocketAddressError { return DatabaseProblem(.connection, "This Mac can't find a server named \(target.host). \(vpn)") }
        return DatabaseProblem(.connection, "The connection to \(place) didn't work.")
    }
}
