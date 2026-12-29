import XCTest

/// Checks that accounts can be searched from the Search tab.
final class SearchUITests: FormUITestCase {
    private func row(_ issuer: String) -> XCUIElement { app.buttons["Options for \(issuer)"].firstMatch }

    private func add(_ issuer: String) {
        guard !row(issuer).waitForExistence(timeout: 2) else { return }
        openAddForm()
        type(issuer, into: app.textFields["Website or app (e.g., Google)"])
        type("me", into: app.textFields["Your email or user name there"])
        type("JBSWY3DPEHPK3PXP", into: app.secureTextFields["Setup key"])
        addButton.tap()
        XCTAssert(row(issuer).waitForExistence(timeout: 15), "\(issuer) was not added")
    }

    func testSearchTabFindsAnAccount() {
        add("Alpha")
        add("Bravo")

        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields["Search accounts"]
        XCTAssert(field.waitForExistence(timeout: 10) && field.isHittable, "no search field in the Search tab")
        field.tap()
        field.typeText("brav")
        XCTAssert(row("Alpha").waitForNonExistence(timeout: 5), "the list was not filtered")
        XCTAssert(row("Bravo").exists)
        attachScreenshot("search-match")

        field.typeText("zz")
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'bravzz'")).firstMatch.waitForExistence(timeout: 5),
                  "nothing says that no account matches")
        attachScreenshot("search-none")
    }

    /// The Accounts tab has no search field, so a search left behind must not hide accounts there.
    func testSearchDoesNotFilterAccountsTab() {
        add("Alpha")
        add("Bravo")

        app.tabBars.buttons["Search"].tap()
        let field = app.searchFields["Search accounts"]
        XCTAssert(field.waitForExistence(timeout: 10), "no search field in the Search tab")
        field.tap()
        field.typeText("brav\n")
        XCTAssert(row("Alpha").waitForNonExistence(timeout: 5), "the list was not filtered")
        app.tabBars.buttons["Accounts"].tap()
        XCTAssert(app.navigationBars["Accounts"].waitForExistence(timeout: 5))
        XCTAssert(row("Alpha").waitForExistence(timeout: 5), "the Accounts tab is still filtered")
        XCTAssert(row("Bravo").exists)
    }
}
