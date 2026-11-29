import XCTest
@testable import Jocker

final class BotEndgameSearchTests: XCTestCase {
    private let policy = BotEndgameSearch(tuning: BotTuning(difficulty: .hard))
    private let ace = Card.regular(suit: .hearts, rank: .ace)
    private let low = Card.regular(suit: .hearts, rank: .six)

    func testActionsIncludeAllDistinctJokerDeclarationsEvenOnLastCard() {
        let lead = self.policy.actions(hand: [.joker, .joker], trick: [], trump: nil)
        XCTAssertEqual(lead.count, 9)
        let trick = [PlayedTrickCard(playerIndex: 3, card: .joker, jokerLeadDeclaration: .wish)]
        let replies = self.policy.actions(hand: [.joker], trick: trick, trump: nil)
        XCTAssertEqual(replies.map(\.decision.style), [.faceUp, .faceDown])
        for move in replies {
            let played = PlayedTrickCard(playerIndex: 0, card: .joker, jokerPlayStyle: move.decision.style)
            XCTAssertEqual(TrickTakingResolver.winnerPlayerIndex(playedCards: trick + [played], trump: nil),
                           move.decision.style == .faceUp ? 0 : 3)
        }
    }

    func testSampleRespectsPartialTrickVoidsHighestReplyAndUndealtJoker() throws {
        let previous = [PlayedTrickCard(playerIndex: 0, card: .joker, jokerLeadDeclaration: .above(suit: .hearts)),
                        PlayedTrickCard(playerIndex: 1, card: self.low),
                        PlayedTrickCard(playerIndex: 2, card: .regular(suit: .clubs, rank: .seven)),
                        PlayedTrickCard(playerIndex: 3, card: .regular(suit: .hearts, rank: .nine))]
        let trick = [PlayedTrickCard(playerIndex: 0, card: .regular(suit: .diamonds, rank: .six))]
        let mine = [Card.regular(suit: .clubs, rank: .ten), .regular(suit: .clubs, rank: .queen)]
        let sampler = try XCTUnwrap(BotEndgameDeals(hand: mine, seat: 1, history: [previous], trick: trick,
                                                    trump: nil, automaticTrump: true))
        var rng = BotTurnSamplingService.DeterministicRNG(seed: 17)
        for _ in 0..<128 {
            let hands = sampler.sample(using: &rng)
            XCTAssertEqual(hands.map(\.count), [1, 2, 2, 2])
            XCTAssertFalse(hands.joined().contains(.joker))
            XCTAssertFalse(hands[2].contains { $0.suit == .hearts })
            XCTAssertFalse(hands[3].contains { $0.suit == .hearts && $0.rank! > .nine })
            XCTAssertEqual(hands[1], mine.sorted())
        }
    }

    func testLiveFactorySelectsEndgameSearchOnlyForHard() {
        for difficulty in [BotDifficulty.easy, .normal, .hard] {
            let tuning = GameEnvironment.live.makeBotTuning(difficulty)
            XCTAssertEqual(tuning.endgameSearchSeed != nil, difficulty == .hard)
        }
    }

    func testOptInRequiresHardAtAFourPlayerIndividualTable() {
        for difficulty in [BotDifficulty.easy, .normal, .hard] {
            for (mode, count) in [(GameMode.freeForAll, 3), (.pairs, 4), (.freeForAll, 4)] {
                let values = Array(repeating: 0, count: count)
                let round = BotMatchContext.RoundSnapshot(bids: values, tricksTaken: values,
                                                           isBlindBid: values.map { _ in false })
                let match = BotMatchContext(block: .first, roundIndexInBlock: 0, totalRoundsInBlock: 8,
                    gameMode: mode, totalScores: values, playerIndex: 0, dealerIndex: count - 1,
                    playerCount: count, round: round)
                let request = BotTurnStrategyService.BotTurnDecisionContext(handCards: [.joker],
                    trick: .init(playedCards: []), trump: .clubs, bid: 0, tricksTaken: 0,
                    cardsInRound: 1, playerCount: count, matchContext: match, roundState: round,
                    actingPlayerIndex: 0, blockHistory: Array(repeating: [], count: count))
                let stock = BotTuning(difficulty: difficulty)
                var optedIn = stock
                optedIn.endgameSearchSeed = 17
                var searched = false
                let move = BotTurnStrategyService(tuning: optedIn).makeTurnDecision(context: request,
                    recordSearch: { _, _ in searched = true })
                XCTAssertEqual(searched, difficulty == .hard && mode == .freeForAll && count == 4)
                if !searched {
                    let expected = BotTurnStrategyService(tuning: stock).makeTurnDecision(context: request)
                    XCTAssertEqual(move?.card, expected?.card)
                    XCTAssertEqual(move?.jokerDecision, expected?.jokerDecision)
                }
            }
        }
    }

    func testFollowSuitAndMandatoryTrump() {
        let trump = Card.regular(suit: .clubs, rank: .seven)
        let off = Card.regular(suit: .diamonds, rank: .king)
        let lead = [PlayedTrickCard(playerIndex: 3, card: self.low)]
        XCTAssertEqual(self.policy.actions(hand: [self.ace, trump, off], trick: lead, trump: .clubs).map(\.card), [self.ace])
        XCTAssertEqual(self.policy.actions(hand: [trump, off], trick: lead, trump: .clubs).map(\.card), [trump])
    }

    func testLastTwoTricksAllowExactBidOrOvertrickDependingOnFirstMove() {
        let lead = [PlayedTrickCard(playerIndex: 1, card: .regular(suit: .hearts, rank: .king)),
                    PlayedTrickCard(playerIndex: 2, card: .regular(suit: .hearts, rank: .queen)),
                    PlayedTrickCard(playerIndex: 3, card: .regular(suit: .hearts, rank: .jack))]
        let hands = [[self.ace, self.low], [.regular(suit: .clubs, rank: .seven)],
                     [.regular(suit: .clubs, rank: .eight)], [.regular(suit: .clubs, rank: .nine)]]
        // Seat zero holds the only trump suit. Leading the low heart also wins the last trick.
        for (bid, taken) in [(3, 2), (0, 0), (2, 2)] {
            let results = [self.low, self.ace].map { card in
                self.policy.finish(hands: hands, trick: lead, player: 0, trump: .hearts,
                                   bids: [bid, 1, 0, 0], taken: [taken, 0, 0, 0],
                                   first: .init(card: card, decision: .defaultNonLead))[0]
            }
            XCTAssertEqual(results, [taken + 1, taken + 2])
        }
    }
}
