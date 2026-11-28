import Foundation

extension BotSelfPlayEvolutionEngine {
    /// One fixed, common set of hidden deals for every legal action.
    struct OpenBidTeacher {
        struct Alternative: Codable, Equatable {
            let bid: Int
            let meanMarginGain: Double
            let deltaToBaseline: Double
            let pairedStandardError: Double?
            let meanTricks: Double
        }

        struct Estimate: Codable, Equatable {
            let chosen: Int
            let baseline: Int
            let rollouts: Int
            let roundsPlayed: Int
            let alternatives: [Alternative]
        }

        let seed: UInt64
        let rollouts: Int
        let services = makeSeatServices(for: Array(repeating: BotTuning(difficulty: .hard), count: 4))

        func estimate(_ observation: BotOpenBidObservation, baseline: Int, match: SimulationMatch) -> Estimate {
            let context = observation.context
            let seat = context.playerIndex
            let round = context.roundIndexInBlock
            let block = context.blockNumber
            let remaining = context.totalRoundsInBlock - round
            let bids = observation.allowed
            precondition(context.playerCount == 4 && bids.contains(baseline) && self.rollouts > 0)
            let baselineIndex = bids.firstIndex(of: baseline)!
            // Index only by public coordinates and a study seed independent of the match RNG.
            let coordinate = UInt64((block * 16 + round) * 4 + seat)
            var rng = SelfPlayRandomGenerator(seed: self.seed ^ (coordinate &* 0x9E3779B97F4A7C15))
            var margins = Array(repeating: [Double](), count: bids.count)
            var tricks = Array(repeating: 0, count: bids.count)
            let startMargin = Self.margin(match.scores.totalScoresIncludingCurrentBlock, seat: seat)
            for _ in 0..<self.rollouts {
                let hands = Self.sampleHands(observation, using: &rng)
                let futureSeed = rng.next()
                for (index, bid) in bids.enumerated() {
                    let outcome = autoreleasepool {
                        self.continuation(observation, bid: bid, hands: hands, from: match, futureSeed: futureSeed)
                    }
                    margins[index].append(outcome.margin - startMargin)
                    tricks[index] += outcome.tricks
                }
            }
            let alternatives = bids.indices.map { index -> Alternative in
                let deltas = zip(margins[index], margins[baselineIndex]).map(-)
                let count = Double(deltas.count)
                let mean = deltas.reduce(0, +) / count
                let squared = deltas.reduce(0) { $0 + ($1 - mean) * ($1 - mean) }
                return Alternative(bid: bids[index], meanMarginGain: margins[index].reduce(0, +) / count,
                    deltaToBaseline: mean, pairedStandardError: count > 1 ? sqrt(squared / (count * (count - 1))) : nil,
                    meanTricks: Double(tricks[index]) / count)
            }
            return Estimate(chosen: Self.best(alternatives, baseline: baseline), baseline: baseline,
                rollouts: self.rollouts, roundsPlayed: bids.count * self.rollouts * remaining, alternatives: alternatives)
        }

        static func best(_ estimates: [Alternative], baseline: Int) -> Int {
            let bestDelta = estimates.map(\.deltaToBaseline).max()!
            let tied = estimates.filter { abs($0.deltaToBaseline - bestDelta) < 1e-9 }.map(\.bid)
            return tied.contains(baseline) ? baseline : tied.min()!
        }

        static func margin(_ scores: [Int], seat: Int) -> Double {
            let others = scores.reduce(0, +) - scores[seat]
            return Double(scores[seat]) - Double(others) / Double(scores.count - 1)
        }

        static func sampleHands(_ observation: BotOpenBidObservation, using rng: inout SelfPlayRandomGenerator) -> [[Card]] {
            let context = observation.context
            var pool = Deck().cards
            for card in observation.hand {
                pool.remove(at: pool.firstIndex(of: card)!)
            }
            if context.block == .first || context.block == .third {
                // The face-up card is outside all hands. Its suit (or a joker) is public.
                let possible = pool.indices.filter { trumpSuit(from: pool[$0]) == observation.trump }
                let exposed = possible[Int.random(in: 0..<possible.count, using: &rng)]
                pool.remove(at: exposed)
            }
            pool.shuffle(using: &rng)
            var hands = Array(repeating: [Card](), count: context.playerCount)
            var offset = 0
            for seat in hands.indices {
                if seat == context.playerIndex {
                    hands[seat] = observation.hand
                } else {
                    hands[seat] = Array(pool[offset..<(offset + observation.hand.count)]).sorted()
                    offset += observation.hand.count
                }
            }
            return hands
        }

        private func continuation(_ observation: BotOpenBidObservation, bid: Int, hands: [[Card]],
                                  from original: SimulationMatch, futureSeed: UInt64) -> (margin: Double, tricks: Int) {
            let context = observation.context
            let seat = context.playerIndex
            let match = SimulationMatch(playerCount: context.playerCount, initialDealer: context.dealerIndex)
            // The simulated state and score ledger contain only public history at bid time.
            match.state.restore(players: original.state.players, block: context.block, round: context.roundIndexInBlock,
                dealer: context.dealerIndex, currentPlayer: original.state.currentPlayer, phase: original.state.phase)
            match.scores.restore(completedBlocks: original.scores.completedBlocks, currentRounds: original.scores.currentBlockRoundResults,
                                 inProgress: nil, inProgressBlock: nil, inProgressRound: nil)
            let blind = observation.declarations.map { if case .blind = $0 { return true }; return false }
            let locked = observation.declarations.map { if case .blind(let value) = $0 { return value }; return 0 }
            var known = observation.declarations.map { declaration -> Int? in
                if case .open(let value) = declaration { return value }
                return nil
            }
            known[seat] = bid
            var metrics = SimulationMetricsAccumulator(playerCount: context.playerCount)
            let first = simulateScoredRound(.init(hands: hands, dealer: context.dealerIndex, cardsInRound: observation.hand.count,
                trump: observation.trump, preLockedBids: locked, blindSelections: blind, noTrumpControlEmphasisMultiplier: 1,
                knownOpenBids: known, match: match), services: self.services, metrics: &metrics)
            match.scores.recordRoundResults(first.roundResults)
            match.state.startNewRound()
            var rng = SelfPlayRandomGenerator(seed: futureSeed)
            let laterRounds = context.totalRoundsInBlock - context.roundIndexInBlock - 1
            for _ in 0..<laterRounds {
                simulateMatchRound(match: match, blockNumber: context.blockNumber, cardsInRound: match.state.currentCardsPerPlayer,
                                   services: self.services, metrics: &metrics, using: &rng)
            }
            match.scores.finalizeBlock(blockNumber: context.blockNumber)
            return (Self.margin(match.scores.totalScores, seat: seat), first.roundResults[seat].tricksTaken)
        }
    }
}
