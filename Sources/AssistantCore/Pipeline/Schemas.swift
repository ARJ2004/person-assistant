import Foundation

/// The form each step's answer must take. Kept shallow, with no "format" keyword because it isn't enforced.
enum Schemas {
    static func text(_ schema: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func object(_ properties: [String: Any], optional: Set<String> = []) -> [String: Any] {
        ["type": "object", "properties": properties, "additionalProperties": false,
         "required": properties.keys.filter { !optional.contains($0) }.sorted()]
    }
    private static func list(_ items: [String: Any], min: Int? = nil, max: Int? = nil) -> [String: Any] {
        var result: [String: Any] = ["type": "array", "items": items]
        result["minItems"] = min
        result["maxItems"] = max
        return result
    }
    private static func string(_ description: String? = nil) -> [String: Any] {
        description.map { ["type": "string", "description": $0] } ?? ["type": "string"]
    }
    private static func choice(_ values: [String]) -> [String: Any] { ["type": "string", "enum": values] }

    private static func questions(max: Int) -> [String: Any] {
        list(object([
            "text": string("One question, in plain words"),
            "depends": string("What changes with the answer"),
            "choices": list(string(), min: 2, max: 4),
            "suggestion": string("One of the choices, copied exactly")
        ]), max: max)
    }

    private static func evidence(withLookups: Bool) -> [String: Any] {
        guard withLookups else {
            return list(object([
                "file": string("Path from the project folder"),
                "line": ["type": "integer"],
                "quote": string("One to three lines copied exactly from the file, without line numbers")
            ]))
        }
        return list(object([
            "file": string("Path from the project folder. Leave it out for a look-up"),
            "line": ["type": "integer"],
            "lookup": string("The id of a look-up, such as L2, when the quote is from its rows"),
            "quote": string("One to three lines copied exactly from the file, without line numbers, or a value or row from the look-up")
        ], optional: ["file", "line", "lookup"]))
    }

    /// What a step may ask of the project's database. Left out of the form when there's none, or when no round is left.
    private static var lookups: [String: Any] {
        list(object(["id": string("L1, L2 and so on"), "sql": string("One query that only reads"),
                     "why": string("What it finds out, in a few plain words, such as \"The invoice and its status\"")], optional: ["id"]),
             max: DatabaseFlow.mostInARound)
    }

    static var sort: String {
        text(object(["type": choice(RequestType.allCases.map(\.rawValue)),
                     "title": string("At most 80 characters, no full stop"), "reason": string()]))
    }

    static func gather(questionsLeft: Int, mayLook: Bool = false) -> String {
        var fields: [String: Any] = [
            "places": list(object([
                "kind": choice(["file", "table", "screen", "api"]), "name": string(), "file": string(),
                "line": ["type": "integer"], "why": string("What it does for this request, in a few words")
            ], optional: ["file", "line"])),
            "similar": list(object(["request_id": string(), "why": string()])),
            "guesses": list(string()),
            "questions": questions(max: questionsLeft)
        ]
        if mayLook { fields["lookups"] = lookups }
        return text(object(fields, optional: ["lookups"]))
    }

    static var brief: String {
        text(object([
            "goal": string(),
            "background": list(object(["text": string(), "status": choice(["known", "guess"])])),
            "limits": list(string()),
            "finished_when": list(string())
        ]))
    }

    private static func report(withLookups: Bool) -> [String: Any] {
        var fields: [String: Any] = [
            "one_line": string("The request in one sentence"),
            "claims": list(object([
                "id": string("c1, c2 and so on"), "text": string(),
                "status": choice(["found", "guess", "not_found"]), "evidence": evidence(withLookups: withLookups)
            ])),
            "today": list(string("A claim id")),
            "changes": list(object([
                "area": choice(["screen", "api", "table", "report", "email", "approval", "other"]),
                "text": string(), "claims": list(string("A claim id"))
            ])),
            "options": list(object([
                "title": string(), "steps": list(string()), "risk": choice(["low", "medium", "high"]),
                "risk_why": string()
            ]), min: 1),
            "test": list(string()),
            "undo": list(string()),
            "open_questions": list(string()),
            "reply": object(["english": string(), "hinglish": string("Hindi in Latin letters, mixed with English")]),
            "data_change": object([
                "count_query": string(), "depends": list(string("A claim id")), "script": string(),
                "expected_rows": string(), "undo_script": string()
            ])
        ]
        if withLookups {
            fields["data"] = list(object(["text": string("One sentence on what the database holds now"), "lookup": string("The id of the look-up that shows it")]))
        }
        return object(fields, optional: ["data_change", "data"])
    }

    /// `withLookups` when the report may rest on look-ups, `mayLook` when more of them can be asked for.
    static func investigate(questionsLeft: Int, mayAnswer: Bool, withLookups: Bool = false, mayLook: Bool = false) -> String {
        var outcomes = ["report"]
        if questionsLeft > 0 { outcomes.append("questions") }
        if mayAnswer { outcomes.append("answer") }
        if mayLook { outcomes.append("lookups") }
        var fields: [String: Any] = [
            "outcome": choice(outcomes),
            "questions": questions(max: questionsLeft),
            "report": report(withLookups: withLookups),
            "answer": string("Only when outcome is answer"),
            "guide_line": string("Only after a correction: one line for the project guide")
        ]
        if mayLook { fields["lookups"] = lookups }
        return text(object(fields, optional: ["questions", "report", "answer", "guide_line", "lookups"]))
    }

    static var check: String { checking() }
    static func checking(withLookups: Bool = false, mayLook: Bool = false) -> String {
        var fields: [String: Any] = ["verdicts": list(object([
            "claim_id": string(), "verdict": choice(["confirmed", "not_confirmed"]),
            "note": string("One sentence"), "evidence": evidence(withLookups: withLookups)
        ]))]
        if mayLook { fields["lookups"] = lookups }
        return text(object(fields, optional: ["lookups"]))
    }

    static var findRequests: String {
        text(object(["requests": list(object([
            "title": string("At most 80 characters"), "summary": string(),
            "quote": string("The words that ask for it, copied exactly from one line"),
            "line": ["type": "integer", "description": "The number at the start of that line"]
        ]))]))
    }

    static var correct: String {
        text(object([
            "fixes": list(object([
                "line": ["type": "integer", "description": "The number at the start of the line"],
                "changes": list(object([
                    "heard": string("The words as they stand in the line, copied exactly, and no more than have to change"),
                    "meant": string("What was really said, with the same number of words or nearly so"),
                    "sure": ["type": "boolean", "description": "False when it's a guess"],
                    "why": string("At most ten words")
                ]), min: 1, max: 20)
            ]), max: 200),
            "unclear": list(object([
                "line": ["type": "integer", "description": "The number at the start of the line"],
                "why": string("What can't be made out, in at most ten plain words")
            ]), max: 200)
        ]))
    }

    static var change: String {
        text(object([
            "summary": string("What changed, in two or three sentences"),
            "notes": list(string("Anything the reviewer should look at")),
            "commands_needed": list(object(["command": string(), "why": string()])),
            "pull_request_title": string(), "pull_request_body": string()
        ]))
    }

    static var setup: String {
        text(object([
            "guide": string("The whole guide in Markdown, under 60 lines"),
            "questions": questions(max: 6),
            "check_commands": list(object(["command": string(), "why": string()])),
            "words": list(string("A name or word a client would use for this project"))
        ]))
    }
}
