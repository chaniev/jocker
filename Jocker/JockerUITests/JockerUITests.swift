//
//  JockerUITests.swift
//  JockerUITests
//
//  Created by Чаниев Мурад on 25.01.2026.
//

import XCTest

final class JockerUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testMainMenuOpensGameParameters() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTestMode", "-sessionTestID", UUID().uuidString]
        app.launch()
        XCTAssertTrue(app.buttons["player_count_3_button"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["player_count_4_button"].isHittable)
        let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        menu.name = "Main menu"
        menu.lifetime = .keepAlways
        self.add(menu)
        app.buttons["game_parameters_button"].tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
    }

    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, watchOS 7.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                XCUIApplication().launch()
            }
        }
    }
}
