import Foundation

/// Paired, public-information rollouts for the last three tricks in a four-seat individual game.
struct BotEndgameSearch {
    typealias Move = BotTurnCandidateRankingService.Move
    typealias Request = BotTurnStrategyService.BotTurnDecisionContext

    struct Estimate {
        let moves: [Move]
        let margins: [Int] // Sum of three times the margin over all paired samples.
        let chosen: Int
    }

    private let heuristics: BotTurnCardHeuristicsService
    private let simulation: BotTurnSimulationService
    private let bidding: BotBiddingService
    private let trumpSelection: BotTrumpSelectionService
    static let samples = 12

    init(tuning: BotTuning) {
        self.heuristics = .init(tuning: tuning)
        self.simulation = .init(policy: tuning.runtimePolicy.simulation, opponentOrderResolver: .init())
        self.bidding = .init(tuning: tuning)
        self.trumpSelection = .init(tuning: tuning)
    }

    func actions(hand: [Card], trick: [PlayedTrickCard], trump: Suit?) -> [Move] {
        let snapshot = BotTurnCardHeuristicsService.TrickSnapshot(playedCards: trick)
        return Set(hand).sorted().filter { snapshot.canPlayCard($0, fromHand: hand, trump: trump) }.flatMap { card in
            self.heuristics.candidateDecisions(for: card, trick: snapshot, shouldChaseTrick: true).map {
                Move(card: card, decision: $0)
            }
        }
    }

    func estimate(_ request: Request, moves: [Move], baseline: Move, seed: UInt64) -> Estimate? {
        guard let context = request.matchContext, context.playerCount == 4, !context.isPairsMode,
              let round = request.roundState, let cards = request.cardsInRound,
              round.bids.count == 4, round.isBlindBid.count == 4, round.tricksTaken.count == 4,
              request.blockHistory.count == 4, request.blockHistory.allSatisfy({ $0.count == context.roundIndexInBlock }),
              request.completedTricksInRound.count == cards - request.handCards.count,
              let stock = moves.firstIndex(where: { $0.card == baseline.card && $0.decision == baseline.decision }),
              let deals = BotEndgameDeals(hand: request.handCards, seat: context.playerIndex,
                  history: request.completedTricksInRound, trick: request.trick.playedCards, trump: request.trump,
                  automaticTrump: context.block == .first || context.block == .third) else { return nil }
        let seat = context.playerIndex
        let coordinate = ((context.blockNumber * 10 + context.roundIndexInBlock) * 4 + seat) * 10 + request.handCards.count
        var rng = BotTurnSamplingService.DeterministicRNG(seed: seed ^ (UInt64(coordinate) &* 0x9E3779B97F4A7C15))
        let livePremium = request.blockHistory.contains { $0.allSatisfy(\.bidMatched) }
        var margins = Array(repeating: 0, count: moves.count)
        for _ in 0..<Self.samples {
            let hands = deals.sample(using: &rng)
            let future = livePremium ? self.futureRounds(context, using: &rng) : []
            for (index, move) in moves.enumerated() {
                let taken = self.finish(hands: hands, trick: request.trick.playedCards, player: seat, trump: request.trump,
                                        bids: round.bids, taken: round.tricksTaken, first: move)
                let results = taken.indices.map { RoundResult(cardsInRound: cards, bid: round.bids[$0],
                                                              tricksTaken: taken[$0], isBlind: round.isBlindBid[$0]) }
                var scores = results.map(\.score)
                if livePremium {
                    let history = results.indices.map { player in
                        request.blockHistory[player] + [results[player]] + future.map { $0[player] }
                    }
                    scores = PremiumRules.finalizeBlockScores(blockRoundResults: history, blockNumber: context.blockNumber,
                                                              playerCount: 4).finalScores
                }
                margins[index] += 4 * scores[seat] - scores.reduce(0, +)
            }
        }
        let maximum = margins.max()
        let chosen = margins[stock] == maximum ? stock : margins.firstIndex { $0 == maximum }!
        return Estimate(moves: moves, margins: margins, chosen: chosen)
    }

