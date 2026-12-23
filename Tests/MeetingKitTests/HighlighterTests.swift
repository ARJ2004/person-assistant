import XCTest
@testable import MeetingKit

final class HighlighterTests: XCTestCase {
    private func marks(_ text: String) -> [String] {
        Highlighter.marks(in: text).map { "\($0.kind.rawValue): \(text[$0.range])" }
    }

    func testEveryPatternIsValid() { XCTAssertEqual(Highlighter.patternCount, 17) }

    func testAmounts() {
        XCTAssertEqual(marks("it costs ₹1,20,000 for now"), ["amount: ₹1,20,000"])
        XCTAssertEqual(marks("around Rs. 500 each"), ["amount: Rs. 500"])
        XCTAssertEqual(marks("the budget is 2.5 lakh"), ["amount: 2.5 lakh"])
        XCTAssertEqual(marks("about 3 crore rupees"), ["amount: 3 crore rupees"])
        XCTAssertEqual(marks("pay 750 rupees"), ["amount: 750 rupees"])
        XCTAssertEqual(marks("add 18% tax"), ["amount: 18%"])
        XCTAssertEqual(marks("total ₹ 2 lakh 50 hazaar hoga"), ["amount: ₹ 2 lakh 50 hazaar"])
        XCTAssertEqual(marks("price 499/- only"), ["amount: 499/-"])
    }

    func testAmountsInHindi() {
        XCTAssertEqual(marks("डेढ़ लाख का बजट"), ["amount: डेढ़ लाख"])
        XCTAssertEqual(marks("₹२५,००० देना है"), ["amount: ₹२५,०००"])
        XCTAssertEqual(marks("५०० रुपये"), ["amount: ५०० रुपये"])
        XCTAssertEqual(marks("paanch hazaar ka order"), ["amount: paanch hazaar"])
    }

    func testIdsAndNumbers() {
        XCTAssertEqual(marks("check OP-20431 please"), ["number: OP-20431"])
        XCTAssertEqual(marks("bill INV/2024/118 is wrong"), ["number: INV/2024/118"])
        XCTAssertEqual(marks("show 25 rows"), ["number: 25"])
        XCTAssertEqual(marks("२५ लोग"), ["number: २५"])
    }

    func testDates() {
        XCTAssertEqual(marks("send it by 12/03/2026"), ["date: 12/03/2026"])
        XCTAssertEqual(marks("live on 5th March"), ["date: 5th March"])
        XCTAssertEqual(marks("before March 12, 2026 then"), ["date: March 12, 2026"])
        XCTAssertEqual(marks("15 tarikh tak"), ["date: 15 tarikh"])
        XCTAssertEqual(marks("१५ मार्च तक"), ["date: १५ मार्च"])
        XCTAssertEqual(marks("call at 5:30 pm"), ["date: 5:30 pm"])
        XCTAssertEqual(marks("we need it by friday"), ["date: friday"])
    }

    func testNames() {
        XCTAssertEqual(marks("please ask Meera about it"), ["name: Meera"])
        XCTAssertEqual(marks("Ask Meera Nair about it."), ["name: Meera Nair"])
        XCTAssertEqual(marks("the Orders Portal is slow"), ["name: Orders Portal"])
        XCTAssertEqual(marks("Please send it. Then wait."), [])
    }

    func testMarksAreInOrderAndNeverOverlap() {
        let text = "Meera said OP-20431 costs ₹2 lakh, due 5 March, and 40 users in Pune need it by 6 pm."
        let found = Highlighter.marks(in: text)
        XCTAssertGreaterThanOrEqual(found.count, 6)
        for (mark, next) in zip(found, found.dropFirst()) {
            XCTAssertLessThanOrEqual(mark.range.upperBound, next.range.lowerBound)
        }
        XCTAssertEqual(Set(found.map(\.kind)), Set(Highlighter.Mark.Kind.allCases))
    }

    func testOrdinaryTextHasNoMarks() {
        XCTAssertEqual(marks(""), [])
        XCTAssertEqual(marks("we should do this and a few more things"), [])
        XCTAssertEqual(marks("यह ठीक है"), [])
    }
}
