import Foundation

/// Evaluates all declarations on the same conditional deals. No table hands or live deck enter the search.
struct BotTrumpSearch {
    struct Alternative: Equatable {
        let suit: Suit?
        var margin = 0
    }

    private struct Deal {
        let hands: [[Card]]
        let stockTrump: Suit?
    }

    static let samples = 6
    private let play: BotEndgameSearch
    private let bidding: BotBiddingService
    private let trump: BotTrumpSelectionService

    init(tuning: BotTuning) {
        var continuation = tuning
        continuation.trumpSearchSeed = nil
        continuation.blindSearchSeed = nil
        self.play = .init(tuning: continuation)
        self.bidding = .init(tuning: continuation)
        self.trump = .init(tuning: continuation)
    }

    func estimates(hand: [Card], seat: Int, block: GameBlock, round: Int, locked: [Int?],
                   scores: ScoreManager, seed: UInt64) -> [Alternative] {
        let deck = Deck().cards
        var unseen = deck
        for card in hand {
            guard let index = unseen.firstIndex(of: card) else { return [] }
            unseen.remove(at: index)
        }
        let remainingRounds = GameConstants.deals(for: block, playerCount: 4).count - round
        var options = ([nil] + Suit.allCases.map(Optional.some)).map { Alternative(suit: $0) }
        let coordinate = UInt64((block.rawValue * 4 + round) * 4 + seat)
        var rng = BotTurnSamplingService.DeterministicRNG(seed: seed ^ (coordinate &* 0x9E3779B97F4A7C15))
        for _ in 0..<Self.samples {
            let deals = (0..<remainingRounds).map { offset in
                self.deal(known: offset == 0 ? hand : [], unseen: offset == 0 ? unseen : deck,
                          chooser: (seat + offset) % 4, using: &rng)
            }
            for index in options.indices {
                options[index].margin += self.blockMargin(deals: deals, suit: options[index].suit, seat: seat,
                    block: block, round: round, locked: locked, scores: scores)
            }
        }
        return options
    }

    private func deal<R: RandomNumberGenerator>(known: [Card], unseen: [Card], chooser: Int, using rng: inout R) -> Deal {
        var cards = unseen.shuffled(using: &rng).makeIterator()
        var hands = Array(repeating: [Card](), count: 4)
        for index in 0..<9 {
            for offset in 0..<4 {
                let card = offset == 0 && index < known.count ? known[index] : cards.next()!
                hands[(chooser + offset) % 4].append(card)
            }
        }
        let stockTrump = known.isEmpty ? self.trump.selectTrump(from: Array(hands[chooser].prefix(3)),
            isPlayerChosenTrumpStage: true) : nil
        return Deal(hands: hands.map { $0.sorted() }, stockTrump: stockTrump)
    }

    private func blockMargin(deals: [Deal], suit: Suit?, seat: Int, block: GameBlock, round: Int,
                             locked: [Int?], scores: ScoreManager) -> Int {
        let ledger = ScoreManager(playerCount: 4)
        ledger.restore(completedBlocks: scores.completedBlocks, currentRounds: scores.currentBlockRoundResults,
                       inProgress: nil, inProgressBlock: nil, inProgressRound: nil)
        let state = GameState(playerCount: 4)
        state.startGame(initialDealerIndex: (seat + 3) % 4)
        for (offset, deal) in deals.enumerated() {
            let chooser = (seat + offset) % 4
            state.restore(players: state.players, block: block, round: round + offset, dealer: (chooser + 3) % 4,
                          currentPlayer: chooser, phase: .bidding)
            let bids = offset == 0 ? locked : self.futureBlindBids(state: state, scores: ledger)
            let results = self.play.scoredRound(hands: deal.hands, trump: offset == 0 ? suit : deal.stockTrump,
                                                locked: bids, state: state, scores: ledger)
            ledger.recordRoundResults(results)
        }
        ledger.finalizeBlock(blockNumber: block.rawValue)
        let totals = ledger.totalScores
        return 4 * totals[seat] - totals.reduce(0, +)
    }

    private func futureBlindBids(state: GameState, scores: ScoreManager) -> [Int?] {
        var bids = [Int?](repeating: nil, count: 4)
        if state.currentBlock == .fourth {
            for player in BiddingRules.biddingOrder(dealer: state.currentDealer, playerCount: 4) {
                bids[player] = self.bidding.preDealDecision(for: player, state: state, scores: scores,
                    bids: bids.map { $0 ?? 0 }, blind: bids.map { $0 != nil })
            }
        }
        return bids
    }
}
