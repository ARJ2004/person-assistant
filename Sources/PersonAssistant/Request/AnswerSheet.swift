import AssistantCore
import Foundation

/// The user's answers before they're sent. All go together, so one answer can still change while the next is read.
struct AnswerSheet: Codable, Equatable {
    enum Pick: Codable, Equatable { case choice(String), typed, youDecide }

    private(set) var picks: [RowID: Pick] = [:]
    var typed: [RowID: String] = [:]

    func pick(for question: Question) -> Pick? { picks[question.id] }

    /// Choosing the same one again takes it back.
    mutating func choose(_ pick: Pick, for question: Question) {
        picks[question.id] = picks[question.id] == pick ? nil : pick
    }

    func isAnswered(_ question: Question) -> Bool {
        switch picks[question.id] {
        case nil: false
        case .typed: !typedText(question).isEmpty && secret(in: question) == nil
        case .choice: true
        case .youDecide: !question.suggestion.isEmpty
        }
    }
    func answered(of questions: [Question]) -> Int { questions.filter(isAnswered).count }

    /// The suggestion as one of the choices, also when the AI worded it differently from all of them.
    static func choices(of question: Question) -> [String] {
        var seen: Set<String> = []
        let all = question.choices + (question.suggestion.isEmpty ? [] : [question.suggestion])
        return all.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    mutating func useSuggestions(for questions: [Question]) {
        for question in questions where !isAnswered(question) && !question.suggestion.isEmpty {
            picks[question.id] = .choice(question.suggestion)
        }
    }

    func secret(in question: Question) -> String? {
        picks[question.id] == .typed ? SecretFinder.find(in: typed[question.id] ?? "") : nil
    }

    /// Nil until every question has an answer.
    func replies(to questions: [Question]) -> [RowID: Assistant.Reply]? {
        guard !questions.isEmpty, questions.allSatisfy(isAnswered) else { return nil }
        var result: [RowID: Assistant.Reply] = [:]
        for question in questions {
            result[question.id] = switch picks[question.id] {
            case .choice(let text): .init(.choice, text)
            case .typed: .init(.typed, typedText(question))
            case .youDecide, nil: .init(.youDecide)
            }
        }
        return result
    }

    private func typedText(_ question: Question) -> String {
        (typed[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
