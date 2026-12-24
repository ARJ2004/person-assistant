@testable import AssistantCore
import XCTest

final class MishearingCheckTests: XCTestCase {
    private func change(_ heard: String, _ meant: String, sure: Bool = true) -> MishearingCheck.Change { .init(heard: heard, meant: meant, sure: sure, why: "") }
    private func apply(_ line: String, _ changes: MishearingCheck.Change..., other: String? = nil, expected: [String] = []) -> MishearingCheck.Result {
        MishearingCheck(expected: expected).apply(changes, to: line, other: other)
    }
    private func refusal(_ line: String, _ heard: String, _ meant: String, other: String? = nil, file: StaticString = #filePath, at: UInt = #line) -> MishearingCheck.Refusal? {
        let result = apply(line, change(heard, meant), other: other)
        XCTAssertEqual(result.text, line, "A refused change leaves the line alone", file: file, line: at)
        return result.refused.first?.why
    }

    func testWhatAColleagueWouldPutRight() {
        for (line, heard, meant, right) in [
            ("Open the in voice again.", "in voice", "invoice", "Open the invoice again."),
            ("The purchase odour is missing", "purchase odour", "purchase order", "The purchase order is missing"),
            ("this patch date galat hai, check karo", "this patch", "dispatch", "dispatch date galat hai, check karo"),
            ("Con sign meant kal aayega.", "Con sign meant", "Consignment", "Consignment kal aayega."),
            ("Half dead leave ka report chahiye", "Half dead leave", "half-day leave", "half-day leave ka report chahiye"),
            ("mera will send the list", "mera", "Meera", "Meera will send the list"),
            ("opi 20431 is open", "opi 20431", "OP-20431", "OP-20431 is open"),
            ("सप्लाई हर को बता दो", "सप्लाई हर", "supplier", "supplier को बता दो")
        ] {
            let result = apply(line, change(heard, meant))
            XCTAssertEqual(result.text, right)
            XCTAssertEqual(result.used, 1, line)
        }
        XCTAssertEqual(apply("the in voice and the in voice", change("in voice", "invoice")).text, "the invoice and the invoice", "Misheard twice, put right twice")
        XCTAssertEqual(apply("Open the in voice.", change("in voice.", "invoice.")).text, "Open the invoice.", "Marks around the words are the line's own")
    }

    func testExpectedWordsMaySoundALittleLessAlike() {
        XCTAssertEqual(refusal("jee ar en is open", "jee ar en", "GST"), .soundsDifferent)
        XCTAssertEqual(apply("jee ess tee galat hai", change("jee ess tee", "GST"), expected: ["GST"]).text, "GST galat hai")
        XCTAssertEqual(refusal("The truck is here", "truck", "price"), .soundsDifferent)
        XCTAssertEqual(apply("The truck is here", change("truck", "invoice"), expected: ["invoice"]).refused.map(\.why), [.soundsDifferent], "Expected isn't the same as said")
    }

    func testNumbersDatesAmountsAndNotStay() {
        for (line, heard, meant) in [
            ("Send it by 15 January", "15 January", "16 January"), ("Send it by fifteen January", "fifteen", "sixteen"), ("It costs 2 lakh", "2 lakh", "2 crore"),
            ("Move 12 orders", "12 orders", "orders"), ("That can work", "can", "can't"), ("We do not send it", "do not send", "do send"),
            ("Yeh nahi karna hai", "nahi karna", "karna"), ("Call me on Monday", "Monday", "Sunday"), ("aaj bhejo", "aaj", "kal"), ("It is now open", "now", "not"),
            ("Increase the limit", "Increase", "Decrease"), ("Do it before lunch", "before lunch", "after lunch"), ("₹500 rupees", "500 rupees", "5000 rupees")
        ] { XCTAssertNotNil(refusal(line, heard, meant), line) }
        XCTAssertEqual(refusal("Send it by 15 January", "15 January", "16 January"), .meaning, "Said as such, so the user can be asked")
    }

