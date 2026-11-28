import UIKit
import XCTest
@testable import Jocker

@MainActor
final class ScoreTableViewControllerTests: XCTestCase {
    private final class Presenter: UIViewController {
        var onFirstAppearance: (() -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            self.onFirstAppearance?()
            self.onFirstAppearance = nil
        }
    }

    func testReturnButtonClosesOnlyScoreTableAndWorksOnReopening() throws {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let game = Presenter()
        let ready = self.expectation(description: "Presenter visible")
        game.onFirstAppearance = { ready.fulfill() }
        window.rootViewController = game
        window.isHidden = false
        defer { window.isHidden = true }
        self.wait(for: [ready], timeout: 3)
        let scores = ScoreManager(playerCount: 4)

        for style in [UIModalPresentationStyle.fullScreen, .overFullScreen] {
            let table = ScoreTableViewController(scoreManager: scores, focusOnBlockSummary: style == .overFullScreen)
            table.modalPresentationStyle = style
            let presented = self.expectation(description: "Score table presented")
            game.present(table, animated: false) { presented.fulfill() }
            self.wait(for: [presented], timeout: 3)

            let buttons = table.view.subviews.compactMap { $0 as? UIButton }
            let button = try XCTUnwrap(buttons.first { $0.currentTitle == "К игре" })
            let grid = try XCTUnwrap(table.view.subviews.compactMap { $0 as? ScoreTableView }.first)
            table.view.layoutIfNeeded()
            XCTAssertTrue(table.view.safeAreaLayoutGuide.layoutFrame.contains(button.frame))
            XCTAssertGreaterThanOrEqual(button.bounds.width, 44)
            XCTAssertGreaterThanOrEqual(button.bounds.height, 44)
            XCTAssertLessThanOrEqual(button.frame.maxY, grid.frame.minY)
            XCTAssertTrue(button.isAccessibilityElement)
            XCTAssertEqual(button.accessibilityLabel, "К игре")

            button.sendActions(for: .touchUpInside)
            let dismissed = self.expectation(for: NSPredicate { _, _ in
                game.presentedViewController == nil && game.view.window === window
            }, evaluatedWith: nil)
            self.wait(for: [dismissed], timeout: 3)
        }
    }
}
