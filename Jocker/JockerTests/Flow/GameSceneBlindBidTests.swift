import SpriteKit
import UIKit
import XCTest
@testable import Jocker

final class GameSceneBlindBidTests: XCTestCase {
    private let replayMatchID = UUID(uuidString: "00000000-0000-0000-2022-56E9DF57BF3F")!

    // Public ledger and seed from seat zero of the first JCR-020 hard pilot match.
    private func position(round: Int = 0) -> GameScene {
        let scene = GameSessionTestFixture.scene()
        scene.gameState.restore(players: scene.gameState.players, block: .fourth, round: round,
                                dealer: 2, currentPlayer: 3, phase: .bidding)
        let scores = scene.scoreManager
        scores.recordRoundResults([570, 990, 650, 860].map {
            RoundResult(cardsInRound: 9, bid: 0, tricksTaken: 1, isBlind: false, scoreAdjustment: $0 - 10)
        })
        scores.finalizeBlock(blockNumber: 3)
        for _ in 0..<round {
            scores.recordRoundResults([0, 1, 3, 5].map {
                RoundResult(cardsInRound: 9, bid: $0, tricksTaken: $0, isBlind: false)
            })
        }
        scene.flow.bids = [0, 0, 0, 0]
        scene.flow.blindSelections = [false, false, false, false]
        return scene
    }

    func testLiveDecisionMatchesCLIAfterRestoreWithDifferentFutureDeck() throws {
        let original = self.position()
        let store = try XCTUnwrap(original.environment.sessionStore)
        original.persistence = GameSessionPersistenceCoordinator(store: store,
            restored: GameSessionTestFixture.snapshot(matchID: self.replayMatchID))
        let snapshot = try GameSessionCodec().decode(GameSessionCodec().encode(original.makeSessionSnapshot(revision: 1)))
        let restored = GameSessionTestFixture.scene()
        restored.persistence = GameSessionPersistenceCoordinator(store: store, restored: snapshot)
        try restored.restoreSession(snapshot)
        restored.deck.restore(cards: Array(restored.deck.cards.reversed()))
        for scene in [original, restored] {
            let bid = scene.botBiddingService(for: 0).preDealDecision(for: 0, state: scene.gameState, scores: scene.scoreManager,
                bids: scene.flow.bids, blind: scene.flow.blindSelections) { stock, alternatives in
                    XCTAssertEqual(stock, 3)
                    XCTAssertEqual(alternatives.map(\.margin),
                                   [-5020, -5120, -4320, -3470, -3490, -4870, -8140, -11600, -12970, -15600, -17050])
            }
            XCTAssertEqual(bid, 4)
        }
    }

    func testBlindBidReleaseTiming() throws {
        #if DEBUG
        throw XCTSkip("Blind decision timing is measured in Release")
        #else
        var stock = BotTuning.live(difficulty: .hard)
        stock.blindSearchSeed = nil
        let baseline = BotBiddingService(tuning: stock)
        for round in [0, 3] {
            let scene = self.position(round: round)
            scene.persistence = GameSessionPersistenceCoordinator(store: try XCTUnwrap(scene.environment.sessionStore),
                restored: GameSessionTestFixture.snapshot(matchID: self.replayMatchID))
            let services = [baseline, scene.botBiddingService(for: 0)]
            var samples = [[UInt64](), [UInt64]()]
            for repetition in 0..<34 {
                for step in 0..<2 {
                    let arm = (repetition + step) % 2
                    let start = DispatchTime.now().uptimeNanoseconds
                    _ = services[arm].preDealDecision(for: 0, state: scene.gameState, scores: scene.scoreManager,
                        bids: scene.flow.bids, blind: scene.flow.blindSelections)
                    let duration = DispatchTime.now().uptimeNanoseconds - start
                    if repetition >= 2 { samples[arm].append(duration) }
                }
            }
            for (arm, times) in samples.enumerated() {
                let ordered = times.sorted()
                print("BLIND_TIME round=\(round) arm=\(arm) n=32 p50ns=\(ordered[15]) p95ns=\(ordered[30])")
            }
        }
        // The blind flow schedules the next seat after a 0.35s SpriteKit wait.
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow))
        let view = SKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        window.addSubview(view)
        defer { view.removeFromSuperview() }
        let scene = SKScene(size: view.bounds.size)
        view.presentScene(scene)
        let finished = self.expectation(description: "Blind flow delay")
        var start: UInt64 = 0
        var samples: [UInt64] = []
        let wait = SKAction.sequence([.run { start = DispatchTime.now().uptimeNanoseconds },
            .wait(forDuration: 0.35), .run { samples.append(DispatchTime.now().uptimeNanoseconds - start) }])
        scene.run(.sequence([.repeat(wait, count: 21), .run { finished.fulfill() }]))
        self.wait(for: [finished], timeout: 20)
        let ordered = samples.dropFirst().sorted()
        XCTAssertEqual(ordered.count, 20)
        if ordered.count == 20 { print("BLIND_WAIT n=20 p50ns=\(ordered[9]) p95ns=\(ordered[18])") }
        #endif
    }
}
