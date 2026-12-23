@testable import AssistantCore
import Foundation

/// What the pretend AI says in each step, and the words by which fake-claude knows the step.
enum Answers {
    static let words = "Please move the delivery date of the 12 open orders to 15 January."

    static let sortTask = "Sort this client message"
    static let gatherTask = "Find what this request is about in the code"
    static let briefTask = "Write the brief for the investigation"
    static let investigateTask = "Investigate how this can be done in this project"
    static let checkTask = "Someone else wrote these statements"
    static let answeredTask = "The developer has answered. Carry on with the investigation"
    static let reviseTask = "The developer wants the report changed"
    static let askTask = "The developer has a question about your report"
    static let changeTask = "Make this approved change"
    static let fixTask = "# What's needed now"
    static let carryOn = "The last turn was cut off"

    static func json<T: Encodable>(_ value: T) -> String { (try? JSON.encode(value)) ?? "" }

    static func sort(_ type: RequestType = .dataChange, title: String = "Move the delivery date of 12 orders") -> String {
        json(SortOutput(type: type, title: title, reason: "It asks to correct records."))
    }
    static func question(_ text: String = "Do closed orders move too?") -> QuestionDraft {
        QuestionDraft(text: text, depends: "How many orders change", choices: ["Only open ones", "All of them"], suggestion: "Only open ones")
    }
    static func gather(_ questions: [QuestionDraft] = [], guesses: [String] = ["The year is 2027"]) -> String {
        json(GatherOutput(places: [Place(kind: "file", name: "orders.py", file: "src/orders.py", line: 6, why: "Moves the date")],
                          similar: [], guesses: guesses, questions: questions))
    }
    static func brief(_ goal: String = "Find out how to move the delivery date of 12 orders.") -> String {
        json(BriefBody(goal: goal, background: [.init(text: "The year is 2027", status: .guess)], limits: ["Change nothing"],
                       finishedWhen: ["A count query"]))
    }
    static let quote = ReportBody.ClaimDraft.Quote(file: "src/orders.py", line: 6, quote: "def move_delivery(order, day):")

    static func reportBody(_ oneLine: String = "Move 12 orders to 15 January", claims: [ReportBody.ClaimDraft]? = nil) -> ReportBody {
        let claims = claims ?? [
            .init(id: "c1", text: "One function moves the delivery date.", status: .found, evidence: [quote]),
            .init(id: "c2", text: "Nothing sends an email.", status: .notFound, evidence: [])]
        return ReportBody(
            oneLine: oneLine, claims: claims, today: claims.first.map { [$0.id] } ?? [],
            changes: [.init(area: .table, text: "The delivery date of 12 orders", claims: claims.first.map { [$0.id] } ?? [])],
            options: [.init(title: "One small script", steps: ["Count the rows", "Move them"], risk: .low, riskWhy: "Few rows"),
                      .init(title: "A new screen", steps: ["Build it"], risk: .medium, riskWhy: "More code")],
            test: ["Run it on staging"], undo: ["Put the old dates back"], openQuestions: ["Which year?"],
            reply: .init(english: "We will move the 12 orders.", hinglish: "Hum 12 orders move kar denge."),
            dataChange: .init(countQuery: "select count(*) from orders", depends: [], script: "begin; commit;", expectedRows: "12",
                              undoScript: "update orders"))
    }
    static func report(_ body: ReportBody = reportBody(), answer: String? = nil, guideLine: String? = nil) -> String {
        json(InvestigateOutput(outcome: .report, questions: nil, report: body, answer: answer, guideLine: guideLine))
    }
    static func ask(_ questions: [QuestionDraft]) -> String {
        json(InvestigateOutput(outcome: .questions, questions: questions, report: nil, answer: nil, guideLine: nil))
    }
    static func reply(_ text: String) -> String {
        json(InvestigateOutput(outcome: .answer, questions: nil, report: nil, answer: text, guideLine: nil))
    }
    static func check(_ verdicts: [String: Verdict] = ["c1": .confirmed], quote: ReportBody.ClaimDraft.Quote = quote) -> String {
        json(CheckOutput(verdicts: verdicts.map { .init(claimID: $0.key, verdict: $0.value, note: "Read again.", evidence: [quote]) }))
    }
    static func change(_ commands: [String] = [], title: String = "Move orders", summary: String = "Adds a script that moves the orders.") -> String {
        json(ChangeOutput(summary: summary, notes: ["Look at the script"], commandsNeeded: commands.map { .init(command: $0, why: "It makes a file.") },
                          pullRequestTitle: title, pullRequestBody: "Moves the orders."))
    }

    /// A request that goes through without a hitch. `first` steps are tried before these.
    static func steps(first: [TestApp.Step] = [], questions: [QuestionDraft] = [], type: RequestType = .dataChange) -> [TestApp.Step] {
        first + [
            .init(when: answeredTask, answer: report()), .init(when: reviseTask, answer: report(reportBody("Move 11 orders to 15 January"))),
            .init(when: askTask, answer: reply("It's in src/orders.py:6.")),
            .init(when: sortTask, answer: sort(type)), .init(when: gatherTask, answer: gather(questions)),
            .init(when: briefTask, answer: brief()), .init(when: checkTask, answer: check()),
            .init(when: investigateTask, answer: report())]
    }
}
