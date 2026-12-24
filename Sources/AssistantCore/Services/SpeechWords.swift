import Foundation

/// Names and words people say in a project's calls: what the user typed, and what the app can suggest.
public enum SpeechWords {
    /// More than this helps neither the speech model nor the correction.
    public static let most = 150
    static let longest = 48

    /// Words separated by commas, semicolons or lines. Bullets and numbers in front of them are taken off.
    public static func parse(_ text: String) -> [String] {
        joined(text.components(separatedBy: CharacterSet(charactersIn: ",;\t").union(.newlines)).map {
            $0.replacingOccurrences(of: #"^\s*(?:[-*•]|\d{1,3}[.)])\s+"#, with: "", options: .regularExpression)
        })
    }

    /// Trimmed, without doubles, in the order they came.
    public static func joined(_ words: [String]) -> [String] {
        var seen: Set<String> = []
        let clean = words.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'`.")) }
        return Array(clean.filter { !$0.isEmpty && $0.count <= longest && seen.insert($0.lowercased()).inserted }.prefix(most))
    }

    // MARK: Learning from a correction

    /// Words the user put in the place of misheard ones. Rewording a line teaches nothing, so they have to sound alike.
    static func learned(from heard: String, to text: String) -> [String] {
        let old = WordDiff.words(of: heard), new = WordDiff.words(of: text)
        let changes = WordDiff.changes(from: old.map(\.key), to: new.map(\.key))
        return joined(changes.compactMap { change -> String? in
            var range = change.new
            while let first = range.first, plain.contains(new[first].key) { range.removeFirst() }
            while let last = range.last, plain.contains(new[last].key) { range.removeLast() }
            guard range.count <= 3, let span = WordDiff.span(range, of: new), let before = WordDiff.span(change.old, of: old) else { return nil }
            let word = String(text[span])
            guard SoundAlike.letters(of: word).count >= 3, GuardedWords.list(new[range].map(\.key)).isEmpty,
                  SoundAlike.score(String(heard[before]), word) >= 0.4 else { return nil }
            return word
        }).prefix(3).map { $0 }
    }

    /// Too common to be a project's own word.
    private static let plain: Set<String> = Set("""
    a an and are as at be been but by can could did do does for from get go going had has have he her here him his how i if in into is it its just let like \
    me more my need now of ok okay on one or our out please said say see she should so some than that the their them then there these they this those to up us \
    was we were what when where which who why will with would yes you your haan han hai hain ho hoga hua kar karna karo ka ke ki ko kya mein me ne par pe se \
    toh to woh wo ye yeh aur bhi abhi hum aap main mera
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    // MARK: Suggestions

    /// Terms a guide or a glossary explains or marks, and its abbreviations.
    static func terms(in text: String) -> [String] {
        func found(_ pattern: String) -> [String] {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
            return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
        }
        // "- **GRN**: a note for goods that arrive", the same without stars, and "| GRN | a note for goods that arrive |".
        let explained = found(#"^\s*[-*]\s+\*\*([^*\n]{2,40})\*\*"#) + found(#"^\s*[-*]\s+([\p{L}][\p{L}\p{N} /-]{1,30}):\s"#) + found(#"^\|\s*([\p{L}][\p{L}\p{N} /-]{1,30})\s*\|"#)
        let short = found(#"(?<![\p{L}\p{N}_./-])([A-Z][A-Z0-9]{1,5})(?![\p{L}\p{N}_/-]|\.[a-z])"#).filter { !commonShort.contains($0) }
        return joined((explained.filter { $0.split(separator: " ").count <= 3 && !commonHeadings.contains($0.lowercased()) } + short)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " :")) })
    }
    private static let commonShort: Set<String> = [
        "API", "APIS", "SQL", "HTML", "CSS", "JSON", "HTTP", "HTTPS", "URL", "URLS", "UI", "UX", "ID", "IDS", "README", "TODO", "DB", "OS", "CI", "CD", "PR", "SDK",
        "CLI", "REST", "JWT", "AWS", "YAML", "XML", "CSV", "PDF", "ORM", "DTO", "MVC", "NOT", "AND", "OR", "NEVER", "ALWAYS", "DO", "NO", "YES", "OK", "AI", "MD",
        "ENV", "NULL", "GET", "POST", "PUT", "PATCH", "DELETE", "SELECT", "FROM", "WHERE", "AGENTS", "CLAUDE", "MUST"]
    private static let commonHeadings: Set<String> = [
        "term", "name", "note", "notes", "example", "examples", "table", "column", "file", "path", "files", "tests", "test", "build", "run", "rules", "important",
        "warning", "language", "languages", "commands", "api", "web", "backend", "frontend", "database"]

    static func key(_ project: RowID) -> String { "speech-offers:\(project)" }

    /// What was offered to remember for a project, and what the user said no to.
    struct Offers: Codable {
        var open: [String] = []
        var declined: [String] = []
    }
}

extension Assistant {
    /// The words the user picked for the projects of a meeting. Empty when it has no project yet.
    public func wordsToExpect(for meeting: RowID) throws -> [String] {
        try wordsToExpect(in: try store.meeting(meeting)?.projectIDs ?? [])
    }
    /// With two projects, the first words of each come first, because a speech model takes only so many.
    public func wordsToExpect(in projects: [RowID]) throws -> [String] {
        let lists = try projects.compactMap { try store.project($0)?.speechWords }
        let longest = lists.map(\.count).max() ?? 0
        return SpeechWords.joined((0..<longest).flatMap { index in lists.compactMap { $0.indices.contains(index) ? $0[index] : nil } })
    }

    public func setSpeechWords(_ words: [String], of project: RowID) throws {
        let words = SpeechWords.joined(words)
        guard var found = try store.project(project), found.speechWords != words else { return }
        found.speechWords = words
        try store.save(found)
    }

    /// Words the project may need, the most likely first: from lines the user corrected, people's names, the glossary and the guide.
    public func suggestedSpeechWords(for id: RowID) throws -> [String] {
        guard let project = try store.project(id) else { return [] }
        var words: [String] = [], people: [String] = []
        for meeting in try store.meetings() where meeting.projectIDs.contains(id) {
            for line in MeetingFlow.part(of: try store.segments(of: meeting.id), for: id, isShared: meeting.projectIDs.count > 1) {
                if line.fix == .user, let heard = line.heardText { words += SpeechWords.learned(from: heard, to: line.text) }
                people.append(line.speaker)
            }
        }
        words += SpeechWords.joined(people).filter {
            !MeetingText.isGivenByApp($0) && $0.split(separator: " ").count <= 3 && $0.rangeOfCharacter(from: CharacterSet(charactersIn: ",0123456789")) == nil
        }
        words += SpeechWords.terms(in: try setupFlow.knowledge.glossary(of: project) ?? "")
        words += SpeechWords.terms(in: try setupFlow.knowledge.guide(of: project) ?? "")
        words += project.words.components(separatedBy: ",")
        let known = Set(project.speechWords.map { $0.lowercased() })
        return Array(SpeechWords.joined(words).filter { !known.contains($0.lowercased()) }.prefix(24))
    }

    // MARK: Remembering a corrected word

    /// Words from the last corrected line that the project could remember. Each is offered once.
    public func offeredWords(for project: RowID) -> [String] {
        let offers: SpeechWords.Offers? = store.setting(SpeechWords.key(project))
        return offers?.open ?? []
    }
    public func answerOffer(remember: Bool, for project: RowID) throws {
        try store.write {
            guard var offers: SpeechWords.Offers = store.setting(SpeechWords.key(project)) else { return }
            if remember, let found = try store.project(project) { try setSpeechWords(found.speechWords + offers.open, of: project) }
            offers.declined = Array((offers.declined + offers.open.map { $0.lowercased() }).suffix(400))
            offers.open = []
            try store.saveSetting(SpeechWords.key(project), offers)
        }
    }

    func offerWords(from old: Segment, to new: Segment) throws {
        guard let meeting = try store.meeting(new.meetingID),
              let id = meeting.projectIDs.count == 1 ? meeting.projectIDs.first : new.projectID, let project = try store.project(id) else { return }
        var offers: SpeechWords.Offers = store.setting(SpeechWords.key(id)) ?? .init()
        let known = Set(project.speechWords.map { $0.lowercased() } + offers.declined)
        let words = SpeechWords.learned(from: old.text, to: new.text).filter { !known.contains($0.lowercased()) }
        guard !words.isEmpty, words != offers.open else { return }
        offers.open = words
        try store.saveSetting(SpeechWords.key(id), offers)
    }
}
