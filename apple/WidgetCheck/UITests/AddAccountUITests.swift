import XCTest

/// Adding an account by hand on a simulator with OTPeek installed: the form must say, below
/// the fields, why "Add" cannot be pressed. Uses a public test secret only.
final class AddAccountUITests: FormUITestCase {
    private let needsSecret = "Enter the secret key."
    private let wrongCharacters = "Secret keys contain only the letters A–Z and the numbers 2–7."
    private let incomplete = "This secret key is incomplete or has a typo. Check it against the original."

    override func setUp() {
        super.setUp()
        openAddForm()
        // Report every missing reason, not only the first one.
        continueAfterFailure = true
    }

    func testEmptyFormSaysWhatIsMissing() {
        expect(needsName)
        expect(needsSecret)
        XCTAssertFalse(addButton.isEnabled)
        attachScreenshot("empty")
    }

    func testBlankNameIsNotAName() {
        type("   ", into: app.textFields["Account Name (e.g., email)"])
        type("JBSWY3DPEHPK3PXP", into: app.secureTextFields["Secret Key"])
        expect(needsName)
        XCTAssertFalse(addButton.isEnabled, "a name of spaces was accepted")
    }

    func testWrongCharactersAreExplained() {
        type("me@example.com", into: app.textFields["Account Name (e.g., email)"])
        expectGone(needsName)
        type("JBSW0189", into: app.secureTextFields["Secret Key"])
        expect(wrongCharacters)
        XCTAssertFalse(addButton.isEnabled)
        attachScreenshot("wrong")
    }

    func testIncompleteSecretIsExplainedAndClearsWhenFinished() {
        type("me@example.com", into: app.textFields["Account Name (e.g., email)"])
        let secret = app.secureTextFields["Secret Key"]
        type("JBS", into: secret)
        expect(incomplete)
        XCTAssertFalse(addButton.isEnabled, "a secret the vault rejects was accepted")
        attachScreenshot("incomplete")
        secret.typeText("WY3DPEHPK3PXP")
        expectGone(incomplete)
        XCTAssert(addButton.isEnabled)
        attachScreenshot("ready")
    }

    func testSecretInGroupsIsAccepted() {
        let name = "groups-\(Int(Date().timeIntervalSince1970))"
        type(name, into: app.textFields["Account Name (e.g., email)"])
        type("jbsw-y3dp ehpk-3pxp", into: app.secureTextFields["Secret Key"])
        XCTAssert(addButton.isEnabled, "spaces and hyphens between groups were rejected")
        guard addButton.isEnabled else { return }
        addButton.tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10), "the account was not added")
    }
}
