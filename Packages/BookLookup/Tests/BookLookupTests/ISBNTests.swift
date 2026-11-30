import BookLookup
import Testing

/// A typed or scanned ISBN: ISBN-10 and ISBN-13 checksums, normalised to ISBN-13 with hyphens and spaces stripped.
@Suite struct ISBNTests {
    @Test(arguments: [
        ("9784334751364", "9784334751364"),
        ("978-4-334-75136-4", "9784334751364"),
        ("978 4 334 75136 4", "9784334751364"),
        (" 4-334-75136-9 ", "9784334751364"),
        ("0306406152", "9780306406157"),
        ("0-8044-2957-X", "9780804429573"),
        ("080442957x", "9780804429573"),
        ("9791090636071", "9791090636071"),
        // Typed with a Japanese keyboard in full-width mode.
        ("９７８－４－３３４－７５１３６－４", "9784334751364"),
    ])
    func validISBNsNormaliseToISBN13(_ text: String, _ digits: String) {
        #expect(ISBN(text)?.digits == digits)
        #expect(ISBN(text)?.description == digits)
    }

    @Test(arguments: [
        "9784334751365", // the ISBN-13 check digit is wrong
        "0306406153", // the ISBN-10 check digit is wrong
        "4901234567894", // a valid EAN-13 barcode that is not an ISBN: no 978 or 979 prefix
        "97843347513", // too short
        "97843347513640", // too long
        "978433475136X", // X ends only an ISBN-10
        "08044X9573", // X is only ever the check digit
        "978-4-334-7513a-4",
        "",
    ])
    func invalidISBNsAreRejected(_ text: String) {
        #expect(ISBN(text) == nil)
    }

    @Test func japaneseISBNsAreThoseWithTheJapanGroupPrefix() {
        #expect(ISBN("9784334751364")?.isJapanese == true)
        #expect(ISBN("4334751369")?.isJapanese == true)
        #expect(ISBN("9780141439518")?.isJapanese == false)
        #expect(ISBN("9791090636071")?.isJapanese == false)
    }

    @Test func theSameBookIsTheSameISBNHoweverItWasWritten() {
        #expect(ISBN("4-334-75136-9") == ISBN("978-4-334-75136-4"))
    }
}
