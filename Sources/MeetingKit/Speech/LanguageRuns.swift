import Foundation

/// Joins pieces of speech that follow each other in one language, up to what the model takes at once.
///
/// People answer in another language than they were asked in. Heard as one stretch, the first few seconds decide the
/// language of all of it, and the rest is lost. Cut at every pause, sentences are torn apart. So each piece between two
/// pauses gets its language first, and what belongs together is put back together.
struct LanguageRuns {
    struct Run: Equatable {
        var chunk: SpeechChunk
        /// Nil when there's nothing to choose between.
        var guess: LanguageGuess?
    }

    var longest: TimeInterval = 28
    /// More silence than this between two pieces ends a run: a pause of a second and a half, without the quarter
    /// second that each piece keeps on either side. After a longer one the model may stop, and what follows is lost.
    var longestGap: TimeInterval = 1
    /// A piece shorter than this goes with its neighbours, whatever its language seems to be. "Click on save" in the
    /// middle of a Hindi sentence is still that sentence, and one word is too little to tell.
    var shortestSwitch: TimeInterval = 2

    private var current: Run?

    /// True for a few words right after the current run. They join it whatever they are, so nobody has to ask for
    /// their language, which takes the model as long as for a long piece.
    func takes(_ piece: SpeechChunk) -> Bool {
        guard let current else { return false }
        return piece.duration < shortestSwitch && fits(piece, in: current)
    }

    /// Gives a run back when this piece doesn't belong to it any more.
    mutating func add(_ piece: SpeechChunk, _ guess: LanguageGuess?) -> Run? {
        guard let run = current else {
            current = Run(chunk: piece, guess: guess)
            return nil
        }
        guard fits(piece, in: run), belongs(piece, guess, to: run) else {
            current = Run(chunk: piece, guess: guess)
            return run
        }
        // The pause keeps its length, so that the times in the text stay right.
        let silence = max(0, Int(((piece.start - run.chunk.end) * SpeechAudio.sampleRate).rounded()))
        let samples = run.chunk.samples + [Float](repeating: 0, count: silence) + piece.samples
        current = Run(chunk: SpeechChunk(start: run.chunk.start, samples: samples), guess: joined(run, guess, seconds: piece.duration))
        return nil
    }

    mutating func finish() -> Run? {
        defer { current = nil }
        return current
    }

    private func fits(_ piece: SpeechChunk, in run: Run) -> Bool {
        piece.start - run.chunk.end <= longestGap && piece.end - run.chunk.start <= longest
    }

    private func belongs(_ piece: SpeechChunk, _ guess: LanguageGuess?, to run: Run) -> Bool {
        run.guess?.isClearlyEnglish == guess?.isClearlyEnglish || min(piece.duration, run.chunk.duration) < shortestSwitch
    }

    /// The longer part decides.
    private func joined(_ run: Run, _ guess: LanguageGuess?, seconds: TimeInterval) -> LanguageGuess? {
        seconds > run.chunk.duration ? guess ?? run.guess : run.guess
    }
}
