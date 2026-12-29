import XCTest

/// Helpers for checking OTPeek's account forms on a simulator with a new or unlocked vault.
class FormUITestCase: XCTestCase {
    let app = XCUIApplication(bundleIdentifier: "com.otpeek.app")
    let needsName = "Enter an account name."
    var addButton: XCUIElement { app.navigationBars["Add Account"].buttons["Add"] }

    override func setUp() {
        continueAfterFailure = false
        app.launch()
        createVaultIfNeeded()
    }

    func createVaultIfNeeded() {
        guard answerFirstQuestion(timeout: 8) else { return }
        let password = app.secureTextFields["Create Master Password"]
        type("add-account-check", into: password)
        type("add-account-check", into: app.secureTextFields["Confirm Password"])
        app.buttons["set-password"].tap()
        closeFirstGuide()
        XCTAssert(app.buttons["Add Account"].waitForExistence(timeout: 20), "vault creation did not finish")
    }

    /// The large button is only there while the vault is empty.
    func openAddForm() {
        let first = app.buttons["Add Account"]
        if first.waitForExistence(timeout: 3) {
            first.tap()
        } else {
            app.navigationBars["Accounts"].buttons.firstMatch.tap()
            let item = app.buttons["Add Manually"].firstMatch
            item.tap()
            // On a busy Mac the menu may still be opening, and then it ignores the tap.
            if !addButton.waitForExistence(timeout: 5), item.exists { item.tap() }
        }
        XCTAssert(addButton.waitForExistence(timeout: 10), "the form did not open")
    }

    func type(_ text: String, into field: XCUIElement) {
        XCTAssert(field.waitForExistence(timeout: 10), "no field")
        field.tap()
        field.typeText(text)
    }

    /// Static texts come from the accessibility tree, so this is also what VoiceOver can reach.
    func expect(_ reason: String, line: UInt = #line) {
        XCTAssert(app.staticTexts[reason].waitForExistence(timeout: 5), "missing: \(reason)", line: line)
    }

    func expectGone(_ reason: String, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts[reason])
        XCTAssert(XCTWaiter.wait(for: [gone], timeout: 5) == .completed, "still shown: \(reason)", line: line)
    }

    func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}

extension XCTestCase {
    /// "Where are your codes now?" comes before the password. False if there is a vault already.
    func answerFirstQuestion(timeout: TimeInterval) -> Bool {
        let app = XCUIApplication(bundleIdentifier: "com.otpeek.app")
        let none = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'I don’t have any yet'")).firstMatch
        guard none.waitForExistence(timeout: timeout) else { return false }
        none.tap()
        XCTAssert(app.secureTextFields["Create Master Password"].waitForExistence(timeout: 10), "the password did not come next")
        return true
    }

    /// The guide for that answer opens as soon as the vault is ready.
    func closeFirstGuide() {
        let later = XCUIApplication(bundleIdentifier: "com.otpeek.app").buttons["Not Now"]
        XCTAssert(later.waitForExistence(timeout: 20), "the guide did not open")
        later.tap()
        XCTAssert(later.waitForNonExistence(timeout: 10), "the guide did not close")
    }
}
