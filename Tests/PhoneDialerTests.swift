import XCTest
@testable import JarvisWatch

final class PhoneDialerTests: XCTestCase {
    private let sampleContacts: [DialContact] = [
        DialContact(id: "1", displayName: "Папа", givenName: "Папа",
                    phones: [DialPhone(label: "мобильный", number: "+7 (999) 111-22-33")]),
        DialContact(id: "2", displayName: "Папа Работа", givenName: "Папа", familyName: "Работа",
                    phones: [DialPhone(label: "рабочий", number: "+7 495 000-11-22")]),
        DialContact(id: "3", displayName: "Мама", givenName: "Мама",
                    phones: [
                        DialPhone(label: "мобильный", number: "+7 999 333-44-55"),
                        DialPhone(label: "домашний", number: "+7 495 777-88-99"),
                    ]),
        DialContact(id: "4", displayName: "Саня Горовой", givenName: "Саня", familyName: "Горовой",
                    phones: [DialPhone(label: "iPhone", number: "+79992223344")]),
        DialContact(id: "5", displayName: "Саня Иванов", givenName: "Саня", familyName: "Иванов",
                    phones: [DialPhone(label: "мобильный", number: "+79995556677")]),
        DialContact(id: "6", displayName: "Давид", givenName: "Давид",
                    phones: [DialPhone(label: "мобильный", number: "+79998887766")]),
        DialContact(id: "7", displayName: "Сергей Петров", givenName: "Сергей", familyName: "Петров",
                    phones: [DialPhone(label: "мобильный", number: "+79994445566")]),
        DialContact(id: "8", displayName: "Александра", givenName: "Александра",
                    phones: [DialPhone(label: "мобильный", number: "+79990001100")]),
        DialContact(id: "9", displayName: "Александр", givenName: "Александр",
                    phones: [DialPhone(label: "мобильный", number: "+79990002200")]),
        DialContact(id: "10", displayName: "Павел", givenName: "Павел",
                    phones: [DialPhone(label: "мобильный", number: "+79990003300")]),
        DialContact(id: "11", displayName: "Alex", givenName: "Alex",
                    phones: [DialPhone(label: "mobile", number: "+1 555 010-2030")]),
        DialContact(id: "12", displayName: "Дима Петров", givenName: "Дима", familyName: "Петров",
                    phones: [DialPhone(label: "мобильный", number: "+79991230000")]),
    ]

    func testPhoneSanitizationAndTelURL() {
        XCTAssertEqual(PhoneMatcher.sanitizePhone("+7 (999) 123-45-67"), "+79991234567")
        XCTAssertEqual(PhoneMatcher.sanitizePhone("112"), "112")
        XCTAssertEqual(PhoneMatcher.sanitizePhone("12"), "")
        XCTAssertEqual(PhoneMatcher.telURL(for: "+7 999 123 45 67")?.absoluteString, "tel:+79991234567")
        XCTAssertNil(PhoneMatcher.telURL(for: "ab"))
    }

    func testDirectNumberTargetDetection() {
        if case .directNumber(_, let sanitized) = PhoneMatcher.resolve(target: "+7 999 123-45-67", contacts: []) {
            XCTAssertEqual(sanitized, "+79991234567")
        } else {
            XCTFail("Expected directNumber match")
        }
        XCTAssertEqual(PhoneMatcher.resolve(target: "папе", contacts: []), .notFound)
    }

