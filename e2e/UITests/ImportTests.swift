import XCTest

final class ImportTests: XCTestCase {
    let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
    let koreader = XCUIApplication(bundleIdentifier: "rocks.koreader.ios")
    let dir = "/tmp/ko-e2e"

    override func setUp() {
        continueAfterFailure = false
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    func item(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", prefix, prefix)).firstMatch
    }

    func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        koreader.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func tap(_ x: Double, _ y: Double) {
        point(x, y).tap()
        sleep(2)
    }

    /// Files > Browse > On My iPhone
    func openLocalStorage() {
        files.terminate()
        files.launch()
        let browse = files.tabBars.buttons["Browse"].firstMatch
        if browse.waitForExistence(timeout: 20) {
            for _ in 0..<3 where !files.staticTexts["On My iPhone"].exists { browse.tap(); sleep(1) }
        }
        let local = item(files, "On My iPhone")
        if local.waitForExistence(timeout: 10), local.isHittable { local.tap() }
        sleep(3)
    }

    /// Opens the share sheet for a file and finds KOReader's icon in it.
    func shareIcon(_ file: String, _ name: String) -> XCUIElement? {
        openLocalStorage()
        let book = item(files, file)
        XCTAssertTrue(book.waitForExistence(timeout: 15), "\(file) is not in Files")
        book.press(forDuration: 1.5)
        sleep(2)
        let share = files.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), "no Share item")
        share.tap()
        let sheet = files.otherElements["ActivityListView"].firstMatch
        if !sheet.waitForExistence(timeout: 20), share.exists {
            share.tap()
            _ = sheet.waitForExistence(timeout: 20)
        }
        sleep(3)
        shot(name)
        print("label: share sheet for \(file) is open: \(sheet.exists)")
        // The folder behind the sheet has a longer label: "KOReader, 18 items".
        let icon = files.cells.matching(NSPredicate(format: "label == %@", "KOReader")).firstMatch
        return icon.waitForExistence(timeout: 5) ? icon : nil
    }

    func testDjvuBefore() {
        let icon = shareIcon("shared-scan", "0-djvu-before")
        try? "without type declarations KOReader is \(icon == nil ? "NOT " : "")offered for DjVu\n"
            .write(toFile: "\(dir)/before.txt", atomically: true, encoding: .utf8)
    }

    func testFolderVisible() {
        openLocalStorage()
        shot("1-files")
        let folder = item(files, "KOReader")
        XCTAssertTrue(folder.waitForExistence(timeout: 15), "no KOReader folder in Files")
    }

    func testImportButton() {
        koreader.launch()
        sleep(14)
        tap(0.5, 0.52)      // close the first-run message
        tap(0.955, 0.092)   // plus
        shot("2-plus-menu")
        tap(0.5, 0.481)     // Import files here
        let book = item(koreader, "sample-book")
        var found = book.waitForExistence(timeout: 10)
        shot("2-picker")
        if !found {
            // The picker opened somewhere else: go to On My iPhone.
            let browse = koreader.buttons["Browse"].firstMatch
            if browse.exists { browse.tap(); sleep(1); if browse.exists { browse.tap() } }
            let local = item(koreader, "On My iPhone")
            if local.waitForExistence(timeout: 5) { local.tap() }
            found = book.waitForExistence(timeout: 10)
            shot("2-picker-browsed")
        }
        XCTAssertTrue(found, "sample-book is not in the picker")
        book.tap()
        sleep(1)
        let open = koreader.buttons["Open"].firstMatch
        if open.exists { open.tap() }
        sleep(5)
        shot("2-imported")
    }

    func openIn(_ file: String, _ name: String) {
        guard let icon = shareIcon(file, "\(name)-share") else { return XCTFail("KOReader is not offered for \(file)") }
        icon.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(koreader.wait(for: .runningForeground, timeout: 25), "KOReader did not open")
        sleep(10)
        shot("\(name)-opened")
        tap(0.8, 0.5)       // next page
        shot("\(name)-opened-next")
    }

    /// Leave the app and come back: does the screen still react?
    func testResume() {
        koreader.launch()
        sleep(12)
        files.launch()
        sleep(6)
        koreader.activate()
        sleep(5)
        shot("6-resumed")
        tap(0.8, 0.5)
        shot("6-resumed-next")
    }

    func testOpenIn() { openIn("shared-book", "3-epub") }        // starts the app
    func testOpenInDjvu() { openIn("shared-scan", "3-djvu") }    // the app is running

    func testViewMode() {
        koreader.launch()
        sleep(12)
        shot("4-default")
        // scroll by about a third of the screen
        point(0.5, 0.65).press(forDuration: 0.1, thenDragTo: point(0.5, 0.3), withVelocity: .slow, thenHoldForDuration: 0.6)
        sleep(3)
        shot("4-scrolled")
        tap(0.5, 0.86)      // above the footer: settings panel
        tap(0.5, 0.945)     // fourth tab
        shot("4-tab")
        tap(0.453, 0.771)   // View Mode: page
        shot("4-page-chosen")
        point(0.453, 0.771).press(forDuration: 1.5)
        sleep(2)
        shot("4-set-default")
        tap(0.5, 0.15)
        tap(0.5, 0.15)
        shot("4-page")
    }

    func testErrorScreen() {
        koreader.launch()
        let text = koreader.textViews.firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 15), "no error text on screen")
        shot("5-error")
        let value = text.value as? String ?? ""
        print("label: \(value)")
        XCTAssertTrue(value.contains("reader.lua:2: test error"), "no line number in the message")
    }
}
