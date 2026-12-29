import XCTest

/// Adding an account by hand on a simulator with OTPeek installed: the form must say, below
/// the fields, why "Add" cannot be pressed. Uses a public test secret only.
final class AddAccountUITests: FormUITestCase {
    private let needsSecret = "Enter the setup key."
    private let wrongCharacters = "Setup keys contain only the letters A–Z and the numbers 2–7."
    private let incomplete = "This setup key is incomplete or has a typo. Check it against the original."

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
        type("   ", into: app.textFields["Your email or user name there"])
        type("JBSWY3DPEHPK3PXP", into: app.secureTextFields["Setup key"])
        expect(needsName)
        XCTAssertFalse(addButton.isEnabled, "a name of spaces was accepted")
    }

    func testWrongCharactersAreExplained() {
        type("me@example.com", into: app.textFields["Your email or user name there"])
        expectGone(needsName)
        type("JBSW0189", into: app.secureTextFields["Setup key"])
        expect(wrongCharacters)
        XCTAssertFalse(addButton.isEnabled)
        attachScreenshot("wrong")
    }

    func testIncompleteSecretIsExplainedAndClearsWhenFinished() {
        type("me@example.com", into: app.textFields["Your email or user name there"])
        let secret = app.secureTextFields["Setup key"]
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
        type(name, into: app.textFields["Your email or user name there"])
        type("jbsw-y3dp ehpk-3pxp", into: app.secureTextFields["Setup key"])
        XCTAssert(addButton.isEnabled, "spaces and hyphens between groups were rejected")
        guard addButton.isEnabled else { return }
        addButton.tap()
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssert(row.waitForExistence(timeout: 10), "the account was not added")
    }

    // iOS offers to save the contents of a password field a few seconds after the form closes.
    // The secret must stay in the vault, not go to the Passwords app.

    func testAddedSecretIsNotOfferedToThePasswordsApp() {
        let name = fillForm()
        addButton.tap()
        XCTAssert(app.buttons["Options for \(name)"].waitForExistence(timeout: 10), "the account was not added")
        expectNoOfferToSave()
        attachScreenshot("added")
    }

    func testCancelledSecretIsNotOfferedToThePasswordsApp() {
        let name = fillForm()
        cancel()
        expectNoOfferToSave()
        XCTAssertFalse(app.buttons["Options for \(name)"].exists, "a cancelled account was added")
    }

    /// Swiping the form away would skip "Cancel", so it stays open while it holds a secret.
    func testSwipingDownKeepsAFormWithASecret() {
        swipeFormDown()
        XCTAssert(addButton.waitForNonExistence(timeout: 5), "an empty form did not close")
        openAddForm()
        _ = fillForm()
        swipeFormDown()
        XCTAssertFalse(addButton.waitForNonExistence(timeout: 5), "the form closed and lost the secret")
        attachScreenshot("swiped")
        if addButton.exists { cancel() }
        expectNoOfferToSave()
    }

    private func fillForm() -> String {
        let name = "secret-\(UUID().uuidString.prefix(8))"
        type(name, into: app.textFields["Your email or user name there"])
        type("JBSWY3DPEHPK3PXP", into: app.secureTextFields["Setup key"])
        return name
    }

    private func cancel() {
        app.navigationBars["Add Account"].buttons["Cancel"].tap()
        XCTAssert(addButton.waitForNonExistence(timeout: 8), "the form did not close")
    }

    private func swipeFormDown() {
        let bar = app.navigationBars["Add Account"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        bar.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
    }

    private func expectNoOfferToSave(line: UInt = #line) {
        XCTAssertFalse(app.buttons["Not Now"].waitForExistence(timeout: 15), "iOS offered to save the secret as a password", line: line)
    }
}
