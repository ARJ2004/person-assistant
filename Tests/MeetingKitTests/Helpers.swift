import AudioToolbox
import Foundation
import XCTest
@testable import MeetingKit

class FolderTestCase: XCTestCase {
    private(set) var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("MeetingKit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }
}

enum Tone {
    static func samples(
        seconds: Double, rate: Double = 16_000, frequency: Double = 440, level: Float = 0.3
    ) -> [Float] {
        (0..<Int(seconds * rate)).map { level * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    static func silence(seconds: Double, rate: Double = 16_000) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * rate))
    }

    /// Counts rising zero crossings, which is enough to tell one clean tone from another.
    static func frequency(of samples: [Float], rate: Double = 16_000) -> Double {
        guard samples.count > 1 else { return 0 }
        let crossings = zip(samples, samples.dropFirst()).reduce(0) { $0 + ($1.0 < 0 && $1.1 >= 0 ? 1 : 0) }
        return Double(crossings) * rate / Double(samples.count)
    }

    /// When the sound starts, in seconds.
    static func onset(in samples: [Float], above level: Float = 0.1, rate: Double = 16_000) -> Double? {
        samples.firstIndex { abs($0) > level }.map { Double($0) / rate }
    }
}

final class Collector<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []
    var values: [Value] { lock.withLock { stored } }
    func add(_ value: Value) { lock.withLock { stored.append(value) } }
}

func eventually(
    within seconds: TimeInterval = 5,
    _ message: String = "This never became true",
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: () async -> Bool
) async {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if await condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail(message, file: file, line: line)
}
