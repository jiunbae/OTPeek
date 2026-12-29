import XCTest

/// Sets up the state apple/scripts/widget-archive-check.sh measures:
/// a fresh vault with a full list of accounts, and the OTP List widget on the
/// Home Screen in both sizes. The script runs the tests in order (test1, test2)
/// on an erased simulator, then reads the timeline archives WidgetKit stores.
final class WidgetCheckUITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.otpeek.app")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// Public RFC/test secrets only. Six rows fill the large list widget; the
    /// 60s account keeps the mixed-period row label in the measured layout.
    private let accounts = [
        "otpeek://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub",
        "otpeek://totp/Google:me@example.com?secret=GEZDGNBVGY3TQOJQ&issuer=Google",
        "otpeek://totp/Twitter:me?secret=MFRGGZDFMZTWQ2LK&issuer=Twitter",
        "otpeek://totp/Amazon:me?secret=JBSWY3DPEHPK3PXQ&issuer=Amazon",
        "otpeek://totp/Dropbox:me?secret=GEZDGNBVGY3TQOJR&issuer=Dropbox",
        "otpeek://totp/Slack:me?secret=MFRGGZDFMZTWQ2LL&issuer=Slack&period=60",
    ]

    override func setUp() {
        continueAfterFailure = false
    }

    func test1SeedVault() throws {
        app.launch()
        let password = app.secureTextFields["Create Master Password"]
        XCTAssert(answerFirstQuestion(timeout: 15), "expected onboarding on an erased simulator")
        password.tap()
        password.typeText("widget-check-password")
        let confirm = app.secureTextFields["Confirm Password"]
        confirm.tap()
        confirm.typeText("widget-check-password")
        app.buttons["set-password"].tap()
        // The app keeps one pending deep link until the vault is ready, so wait for
        // onboarding to go away before opening the links.
        XCTAssert(waitUntilGone(password, timeout: 20), "vault creation did not finish")
        closeFirstGuide()

        // otpeek:// links ask before adding; confirm each one appears.
        for url in accounts {
            XCUIDevice.shared.system.open(URL(string: url)!)
            let add = app.alerts["Add This Account?"].buttons["Add"]
            XCTAssert(add.waitForExistence(timeout: 10), "the link did not ask before adding")
            add.tap()
            let issuer = URLComponents(string: url)!.queryItems!.first { $0.name == "issuer" }!.value!
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", issuer)).firstMatch
            XCTAssert(row.waitForExistence(timeout: 10), "account \(issuer) was not added")
        }
        app.terminate()
    }

    private func waitUntilGone(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter.wait(for: [gone], timeout: timeout) == .completed
    }

    func test2AddListWidgets() throws {
        XCUIDevice.shared.press(.home)
        // Give the widget gallery time to index the freshly installed extension.
        sleep(30)
        // Long-press empty Home Screen space to enter edit mode.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 2.0)
        sleep(2)
        if springboard.buttons["Edit Home Screen"].exists { springboard.buttons["Edit Home Screen"].tap(); sleep(1) }

        // WIDGET_SIZES (set as TEST_RUNNER_WIDGET_SIZES by the script): "medium,large" by default.
        let sizes = (ProcessInfo.processInfo.environment["WIDGET_SIZES"] ?? "medium,large").split(separator: ",").map(String.init)
        if sizes.contains("medium") { addListWidget(extraPages: 0) }
        if sizes.contains("large") { addListWidget(extraPages: 1) }  // the page after medium

        if springboard.buttons["Done"].exists { springboard.buttons["Done"].tap() }
        sleep(2)
        XCUIDevice.shared.press(.home)
    }

    /// Opens the widget gallery, finds OTPeek's "OTP List" page, then moves
    /// `extraPages` further to pick a larger size and adds it.
    private func addListWidget(extraPages: Int) {
        // Right after install the gallery search answers "No Results" until it has
        // indexed the extension (up to a minute or so), so clear and search again.
        openGallery(search: "OTPeek")
        let result = springboard.cells.matching(NSPredicate(format: "label == 'OTPeek'")).firstMatch
        for attempt in 1...12 {
            if result.waitForExistence(timeout: 10) { break }
            print("WidgetCheck: OTPeek not in gallery search yet (attempt \(attempt))")
            let search = springboard.searchFields.firstMatch
            search.buttons["Clear text"].tap()
            search.typeText("OTPeek")
        }
        XCTAssert(result.exists, "OTPeek not listed in the widget gallery search")
        result.tap()
        sleep(3)

        var found = false
        for _ in 0..<10 {
            let titles = springboard.staticTexts.matching(NSPredicate(format: "label == 'OTP List'"))
            found = (0..<titles.count).contains { titles.element(boundBy: $0).isHittable }
            if found { break }
            swipeGalleryLeft()
        }
        XCTAssert(found, "OTP List not found in the widget gallery")
        for _ in 0..<extraPages { swipeGalleryLeft() }

        let confirm = springboard.buttons.matching(NSPredicate(format: "label ENDSWITH 'Add Widget' AND label != 'Add Widget'")).firstMatch
        XCTAssert(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        sleep(3)
    }

    /// From Home Screen edit mode: Edit → Add Widget, then type into the gallery search.
    private func openGallery(search text: String) {
        let edit = springboard.buttons["Edit"]
        XCTAssert(edit.waitForExistence(timeout: 5), "Home Screen edit mode did not open")
        edit.tap()
        let addWidget = springboard.buttons["Add Widget"]
        XCTAssert(addWidget.waitForExistence(timeout: 5))
        addWidget.tap()
        let search = springboard.searchFields.firstMatch
        XCTAssert(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText(text)
    }

    private func swipeGalleryLeft() {
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.6))
            .press(forDuration: 0.05, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6)))
        sleep(1)
    }
}