    func testRussianInflectionMatching() {
        if case .dial(let papa, let number) = PhoneMatcher.resolve(target: "папе", contacts: sampleContacts) {
            XCTAssertEqual(papa.displayName, "Папа")
            XCTAssertEqual(number, "+79991112233")
        } else {
            XCTFail("Expected Папа for папе")
        }

        if case .dial(let david, _) = PhoneMatcher.resolve(target: "Давиду", contacts: sampleContacts) {
            XCTAssertEqual(david.displayName, "Давид")
        } else {
            XCTFail("Expected Давид for Давиду")
        }

        if case .dial(let sergey, _) = PhoneMatcher.resolve(target: "Сергею", contacts: sampleContacts) {
            XCTAssertEqual(sergey.displayName, "Сергей Петров")
        } else {
            XCTFail("Expected Сергей Петров for Сергею")
        }

        if case .dial(let pavel, _) = PhoneMatcher.resolve(target: "Павлу", contacts: sampleContacts) {
            XCTAssertEqual(pavel.displayName, "Павел")
        } else {
            XCTFail("Expected Павел for Павлу")
        }

        if case .dial(let gorovoy, _) = PhoneMatcher.resolve(target: "Горовому", contacts: sampleContacts) {
            XCTAssertEqual(gorovoy.displayName, "Саня Горовой")
        } else {
            XCTFail("Expected Саня Горовой for Горовому")
        }

        if case .dial(let alexandra, _) = PhoneMatcher.resolve(target: "Александре", contacts: sampleContacts) {
            XCTAssertEqual(alexandra.displayName, "Александра")
        } else {
            XCTFail("Expected Александра to outrank Александр for Александре")
        }

        if case .dial(let alex, _) = PhoneMatcher.resolve(target: "Алексу", contacts: sampleContacts) {
            XCTAssertEqual(alex.displayName, "Alex")
        } else {
            XCTFail("Expected Latin contact Alex for Алексу")
        }
    }

    func testDoesNotDialWrongPersonWhenSurnameDiffers() {
        XCTAssertEqual(PhoneMatcher.resolve(target: "Диме Козлову", contacts: sampleContacts), .notFound)
    }

    func testAmbiguousContactsAndAmbiguousNumbers() {
        if case .ambiguousContacts(let candidates) = PhoneMatcher.resolve(target: "Сане", contacts: sampleContacts) {
            XCTAssertEqual(candidates.map(\.displayName), ["Саня Горовой", "Саня Иванов"])
        } else {
            XCTFail("Expected ambiguousContacts for Сане")
        }

        if case .ambiguousNumbers(let mama, let phones) = PhoneMatcher.resolve(target: "Маме", contacts: sampleContacts) {
            XCTAssertEqual(mama.displayName, "Мама")
            XCTAssertEqual(phones.count, 2)
        } else {
            XCTFail("Expected ambiguousNumbers for Маме")
        }
    }

    func testDeduplicatesDuplicateCardsWithIdenticalSingleNumber() {
        let duplicated = [
            DialContact(id: "icloud", displayName: "Брат", givenName: "Брат",
                        phones: [DialPhone(number: "+7 999 101-20-30")]),
            DialContact(id: "sim", displayName: "Брат", givenName: "Брат",
                        phones: [DialPhone(number: "+79991012030")]),
        ]
        if case .dial(let contact, let number) = PhoneMatcher.resolve(target: "брату", contacts: duplicated) {
            XCTAssertEqual(contact.displayName, "Брат")
            XCTAssertEqual(number, "+79991012030")
        } else {
            XCTFail("Expected duplicate cards with identical number to dial directly")
        }
    }

    func testPendingCallResolution() {
        let candidates = [sampleContacts[3], sampleContacts[4]]
        XCTAssertEqual(
            PendingCallResolution.resolve("Горовому", for: .chooseContact(candidates)),
            .dial(sampleContacts[3], "+79992223344")
        )
        XCTAssertEqual(
            PendingCallResolution.resolve("второму", for: .chooseContact(candidates)),
            .dial(sampleContacts[4], "+79995556677")
        )
        XCTAssertEqual(
            PendingCallResolution.resolve("отмена", for: .chooseContact(candidates)),
            .cancelled
        )

        let mama = sampleContacts[2]
        XCTAssertEqual(
            PendingCallResolution.resolve("домашний", for: .chooseNumber(mama, mama.phones)),
            .dial(mama, "+74957778899")
        )
        XCTAssertEqual(
            PendingCallResolution.resolve("на 4455", for: .chooseNumber(mama, mama.phones)),
            .dial(mama, "+79993334455")
        )
    }
}
