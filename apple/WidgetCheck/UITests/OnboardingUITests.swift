import XCTest

/// The first screen on a simulator with OTPeek installed and no vault yet: it must say what the
/// master password still needs, and "Create Vault" must be reachable. Never creates the vault.
final class OnboardingUITests: FormUITestCase {
    private let tooShort = "Use at least 8 characters."
    private let again = "Enter the password again."
    private let mismatch = "The passwords don’t match."
    private var password: XCUIElement { app.secureTextFields["Create Master Password"] }
    private var confirmation: XCUIElement { app.secureTextFields["Confirm Password"] }
    private var createButton: XCUIElement { app.buttons["Create Vault"] }

    override func createVaultIfNeeded() {
        XCTAssert(password.waitForExistence(timeout: 15), "these tests need a simulator without a vault")
        continueAfterFailure = true
    }

    func testLengthIsExplained() {
        expect(tooShort)
        XCTAssertFalse(createButton.isEnabled)
        attachScreenshot("welcome")
        type("1234567", into: password)
        expect(tooShort)
        password.typeText("8")
        expectGone(tooShort)
    }

    func testConfirmationIsExplained() {
        type("test-password", into: password)
        expect(again)
        XCTAssertFalse(createButton.isEnabled)
        type("test-", into: confirmation)
        expect(again)
        expectGone(mismatch)
        confirmation.typeText("x")
        expect(mismatch)
        XCTAssertFalse(createButton.isEnabled)
        attachScreenshot("mismatch")

        confirmation.typeText(XCUIKeyboardKey.delete.rawValue + "password")
        expectGone(mismatch)
        expectGone(again)
        XCTAssert(createButton.isEnabled)
        attachScreenshot("matching")
    }

    func testCreateVaultCanBeReachedWithTheLargestText() {
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssert(password.waitForExistence(timeout: 15))
        attachScreenshot("largest")
        for _ in 0..<4 where !createButton.isHittable { app.swipeUp() }
        XCTAssert(createButton.isHittable, "the button is out of reach")
        attachScreenshot("largest-button")
    }
}
