import XCTest

/// Checks that the folder forms say why they cannot be saved, and that a folder can be made from
/// the folder list. Runs on a simulator where OTPeek is installed; any vault there must be unlocked.
final class FolderUITests: FormUITestCase {
    private let needsFolderName = "Enter a folder name."
    /// Unique, because all tests may share one vault.
    private let folder = "folder-\(UUID().uuidString.prefix(8))"
    private var nameField: XCUIElement { app.textFields["Folder Name"] }

    override func setUp() {
        super.setUp()
        openMenuItem("New Folder", until: app.buttons["Create"])
    }

    func testNewFolderNeedsAName() {
        expect(needsFolderName)
        XCTAssertFalse(app.buttons["Create"].isEnabled)
        type("   ", into: nameField)
        XCTAssertFalse(app.buttons["Create"].isEnabled, "a name of spaces was accepted")
        attachScreenshot("folder-blank")
        nameField.typeText(folder)
        expectGone(needsFolderName)
        XCTAssert(app.buttons["Create"].isEnabled)
    }

    func testFolderListCanAddAndRename() {
        create(folder)
        openMenuItem("Edit Folders…", until: app.navigationBars["Folders"])
        // The surrounding spaces are not part of the name.
        XCTAssert(row(folder).waitForExistence(timeout: 5))

        app.navigationBars["Folders"].buttons["New Folder"].tap()
        XCTAssert(app.buttons["Create"].waitForExistence(timeout: 5), "the folder list could not open the form")
        create("\(folder)-b")
        XCTAssert(row("\(folder)-b").waitForExistence(timeout: 5))

        row("\(folder)-b").tap()
        XCTAssert(app.buttons["Save"].waitForExistence(timeout: 5))
        let length = (nameField.value as? String)?.count ?? 0
        nameField.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        nameField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length))
        expect(needsFolderName)
        XCTAssertFalse(app.buttons["Save"].isEnabled)
        attachScreenshot("folder-rename-empty")
        nameField.typeText("\(folder)-c")
        app.buttons["Save"].tap()
        XCTAssert(row("\(folder)-c").waitForExistence(timeout: 5), "the new name was not saved")
    }

    // MARK: - Helpers

    private func create(_ name: String) {
        type(" \(name) ", into: nameField)
        app.buttons["Create"].tap()
        expectGone("New Folder")
    }

    private func row(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ",")).firstMatch
    }

    private func openMenuItem(_ name: String, until element: XCUIElement) {
        app.navigationBars["Accounts"].buttons.firstMatch.tap()
        let item = app.buttons[name].firstMatch
        XCTAssert(item.waitForExistence(timeout: 5), "no \(name)")
        item.tap()
        // On a busy Mac the menu may still be opening, and then it ignores the tap.
        if !element.waitForExistence(timeout: 5), item.exists { item.tap() }
        XCTAssert(element.waitForExistence(timeout: 10), "\(name) did not open")
    }
}
