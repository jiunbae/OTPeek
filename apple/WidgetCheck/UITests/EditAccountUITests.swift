import XCTest

/// Editing an account on a simulator with OTPeek installed: the form must say, below the name,
/// why "Save" cannot be pressed. Uses a public test secret only.
final class EditAccountUITests: FormUITestCase {
    /// Unique, because all tests may share one vault.
    private let account = "edit-\(UUID().uuidString.prefix(8))"
    private var saveButton: XCUIElement { app.navigationBars["Edit Account"].buttons["Save"] }
    private var nameField: XCUIElement { app.textFields["Account Name"] }

    override func setUp() {
        super.setUp()
        openAddForm()
        type(account, into: app.textFields["Account Name (e.g., email)"])
        type("JBSWY3DPEHPK3PXP", into: app.secureTextFields["Secret Key"])
        addButton.tap()
        declineSavingPassword()
        openEditForm()
        continueAfterFailure = true
    }

    func testEmptyNameIsExplainedAndClearsWhenFilled() {
        expectGone(needsName)
        XCTAssert(saveButton.isEnabled)
        clearName()
        expect(needsName)
        XCTAssertFalse(saveButton.isEnabled)
        attachScreenshot("edit-empty")

        nameField.typeText("\(account)-new")
        expectGone(needsName)
        XCTAssert(saveButton.isEnabled)
        attachScreenshot("edit-ready")
        saveButton.tap()
        XCTAssert(row("\(account)-new").waitForExistence(timeout: 10), "the new name was not saved")
    }

    func testBlankNameIsNotAName() {
        clearName()
        nameField.typeText("   ")
        expect(needsName)
        XCTAssertFalse(saveButton.isEnabled, "a name of spaces was accepted")
    }

    // MARK: - Helpers

    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    /// A few seconds after the form closes, iOS offers to save the secret as a password. Its sheet
    /// would cover the edit form, so wait for it here. It may also not come.
    private func declineSavingPassword() {
        let notNow = app.buttons["Not Now"]
        guard notNow.waitForExistence(timeout: 10) else { return }
        // A tap while the sheet is still sliding in is ignored.
        for _ in 0..<5 {
            if notNow.exists { notNow.tap() }
            if notNow.waitForNonExistence(timeout: 3) { return }
        }
        XCTFail("the password sheet did not close")
    }

    private func openEditForm() {
        let menu = app.buttons["Options for \(account)"]
        XCTAssert(menu.waitForExistence(timeout: 10), "the account was not added")
        menu.tap()
        app.buttons["Edit"].firstMatch.tap()
        XCTAssert(saveButton.waitForExistence(timeout: 10), "the form did not open")
        XCTAssertEqual(nameField.value as? String, account)
    }

    /// Tapping the right end of the field puts the cursor behind the text.
    private func clearName() {
        nameField.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: account.count + 2))
    }
}