    /// Each continuation player sees only its own hand, public trick, bid and trick count.
    func finish(hands initialHands: [[Card]], trick initialTrick: [PlayedTrickCard], player initialSeat: Int,
                trump: Suit?, bids: [Int], taken initialTaken: [Int], first: Move?) -> [Int] {
        var hands = initialHands
        var trick = initialTrick
        var seat = initialSeat
        var taken = initialTaken
        var forced = first
        while !hands[seat].isEmpty {
            if let move = forced {
                hands[seat].remove(at: hands[seat].firstIndex(of: move.card)!)
                trick.append(.init(playerIndex: seat, card: move.card, jokerPlayStyle: move.decision.style,
                                   jokerLeadDeclaration: move.decision.leadDeclaration))
                forced = nil
            } else if let play = self.simulation.simulatedMove(playerIndex: seat, hand: &hands[seat], trick: trick,
                trump: trump, bid: bids[seat], tricksTaken: taken[seat], shouldPreferControl: taken[seat] < bids[seat]) {
                trick.append(play)
            }
            if trick.count == 4 {
                seat = TrickTakingResolver.winnerPlayerIndex(playedCards: trick, trump: trump)!
                taken[seat] += 1
                trick.removeAll(keepingCapacity: true)
            } else {
                seat = (seat + 1) % 4
            }
        }
        return taken
    }

    /// A cheap continuation policy bids after the deal and plays from its own seat.
    /// The future deals and decisions are shared across branches of the current position.
    private func futureRounds<R: RandomNumberGenerator>(_ context: BotMatchContext, using rng: inout R) -> [[RoundResult]] {
        let schedule = GameConstants.deals(for: context.block, playerCount: 4)
        var dealer = context.dealerIndex
        return schedule.dropFirst(context.roundIndexInBlock + 1).map { count in
            dealer = (dealer + 1) % 4
            let order = BiddingRules.biddingOrder(dealer: dealer, playerCount: 4)
            let deck = Deck().cards.shuffled(using: &rng)
            var hands = Array(repeating: [Card](), count: 4)
            for index in 0..<(count * 4) { hands[order[index % 4]].append(deck[index]) }
            let rule = TrumpSelectionRules.rule(for: context.block, cardsPerPlayer: count, dealerIndex: dealer, playerCount: 4)
            let trump: Suit?
            switch rule.strategy {
            case .automaticTopDeckCard: trump = deck[count * 4].suit
            case .playerOnDealerLeft:
                trump = self.trumpSelection.selectTrump(from: Array(hands[order[0]].prefix(rule.cardsToDealBeforeChoicePerPlayer)),
                                                        isPlayerChosenTrumpStage: true)
            }
            var bids = Array(repeating: 0, count: 4)
            for player in order {
                let forbidden = BiddingRules.dealerForbiddenBid(forPlayer: player, dealer: dealer, cardsInRound: count,
                                                                bids: bids, playerCount: 4)
                bids[player] = self.bidding.makeBid(hand: hands[player], cardsInRound: count, trump: trump, forbiddenBid: forbidden)
            }
            let taken = self.finish(hands: hands, trick: [], player: order[0], trump: trump,
                                    bids: bids, taken: [0, 0, 0, 0], first: nil)
            return bids.indices.map { RoundResult(cardsInRound: count, bid: bids[$0], tricksTaken: taken[$0], isBlind: false) }
        }
    }

    func scoredRound(hands: [[Card]], trump: Suit?, locked: [Int?], state: GameState, scores: ScoreManager) -> [RoundResult] {
        let order = BiddingRules.biddingOrder(dealer: state.currentDealer, playerCount: 4)
        let blind = locked.map { $0 != nil }
        var answered = blind
        var bids = locked.map { $0 ?? 0 }
        for player in order where !blind[player] {
            let context = BotMatchContextBuilder.build(gameState: state, scoreManager: scores, playerIndex: player, playerCount: 4)!
            let observation = BotOpenBidObservation(hand: hands[player], trump: trump, context: context,
                                                   bids: bids, blind: blind, answered: answered)
            bids[player] = self.bidding.makeBid(observation: observation)
            answered[player] = true
        }
        let taken = self.finish(hands: hands, trick: [], player: order[0], trump: trump,
                                     bids: bids, taken: [0, 0, 0, 0], first: nil)
        return bids.indices.map { RoundResult(cardsInRound: hands[$0].count, bid: bids[$0],
                                               tricksTaken: taken[$0], isBlind: blind[$0]) }
    }
}