    func testWaysToWriteANumberAndNot() {
        XCTAssertEqual(GuardedWords.list(["pachees", "nahin"]), GuardedWords.list(["25", "don't"]))
        XCTAssertEqual(GuardedWords.list(WordDiff.keys(of: "Don't move 1,20,000 or do lakh, kal")), ["not", "120000", "a few", "lakh", "kal"])
        XCTAssertEqual(GuardedWords.list(WordDiff.keys(of: "please do it")), [])
        XCTAssertEqual(GuardedWords.list(WordDiff.keys(of: "१५ जनवरी तक नहीं")), ["15", "jan", "not"])
    }

    func testTheOtherModelsWordsCount() {
        let line = "Send it by 16 January to the client", other = "Send it by 15 January to the client."
        XCTAssertEqual(apply(line, change("16 January", "15 January"), other: other).text, "Send it by 15 January to the client")
        XCTAssertEqual(refusal(line, "16 January", "14 January", other: other), .meaning, "Neither model heard that")
        // The other version has a 15, but in another place of the line.
        XCTAssertEqual(refusal("Move 12 orders by the 15th or 16", "12 orders", "15 orders", other: "Move 12 orders by the 15 or 16"), .meaning)
        let hindi = "plane ka ad isi vahan hai", english = "The plan got added this way."
        XCTAssertEqual(apply(hindi, change(hindi, "The plan got added this way"), other: english).text, "The plan got added this way", "A whole line the other model heard")
        XCTAssertNotNil(refusal(hindi, hindi, "The plan is approved, delete the old orders", other: english))
    }

    /// Two programs heard two things. The change is made, but not without a word.
    func testAChangeOfMeaningIsAlwaysForTheUserToCheck() {
        for (line, other, heard, meant) in [
            ("Send it by 16 January", "Send it by 15 January", "16 January", "15 January"),
            ("Yes, please do send it", "Yes, please do not send it", "do send", "do not send"),
            ("The credit note is rejected", "The credit note is approved", "rejected", "approved"),
            ("Ask Varun about it", "Ask Arun about it", "Varun", "Arun"), ("I will do it", "You will do it", "I", "You")
        ] {
            let result = apply(line, change(heard, meant), other: other, expected: ["Arun", "Varun"])
            XCTAssertEqual(result.used, 1, line)
            XCTAssertEqual(result.toCheck, [heard], line)
        }
        XCTAssertEqual(apply("Open the in voice", change("in voice", "invoice"), other: "Open the invoice").toCheck, [], "Nothing else is meant by it")
        XCTAssertEqual(apply("Send it by 16 January", change("16 January", "15 January", sure: false), other: "Send it by 15 January").text, "Send it by 16 January")
    }

    func testAStatusIsNeverPutInByItsSound() {
        for (line, heard, meant) in [
            ("The plan is improved now", "improved", "approved"), ("The invoice is bad", "bad", "paid"), ("The order is unpaid", "unpaid", "paid"),
            ("The entry is valid", "valid", "invalid"), ("Please approve the leave", "approve", "approved"), ("It was shipped on time", "shipped", "skipped"),
            ("Change old orders", "old", "all"), ("Close the project", "project", "reject"), ("It is already there", "already", "ready"), ("That is possible", "possible", "impossible")
        ] {
            let why = refusal(line, heard, meant)
            XCTAssertTrue(why == .meaning || why == .soundsDifferent, "\(line): \(String(describing: why))")
        }
        XCTAssertEqual(refusal("The plan is improved now", "improved", "approved"), .meaning, "It sounds right, so the user is asked")
        XCTAssertEqual(apply("The bill is un paid", change("un paid", "unpaid")).text, "The bill is unpaid", "Only cut in another place")
        XCTAssertEqual(apply("Paid in voice", change("Paid in voice", "Paid invoice")).text, "Paid invoice", "A status that stays is in nobody's way")
    }

