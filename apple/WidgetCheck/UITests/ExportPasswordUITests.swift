import XCTest

/// Checks that the backup password form says why it cannot be used, and that a good one leads to
/// the share sheet. Runs on a simulator where OTPeek is installed; any vault there must be unlocked.
final class ExportPasswordUITests: FormUITestCase {
    private var exportButton: XCUIElement { app.navigationBars["Backup Password"].buttons["Export"] }
    private var confirmField: XCUIElement { app.secureTextFields["Confirm Password"] }

    func testReasonsAndExport() {
        openForm()
        expect("Enter a password.")
        XCTAssertFalse(exportButton.isEnabled)

        type("backup-check", into: app.secureTextFields["Password"])
        expect("Enter the password again.")
        type("backup-x", into: confirmField)
        expect("The passwords don’t match.")
        XCTAssertFalse(exportButton.isEnabled)
        attachScreenshot("export-mismatch")

        confirmField.typeText(XCUIKeyboardKey.delete.rawValue + "check")
        expectGone("The passwords don’t match.")
        XCTAssert(exportButton.isEnabled)
        exportButton.tap()
        // iOS has no save panel, so the share sheet offers "Save to Files".
        let opened = app.otherElements["ActivityListView"].waitForExistence(timeout: 15)
        attachScreenshot("export-share")
        XCTAssert(opened, "the share sheet did not open")
    }

    func testCancelDoesNotOfferToSave() {
        openForm()
        type("backup-check", into: app.secureTextFields["Password"])
        type("backup-check", into: confirmField)
        app.navigationBars["Backup Password"].buttons["Cancel"].tap()
        XCTAssert(exportButton.waitForNonExistence(timeout: 8), "the form did not close")
        expectNoOfferToSave()
    }

    private func openForm() {
        app.tabBars.buttons["Settings"].tap()
        let row = app.buttons["Export Encrypted Backup"].firstMatch
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssert(exportButton.waitForExistence(timeout: 10), "the form did not open")
    }
}
