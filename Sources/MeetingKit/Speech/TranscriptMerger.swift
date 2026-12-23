import Foundation

/// Puts the two tracks together in the order things were said.
enum TranscriptMerger {
    static let you = "You"
    static let caller = "Caller"

    static func merge(microphone: [SpokenSegment], call: [SpokenSegment]) -> [SpokenSegment] {
        let own = microphone.filter { !isEcho($0, of: call) }
        return (own + call).sorted {
            ($0.start, $0.track == .microphone ? 0 : 1, $0.end) < ($1.start, $1.track == .microphone ? 0 : 1, $1.end)
        }
    }

    /// Without headphones, the microphone hears the call from the speakers and everything would be
    /// written twice, once under the wrong name.
    static func isEcho(_ segment: SpokenSegment, of call: [SpokenSegment]) -> Bool {
        let words = HallucinationFilter.words(segment.text)
        // Two people often say "okay" at once, so short lines stay.
        guard words.count >= 4 else { return false }
        let heard = Set(call.filter { $0.start < segment.end + 1.5 && $0.end > segment.start - 1.5 }
            .flatMap { HallucinationFilter.words($0.text) })
        let shared = words.filter(heard.contains).count
        return Double(shared) >= Double(words.count) * 0.8
    }

    /// Gives each segment the speaker who talks the most during it.
    static func label(_ segments: [SpokenSegment], with turns: [SpeakerTurn]) -> [SpokenSegment] {
        var talked: [Int: TimeInterval] = [:]
        for turn in turns { talked[turn.speaker, default: 0] += turn.end - turn.start }
        // A second or so in a whole call is nearly always the same voice heard badly.
        let real = Set(talked.filter { $0.value >= 1.5 }.keys)
        guard real.count > 1 else { return segments }

        let owners = segments.map { segment -> Int? in
            var overlap: [Int: TimeInterval] = [:]
            for turn in turns where real.contains(turn.speaker) {
                let shared = min(turn.end, segment.end) - max(turn.start, segment.start)
                if shared > 0 { overlap[turn.speaker, default: 0] += shared }
            }
            return overlap.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        }
        // Numbers follow the order in which people first speak.
        var numbers: [Int: Int] = [:]
        for owner in owners.compactMap({ $0 }) where numbers[owner] == nil { numbers[owner] = numbers.count + 1 }
        guard numbers.count > 1 else { return segments }
        return zip(segments, owners).map { segment, owner in
            var segment = segment
            if let owner, let number = numbers[owner] { segment.speaker = "\(caller) \(number)" }
            return segment
        }
    }
}
