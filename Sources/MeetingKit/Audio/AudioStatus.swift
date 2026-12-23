import CoreAudio
import Foundation

/// A Core Audio or AudioToolbox call that failed, with what it was trying to do.
struct AudioStatusError: LocalizedError, Equatable {
    let operation: String
    let status: OSStatus

    var errorDescription: String? { "\(operation) failed (\(Self.describe(status)))." }

    /// Most of these codes are four letters packed into a number.
    static func describe(_ status: OSStatus) -> String {
        let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian) { Array($0) }
        if bytes.allSatisfy({ (0x20...0x7E).contains($0) }) {
            return "'\(String(decoding: bytes, as: UTF8.self))'"
        }
        return "code \(status)"
    }
}

func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
    guard status == noErr else { throw AudioStatusError(operation: operation(), status: status) }
}
