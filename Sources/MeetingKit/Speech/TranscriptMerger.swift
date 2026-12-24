import Foundation

/// Puts the two tracks together in the order things were said.
enum TranscriptMerger {
    static let you = "You"
    static let caller = "Caller"

    /// - Parameter likeness: how closely the microphone's sound follows the call's during a segment, when known.
    static func merge(
        microphone: [SpokenSegment],
        call: [SpokenSegment],
        likeness: (SpokenSegment) -> Double? = { _ in nil }
    ) -> [SpokenSegment] {
        let own = microphone.filter { !isEcho($0, of: call, likeness: likeness($0)) }
        return (own + call).sorted {
            ($0.start, $0.track == .microphone ? 0 : 1, $0.end) < ($1.start, $1.track == .microphone ? 0 : 1, $1.end)
        }
    }

    /// Without headphones, the microphone hears the call from the speakers and everything would be
    /// written twice, once under the wrong name. Words and sound are weighed together: an echo's words
    /// can come out differently, and a person can repeat what the caller just said.
    static func isEcho(_ segment: SpokenSegment, of call: [SpokenSegment], likeness: Double? = nil) -> Bool {
        let near = call.filter { $0.start < segment.end + 1.5 && $0.end > segment.start - 1.5 }
        guard !near.isEmpty else { return false }
        let words = HallucinationFilter.words(segment.text)
        guard !words.isEmpty else { return false }
        let heard = Set(near.flatMap { HallucinationFilter.words($0.text) })
        let shared = Double(words.filter(heard.contains).count) / Double(words.count)
        guard let likeness, segment.end - segment.start >= 0.5 else {
            // Two people often say "okay" at once, so short lines stay.
            return words.count >= 4 && shared >= 0.8
        }
        // Under a second and a half, two voices can rise and fall alike by chance.
        guard segment.end - segment.start >= 1.5 else { return likeness >= 0.9 && shared >= 0.5 }
        if likeness >= 0.88 { return true }
        if likeness >= 0.75, shared >= 0.5 { return true }
        return likeness >= 0.4 && words.count >= 4 && shared >= 0.8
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
