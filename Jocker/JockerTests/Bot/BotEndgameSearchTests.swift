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