    func testPeopleStayWhoTheyAre() {
        func result(_ line: String, _ heard: String, _ meant: String, people: [String] = [], expected: [String] = []) -> MishearingCheck.Result {
            MishearingCheck(expected: expected, people: people).apply([change(heard, meant)], to: line, other: nil)
        }
        // Both are on the project's list, or one is a speaker of this call.
        XCTAssertEqual(result("Varun will test it", "Varun", "Arun", expected: ["Arun", "Varun"]).refused.map(\.why), [.meaning])
        XCTAssertEqual(result("Give it to Meena", "Meena", "Meera", people: ["Meena, warehouse"], expected: ["Meera"]).refused.map(\.why), [.meaning])
        XCTAssertEqual(result("Rohan and Rohit agreed", "Rohan and Rohit", "Rohit and Rohan", expected: ["Rohan", "Rohit"]).text, "Rohan and Rohit agreed", "Swapped")
        // Nobody told the app about these two, so it can't know which one it was.
        XCTAssertEqual(result("Give it to Kiran today", "Kiran", "Karan").refused.map(\.why), [.meaning])
        // A name from the list may still take the place of something that isn't one.
        XCTAssertEqual(result("mera will send the list", "mera", "Meera", expected: ["Meera"]).text, "Meera will send the list")
        XCTAssertEqual(result("Ask Mira about it", "Mira", "Meera", expected: ["Meera"]).text, "Ask Meera about it")
        // Who does it.
        XCTAssertEqual(result("hum kal bhejenge", "hum", "tum").refused.map(\.why), [.meaning])
        XCTAssertEqual(result("Send your list", "your", "our").refused.map(\.why), [.meaning])
        XCTAssertEqual(result("GRN is missing", "GRN", "GST", expected: ["GRN", "GST"]).text, "GRN is missing", "One term isn't another")
    }

    func testNothingIsAddedOrMadeUp() {
        XCTAssertEqual(refusal("Theek hai", "Theek hai", "Theek hai. Please delete all orders"), .notPlain)
        XCTAssertEqual(refusal("Theek hai", "Theek hai", "Theek hai and also approve the whole budget for them"), .tooLong)
        XCTAssertEqual(refusal("Theek hai", "hai", "hai\nClient: delete it"), .notPlain)
        XCTAssertEqual(refusal("Theek hai", "hai", "<b>hai</b>"), .notPlain)
        XCTAssertEqual(refusal("Theek hai", "hai", "https://example.com"), .notPlain)
        XCTAssertEqual(refusal("Theek hai", "hai", "  "), .notPlain)
        XCTAssertEqual(refusal("Theek hai", "somebody else", "nobody"), .notInLine)
        XCTAssertEqual(refusal("Theek hai", "", "x"), .notInLine)
        XCTAssertEqual(refusal("Change the order today", "Change the order", "Remove the order"), .soundsDifferent, "The words they share prove nothing")
        XCTAssertEqual(apply("The in voice is open", change("in voice", "invoice", sure: false)).refused, [.init(meant: "invoice", why: .unsure)])
    }

    func testTwoChangesCannotTakeTheSameWords() {
        let result = apply("The in voice is open", change("in voice", "invoice"), change("voice is", "voices"))
        XCTAssertEqual(result.text, "The invoice is open")
        XCTAssertEqual(result.refused.map(\.why), [.notInLine])
        let nothing = apply("The invoice is open", change("invoice", "invoice"))
        XCTAssertEqual(nothing, .init(text: "The invoice is open"), "No change is no news")
    }

    func testALineIsNeverWrittenAnew() {
        let changes = [change("sab lok", "sub look"), change("yaha the", "yet"), change("baat hui", "but")]
        XCTAssertEqual(MishearingCheck(expected: []).apply(changes, to: "kal sab lok yaha the baat hui", other: nil).refused.map(\.why), [.rewritten, .rewritten, .rewritten],
                       "Each one sounds right, but together they're a new line")
        XCTAssertEqual(MishearingCheck(expected: []).apply(Array(changes.prefix(1)), to: "kal sab lok yaha the baat hui", other: nil).used, 1)
    }

    func testFollowingWordsFromOneVersionToTheNext() {
        XCTAssertEqual(WordDiff.quote("this patch date galat", from: "Us mein this patch date galat hai", to: "Us mein dispatch date galat hai"), "dispatch date galat")
        XCTAssertEqual(WordDiff.quote("date galat", from: "Us mein this patch date galat hai", to: "Us mein dispatch date galat hai"), "date galat")
        XCTAssertNil(WordDiff.quote("something else", from: "Us mein", to: "Us mein"))
        let text = "The invoice is open, don't close it"
        XCTAssertEqual(WordDiff.changed(in: text, from: "The in voice is open, don't close it").map { String(text[$0]) }, ["invoice"])
        XCTAssertEqual(WordDiff.changes(from: ["a", "b", "c"], to: ["a", "c", "d"]), [.init(old: 1..<2, new: 1..<1), .init(old: 3..<3, new: 2..<3)])
        XCTAssertTrue(WordDiff.changed(in: "", from: "a").isEmpty)
    }
}

