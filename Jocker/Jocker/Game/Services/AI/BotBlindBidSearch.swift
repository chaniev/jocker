import Foundation

/// Common random deals for every legal pre-deal action. The caller supplies only the public ledger
/// and declarations preceding the seat. A nil bid waits for the shipped open-bid model.
struct BotBlindBidSearch {
    struct Alternative: Codable, Equatable {
        let bid: Int?
        var wins = 0.0
        var margin = 0
        var exact = 0
        var score = 0
        var blindLoss = 0
        var premium = 0
    }

    private struct Deal {
        let hands: [[Card]]
        let trump: Suit?
    }

    static let samples = 6
    private let bidding: BotBiddingService
    private let play: BotEndgameSearch
    private let trump: BotTrumpSelectionService

    init(tuning: BotTuning) {
        var continuation = tuning
        continuation.blindSearchSeed = nil
        self.bidding = BotBiddingService(tuning: continuation)
        self.play = BotEndgameSearch(tuning: continuation)
        self.trump = BotTrumpSelectionService(tuning: continuation)
    }

    func estimates(seat: Int, dealer: Int, round: Int, allowed: [Int], bids: [Int], blind: [Bool],
                   scores: ScoreManager, seed: UInt64) -> [Alternative] {
        let state = GameState(playerCount: 4)
        state.startGame(initialDealerIndex: dealer)
        let schedule = GameConstants.deals(for: .fourth, playerCount: 4)
        let remaining = schedule.dropFirst(round)
        let order = BiddingRules.biddingOrder(dealer: dealer, playerCount: 4)
        let prefix = order.prefix { $0 != seat }
        var declarations = [Int?](repeating: nil, count: 4)
        for player in prefix where blind[player] { declarations[player] = bids[player] }

        var alternatives = ([nil] + allowed.map(Optional.some)).map { Alternative(bid: $0) }
        // Resolve later blind replies before sampling any cards. A pass changes the dealer's right.
        state.restore(players: state.players, block: .fourth, round: round, dealer: dealer,
                      currentPlayer: order[0], phase: .bidding)
        let locks = alternatives.map { option -> [Int?] in
            var result = declarations
            result[seat] = option.bid
            for player in order.dropFirst(prefix.count + 1) {
                result[player] = self.bidding.preDealDecision(for: player, state: state, scores: scores,
                    bids: result.map { $0 ?? 0 }, blind: result.map { $0 != nil })
            }
            return result
        }

        let coordinate = UInt64(round * 4 + seat)
        var rng = BotTurnSamplingService.DeterministicRNG(seed: seed ^ (coordinate &* 0x9E3779B97F4A7C15))
        for _ in 0..<Self.samples {
            let deals = remaining.enumerated().map { offset, count in
                self.deal(count: count, dealer: (dealer + offset) % 4, using: &rng)
            }
            for index in alternatives.indices {
                let ledger = ScoreManager(playerCount: 4)
                ledger.restore(completedBlocks: scores.completedBlocks, currentRounds: scores.currentBlockRoundResults,
                               inProgress: nil, inProgressBlock: nil, inProgressRound: nil)
                for (offset, deal) in deals.enumerated() {
                    let currentDealer = (dealer + offset) % 4
                    state.restore(players: state.players, block: .fourth, round: round + offset, dealer: currentDealer,
                                  currentPlayer: (currentDealer + 1) % 4, phase: .bidding)
                    // On later deals the continuation policy waits for cards on all four seats.
                    let locked = offset == 0 ? locks[index] : Array(repeating: nil, count: 4)
                    let results = self.finish(deal, locked: locked, state: state, scores: ledger)
                    ledger.recordRoundResults(results)
                    if offset == 0 {
                        let result = results[seat]
                        alternatives[index].exact += result.bidMatched ? 1 : 0
                        alternatives[index].score += result.score
                        if result.isBlind { alternatives[index].blindLoss += min(0, result.score) }
                    }
                }
                ledger.finalizeBlock(blockNumber: GameBlock.fourth.rawValue)
                let totals = ledger.totalScores
                let maximum = totals.max()!
                if totals[seat] == maximum {
                    alternatives[index].wins += 1.0 / Double(totals.filter { $0 == maximum }.count)
                }
                alternatives[index].margin += 4 * totals[seat] - totals.reduce(0, +)
                alternatives[index].premium += ledger.completedBlocks.last!.premiumBonuses[seat]
            }
        }
        return alternatives
    }

    static func choice(_ estimates: [Alternative]) -> Int? {
        // Wait wins an exact tie. Mean score margin distinguishes positions in which none of
        // the samples (or all of them) reached first place.
        var best = estimates[0]
        for option in estimates.dropFirst() where option.wins > best.wins ||
            (option.wins == best.wins && option.margin > best.margin) {
            best = option
        }
        return best.bid
    }

    private func deal<R: RandomNumberGenerator>(count: Int, dealer: Int, using rng: inout R) -> Deal {
        let deck = Deck().cards.shuffled(using: &rng)
        var hands = Array(repeating: [Card](), count: 4)
        for index in 0..<(count * 4) { hands[(dealer + 1 + index) % 4].append(deck[index]) }
        let rule = TrumpSelectionRules.rule(for: .fourth, cardsPerPlayer: count, dealerIndex: dealer, playerCount: 4)
        let shown = hands[(dealer + 1) % 4].prefix(rule.cardsToDealBeforeChoicePerPlayer)
        return Deal(hands: hands.map { $0.sorted() },
                    trump: self.trump.selectTrump(from: Array(shown), isPlayerChosenTrumpStage: true))
    }

    private func finish(_ deal: Deal, locked: [Int?], state: GameState, scores: ScoreManager) -> [RoundResult] {
        let order = BiddingRules.biddingOrder(dealer: state.currentDealer, playerCount: 4)
        let blind = locked.map { $0 != nil }
        var answered = blind
        var bids = locked.map { $0 ?? 0 }
        for player in order where !blind[player] {
            let context = BotMatchContextBuilder.build(gameState: state, scoreManager: scores, playerIndex: player, playerCount: 4)!
            let observation = BotOpenBidObservation(hand: deal.hands[player], trump: deal.trump, context: context,
                                                   bids: bids, blind: blind, answered: answered)
            bids[player] = self.bidding.makeBid(observation: observation)
            answered[player] = true
        }
        let taken = self.play.finish(hands: deal.hands, trick: [], player: order[0], trump: deal.trump,
                                     bids: bids, taken: [0, 0, 0, 0], first: nil)
        return bids.indices.map { RoundResult(cardsInRound: deal.hands[$0].count, bid: bids[$0],
                                               tricksTaken: taken[$0], isBlind: blind[$0]) }
    }
}
