import XCTest
@testable import MeetingKit

final class EnglishLettersTests: XCTestCase {
    func testWritesHindiAsPeopleTypeIt() {
        let words = [
            "रिपोर्ट कल तक चाहिए।": "riport kal tak chaahie.",
            "ऑर्डर पेज": "ordar pej",
            "करके": "karke",
            "मदद": "madad",
            "सरकार": "sarkaar",
            "समझना": "samajhnaa",
            "हैं": "hain",
            "फ़ाइल सेव करें": "faail sev karen",
            "न": "na"
        ]
        for (hindi, expected) in words { XCTAssertEqual(EnglishLetters.write(hindi), expected) }
    }

    func testLeavesEnglishAlone() {
        XCTAssertEqual(EnglishLetters.write("Orders Portal, 2.5 lakh"), "Orders Portal, 2.5 lakh")
        XCTAssertEqual(EnglishLetters.write("Orders का total ५०"), "Orders kaa total 50")
        XCTAssertEqual(EnglishLetters.write(""), "")
    }
}
