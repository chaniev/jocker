import XCTest
@testable import Jocker

final class GameSceneOpenBidLatencyTests: XCTestCase {
    /// Run this method in Release on the deployment device to qualify an open-bid model.
    func testOpenBidLatencyFromPublicObservationThroughChoice() throws {
        let scene = GameSessionTestFixture.scene()
        let stock = BotTuning(difficulty: .hard)
        var candidate = stock
        candidate.openBidModel = .ridgeV1
        let services = [BotBiddingService(tuning: stock), BotBiddingService(tuning: candidate)]
        let deck = Deck().cards
        var all = [[UInt64](), [UInt64]()]
        var nine = [[UInt64](), [UInt64]()]
        var position = 0
        for block in GameBlock.allCases {
            let deals = GameConstants.deals(for: block, playerCount: 4)
            for (round, size) in deals.enumerated() {
                let dealer = position % 4
                let seat = (dealer + 1 + round % 4) % 4
                scene.gameState.restore(players: scene.gameState.players, block: block, round: round,
                                        dealer: dealer, currentPlayer: seat, phase: .bidding)
                let hand = (0..<size).map { deck[(position * 5 + $0 * 7) % deck.count] }
                scene.players[seat].hand.removeAllCards(animated: false)
                scene.players[seat].hand.addCards(hand, animated: false)
                scene.currentTrump = position.isMultiple(of: 5) ? nil : Suit.allCases[dealer]
                scene.flow.answered = Array(repeating: false, count: 4)
                scene.sessionState.pendingBlindSelections = Array(repeating: false, count: 4)
                scene.sessionState.pendingBids = Array(repeating: 0, count: 4)
                for player in BiddingRules.biddingOrder(dealer: dealer, playerCount: 4) {
                    if player == seat { break }
                    scene.flow.answered[player] = true
                    scene.sessionState.pendingBids[player] = min(player, size)
                    scene.sessionState.pendingBlindSelections[player] = block == .fourth && player == (dealer + 1) % 4
                }
                let reference = try XCTUnwrap(scene.openBidObservation(for: seat))
                XCTAssertTrue(reference.hasCompletePublicInput)
                let expected = services.map { $0.makeBid(observation: reference) }
                for repetition in 0..<68 {
                    // Alternate which service runs first on the same public position.
                    for step in 0..<2 {
                        let index = (step + repetition) % 2
                        let start = DispatchTime.now().uptimeNanoseconds
                        guard let observation = scene.openBidObservation(for: seat) else {
                            return XCTFail("Missing public observation")
                        }
                        let bid = services[index].makeBid(observation: observation)
                        let elapsed = DispatchTime.now().uptimeNanoseconds - start
                        XCTAssertEqual(bid, expected[index])
                        if repetition >= 4 {
                            all[index].append(elapsed)
                            if size == 9 { nine[index].append(elapsed) }
                        }
                    }
                }
                scene.scoreManager.recordRoundResults((0..<4).map { player in
                    RoundResult(cardsInRound: size, bid: player == seat ? size : 0,
                                tricksTaken: player == dealer ? size : 0, isBlind: false)
                })
                position += 1
            }
            scene.scoreManager.finalizeBlock(blockNumber: block.rawValue)
        }
        for (index, name) in ["stock", "student"].enumerated() {
            for (group, times) in [("all", all[index]), ("nine", nine[index])] {
                let ordered = times.sorted()
                XCTAssertFalse(ordered.isEmpty)
                let p50 = ordered[(ordered.count + 1) / 2 - 1]
                let p95 = ordered[(95 * ordered.count + 99) / 100 - 1]
                print("OPEN_BID_LATENCY mode=\(name) group=\(group) n=\(ordered.count) p50ns=\(p50) p95ns=\(p95)")
            }
        }
        print("OPEN_BID_UI_WAIT configuredSeconds=\(stock.timing.biddingStepDelay)")
    }
}