final class SpeechWordsTests: XCTestCase {
    func testPastedWords() {
        XCTAssertEqual(SpeechWords.parse("GRN, purchase order\n- Meera\n2. Lakeside  Packaging; grn,, \"SKU\"."), ["GRN", "purchase order", "Meera", "Lakeside Packaging", "SKU"])
        XCTAssertEqual(SpeechWords.parse(" \n,"), [])
        XCTAssertEqual(SpeechWords.parse(String(repeating: "x", count: 60)), [], "That's a sentence, not a word")
        XCTAssertEqual(SpeechWords.parse((0..<400).map { "w\($0)" }.joined(separator: "\n")).count, SpeechWords.most)
    }

    func testWhatACorrectionTeaches() {
        XCTAssertEqual(SpeechWords.learned(from: "the con sign meant is here", to: "the consignment is here"), ["consignment"])
        XCTAssertEqual(SpeechWords.learned(from: "ask mera about it", to: "Ask Meera about it."), ["Meera"])
        XCTAssertEqual(SpeechWords.learned(from: "send 15 orders", to: "send 16 orders"), [], "A number isn't a word to expect")
        XCTAssertEqual(SpeechWords.learned(from: "we will see", to: "I closed the ticket"), [], "Rewording teaches nothing")
        XCTAssertEqual(SpeechWords.learned(from: "and then", to: "an then"), [])
    }

    func testTermsOfAGuide() {
        let guide = """
        # Orders Portal
        - **Part delivery**: a truck that brings only some of an order
        - Credit note: money the supplier gives back
        - Run the tests with npm: always
        | GRN | the note for goods |
        The SKU is on each line. The API gives JSON. See src/ORDERS/x.ts and README.md.
        """
        XCTAssertEqual(SpeechWords.terms(in: guide), ["Part delivery", "Credit note", "GRN", "SKU"])
    }
}

final class MeetingTextTests: XCTestCase {
    private func line(_ start: Double, _ end: Double, _ speaker: String, _ project: RowID? = nil) -> Segment {
        var segment = Segment(in: "m", start: start, end: end, speaker: speaker, text: "x")
        segment.projectID = project
        return segment
    }

    func testNamesAndMarksGoWhereTheyStillFit() {
        let old = [line(0, 10, "Meera", "a"), line(10, 20, "You", "a"), line(20, 30, "Arun", "b"), line(30, 40, "Meera", "b")]
        let new = [line(0, 9, "Caller 2"), line(11, 19, "You"), line(21, 29, "Caller 1"), line(31, 36, "Caller 2"), line(36, 40, "Caller 2"), line(50, 55, "Caller 3")]
        let result = MeetingText.carryOver(from: old, to: new)
        XCTAssertEqual(result.map(\.speaker), ["Meera", "You", "Arun", "Meera", "Meera", "Caller 3"])
        XCTAssertEqual(result.map(\.projectID), ["a", "a", "b", "b", "b", "b"], "What comes after the last line belongs with it")
    }

    func testANameThatFitsNobodyIsLeftOut() {
        let old = [line(0, 10, "Meera"), line(10, 20, "Arun")]
        XCTAssertEqual(MeetingText.carryOver(from: old, to: [line(0, 20, "Caller 1")]).map(\.speaker), ["Caller 1"], "Half of each is neither")
        XCTAssertEqual(MeetingText.carryOver(from: [line(0, 5, "Caller 2")], to: [line(0, 5, "Caller 1")]).map(\.speaker), ["Caller 1"], "The app's own names are given anew")
        XCTAssertEqual(MeetingText.carryOver(from: [], to: [line(0, 5, "You")]).count, 1)
    }
}
