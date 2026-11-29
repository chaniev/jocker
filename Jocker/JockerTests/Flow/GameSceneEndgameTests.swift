import SpriteKit
import UIKit
import XCTest
@testable import Jocker

final class GameSceneEndgameTests: XCTestCase {
    // The first fork of the CLI development replay, before seat zero replies with a joker.
    private let replaySeed: UInt64 = 1_801_439_850_948_198_401

    private func position(threeTricks: Bool = false) -> GameScene {
        let scene = GameSessionTestFixture.scene()
        let count = threeTricks ? 3 : 1
        let dealer = threeTricks ? 3 : 1
        let round = count - 1
        scene.gameState.startGame(initialDealerIndex: dealer)
        scene.gameState.restore(players: scene.gameState.players, block: .first, round: round, dealer: dealer,
                                currentPlayer: (dealer + 1) % 4, phase: .bidding)
        scene.firstDealerIndex = dealer
        scene.coordinator.markDidDeal()
        scene.markDidDealAtLeastOnce()
        var pool = Deck().cards
        var hands: [[Card]] = [[.joker], [.regular(suit: .hearts, rank: .seven)],
                               [.regular(suit: .clubs, rank: .queen)], [.regular(suit: .clubs, rank: .ten)]]
        if threeTricks { hands[0].append(.joker) }
        for card in hands.joined() { pool.remove(at: pool.firstIndex(of: card)!) }
        for index in hands.indices {
            while hands[index].count < count { hands[index].append(pool.removeFirst()) }
            scene.players[index].hand.addCards(hands[index], animated: false)
        }
        scene.deck.restore(cards: pool)
        scene.currentTrump = .diamonds
        scene.dealHistoryStore.startDeal(blockIndex: 0, roundIndex: round)
        scene.dealHistoryStore.setInitialHands(hands, blockIndex: 0, roundIndex: round)
        for cards in 0..<round {
            scene.scoreManager.recordRoundResults((0..<4).map {
                RoundResult(cardsInRound: cards+1, bid: $0 == 1 ? cards+1 : 0,
                            tricksTaken: $0 == 2 ? cards+1 : 0, isBlind: false)
            })
        }
        for seat in BiddingRules.biddingOrder(dealer: dealer, playerCount: 4) {
            _ = scene.gameState.placeBid(seat < 2 ? 1 : 0, forPlayer: seat)
        }
        scene.flow.stage = .playing
        if !threeTricks {
            for seat in [2, 3] {
                let card = hands[seat][0]
                _ = scene.players[seat].hand.removeCard(card, animated: false)
                scene.playCardOnTable(card, by: seat)
            }
        }
        return scene
    }

    func testRestoredPublicPositionAndPermutedHiddenHandMatchCLIReplay() throws {
        let original = self.position()
        var tuning = BotTuning.live(difficulty: .hard)
        tuning.endgameSearchSeed = self.replaySeed
        let service = BotTurnStrategyService(tuning: tuning)
        let restored = GameSessionTestFixture.scene()
        try restored.restoreSession(original.makeSessionSnapshot(revision: 1))
        let changed = self.position()
        let hidden = changed.players[1].hand.cards[0]
        var pool = changed.deck.cards
        let replacement = pool.removeFirst()
        _ = changed.players[1].hand.removeCard(hidden, animated: false)
        changed.players[1].hand.addCards([replacement], animated: false)
        changed.deck.restore(cards: pool + [hidden])
        for scene in [original, restored, changed] {
            var margins: [Int] = []
            let move = try XCTUnwrap(service.makeTurnDecision(context: scene.turnObservation(for: 0),
                recordSearch: { estimate, _ in margins = estimate.margins }))
            XCTAssertEqual(move.card, .joker)
            XCTAssertEqual(move.jokerDecision, .defaultNonLead)
            XCTAssertEqual(margins, [4170, -3910])
        }
    }

    func testEndgameReleaseTiming() throws {
        #if DEBUG
        throw XCTSkip("Endgame timing is measured in Release")
        #else
        let stock = BotTuning(difficulty: .hard)
        var candidate = GameEnvironment.live.makeBotTuning(.hard)
        XCTAssertNotNil(candidate.endgameSearchSeed)
        candidate.endgameSearchSeed = self.replaySeed
        let services = [BotTurnStrategyService(tuning: stock), BotTurnStrategyService(tuning: candidate)]
        for stress in [false, true] {
            let scene = self.position(threeTricks: stress)
            var samples = [[UInt64](), [UInt64]()]
            for n in 0..<68 {
                for step in 0..<2 {
                    let arm = (n + step) % 2
                    let start = DispatchTime.now().uptimeNanoseconds
                    let move = services[arm].makeTurnDecision(context: scene.turnObservation(for: 0))
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    XCTAssertNotNil(move)
                    if n >= 4 { samples[arm].append(elapsed) }
                }
            }
            for (arm, times) in samples.enumerated() {
                let ordered = times.sorted()
                print("ENDGAME_TIME stress=\(stress) arm=\(arm) n=64 p50ns=\(ordered[31]) p95ns=\(ordered[60])")
            }
        }

        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow))
        let view = SKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        window.addSubview(view)
        defer { view.removeFromSuperview() }
        let display = SKScene(size: view.bounds.size)
        view.presentScene(display)
        let done = self.expectation(description: "Playing delay")
        var start: UInt64 = 0
        var waits: [UInt64] = []
        let cycle = SKAction.sequence([.run { start = DispatchTime.now().uptimeNanoseconds },
            .wait(forDuration: stock.timing.playingBotTurnDelay),
            .run { waits.append(DispatchTime.now().uptimeNanoseconds - start) }])
        display.run(.sequence([.repeat(cycle, count: 21), .run { done.fulfill() }]))
        self.wait(for: [done], timeout: 15)
        let ordered = waits.dropFirst().sorted()
        XCTAssertEqual(ordered.count, 20)
        if ordered.count == 20 { print("ENDGAME_WAIT n=20 p50ns=\(ordered[9]) p95ns=\(ordered[18])") }
        #endif
    }
}
