import XCTest

/// Adding an account by hand on a simulator with OTPeek installed: the form must say, below
/// the fields, why "Add" cannot be pressed. Uses a public test secret only.
final class AddAccountUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.otpeek.app")
    private var addButton: XCUIElement { app.navigationBars["Add Account"].buttons["Add"] }

    private let needsName = "Enter an account name."
    private let needsSecret = "Enter the secret key."
    private let wrongCharacters = "Secret keys contain only the letters A–Z and the numbers 2–7."
    private let incomplete = "This secret key is incomplete or has a typo. Check it against the original."

    override func setUp() {
        continueAfterFailure = false
        app.launch()
        createVaultIfNeeded()
        openForm()
        XCTAssert(addButton.waitForExistence(timeout: 10), "the form did not open")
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

    // MARK: - Helpers

    private func createVaultIfNeeded() {
        let password = app.secureTextFields["Create Master Password"]
        guard password.waitForExistence(timeout: 8) else { return }
        type("add-account-check", into: password)
        type("add-account-check", into: app.secureTextFields["Confirm Password"])
        app.buttons["Create Vault"].tap()
        XCTAssert(app.buttons["Add Account"].waitForExistence(timeout: 20), "vault creation did not finish")
    }

    /// The large button is only there while the vault is empty.
    private func openForm() {
        let first = app.buttons["Add Account"]
        if first.waitForExistence(timeout: 3) { return first.tap() }
        app.navigationBars["Accounts"].buttons.firstMatch.tap()
        app.buttons["Add Manually"].firstMatch.tap()
    }

    private func type(_ text: String, into field: XCUIElement) {
        XCTAssert(field.waitForExistence(timeout: 10), "no field")
        field.tap()
        field.typeText(text)
    }

    /// Static texts come from the accessibility tree, so this is also what VoiceOver can reach.
    private func expect(_ reason: String, line: UInt = #line) {
        XCTAssert(app.staticTexts[reason].waitForExistence(timeout: 5), "missing: \(reason)", line: line)
    }

    private func expectGone(_ reason: String, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts[reason])
        XCTAssert(XCTWaiter.wait(for: [gone], timeout: 5) == .completed, "still shown: \(reason)", line: line)
    }

    private func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
