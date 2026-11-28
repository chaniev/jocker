import Foundation

extension BotSelfPlayEvolutionEngine {
    /// Shadow decisions never advance the game. Each variant restores one group
    /// of effective candidate parameters to the opponent's values on the same input.
    final class DecisionCoverage {
        struct Variant {
            let name: String
            let turn: BotTurnStrategyService
            let bid: BotBiddingService
            let trump: BotTrumpSelectionService
            let hasDelta: Bool
        }

        var candidateSeat = 0
        private(set) var counts: [String: EventCount] = [:]
        let variants: [Variant]

        init(candidate: BotTuning, baseline: BotTuning) {
            self.variants = Self.groups.map { group in
                let tuning = Self.restoring(group, candidate: candidate, baseline: baseline)
                return Variant(name: group, turn: BotTurnStrategyService(tuning: tuning),
                               bid: BotBiddingService(tuning: tuning), trump: BotTrumpSelectionService(tuning: tuning),
                               hasDelta: tuning != candidate)
            }
        }

        func compare(player: Int, action: String, groups: [String], changed: (Variant) -> Bool) {
            guard player == self.candidateSeat else { return }
            for variant in self.variants where groups.contains(variant.name) {
                self.counts[variant.name + "." + action, default: EventCount()]
                    .add(variant.hasDelta && changed(variant) ? 1 : 0, of: 1)
            }
        }

        typealias Move = (card: Card, jokerDecision: JokerPlayDecision)

        func recordTurn(group: String, actual: Move?, shadow: Move?, request: BotTurnStrategyService.BotTurnDecisionContext) {
            let changed = actual?.card != shadow?.card
            self.counts[group + ".card", default: EventCount()].add(changed ? 1 : 0, of: 1)
            if actual?.card.isJoker == true || shadow?.card.isJoker == true {
                let declarationChanged = changed || actual?.jokerDecision != shadow?.jokerDecision
                self.counts[group + ".joker", default: EventCount()].add(declarationChanged ? 1 : 0, of: 1)
            }
            if group == "opponent", let context = request.matchContext {
                if context.opponentPlayerIndices.contains(where: { (request.roundState?.needsTricks(for: $0) ?? 0) > 0 }) {
                    self.counts["opponent.outstandingBid", default: EventCount()].add(changed ? 1 : 0, of: 1)
                }
                if context.opponents?.snapshots.contains(where: \.hasEvidence) == true {
                    self.counts["opponent.observedHistory", default: EventCount()].add(changed ? 1 : 0, of: 1)
                }
            }
        }

        static let groups = ["turn", "openBid", "blindBid", "trump", "ranking", "rollout", "endgame",
                             "opponent", "joker", "phase", "phaseBlind"]

        private static func restoring(_ group: String, candidate: BotTuning, baseline: BotTuning) -> BotTuning {
            let policy = candidate.runtimePolicy
            let base = baseline.runtimePolicy
            var ranking = policy.ranking
            var rollout = policy.rollout
            var bidding = policy.bidding
            var bid = candidate.bidding

            switch group {
            case "ranking":
                let phases = (ranking.phaseMatchCatchUp, ranking.phasePremiumPressure, ranking.phasePenaltyAvoid)
                let joker = ranking.jokerDeclaration
                ranking = base.ranking
                (ranking.phaseMatchCatchUp, ranking.phasePremiumPressure, ranking.phasePenaltyAvoid) = phases
                ranking.jokerDeclaration = joker
            case "rollout":
                rollout = base.rollout
                rollout.phaseActivation = policy.rollout.phaseActivation
                rollout.phaseUtilityAdjustment = policy.rollout.phaseUtilityAdjustment
            case "joker":
                ranking.jokerDeclaration = base.ranking.jokerDeclaration
                ranking.jokerDeclaration.phaseEarlySpend = policy.ranking.jokerDeclaration.phaseEarlySpend
                ranking.jokerDeclaration.phaseLateSpend = policy.ranking.jokerDeclaration.phaseLateSpend
                ranking.jokerDeclaration.phaseDeclarationPressure = policy.ranking.jokerDeclaration.phaseDeclarationPressure
            case "phase", "phaseBlind":
                bidding.blindPolicy.phaseBlock4 = base.bidding.blindPolicy.phaseBlock4
                if group == "phase" {
                    ranking.phaseMatchCatchUp = base.ranking.phaseMatchCatchUp
                    ranking.phasePremiumPressure = base.ranking.phasePremiumPressure
                    ranking.phasePenaltyAvoid = base.ranking.phasePenaltyAvoid
                    ranking.jokerDeclaration.phaseEarlySpend = base.ranking.jokerDeclaration.phaseEarlySpend
                    ranking.jokerDeclaration.phaseLateSpend = base.ranking.jokerDeclaration.phaseLateSpend
                    ranking.jokerDeclaration.phaseDeclarationPressure = base.ranking.jokerDeclaration.phaseDeclarationPressure
                    rollout.phaseActivation = base.rollout.phaseActivation
                    rollout.phaseUtilityAdjustment = base.rollout.phaseUtilityAdjustment
                }
            case "openBid", "blindBid":
                bid = group == "openBid" ? baseline.bidding : candidate.bidding
                let blind = group == "blindBid" ? baseline.bidding : candidate.bidding
                bid.blindDesperateBehindThreshold = blind.blindDesperateBehindThreshold
                bid.blindCatchUpBehindThreshold = blind.blindCatchUpBehindThreshold
                bid.blindSafeLeadThreshold = blind.blindSafeLeadThreshold
                bid.blindDesperateTargetShare = blind.blindDesperateTargetShare
                bid.blindCatchUpTargetShare = blind.blindCatchUpTargetShare
                bid.blindCatchUpConservativeTargetShare = blind.blindCatchUpConservativeTargetShare
            default:
                break
            }
            let restored = BotRuntimePolicy(ranking: ranking, bidding: bidding, evaluator: policy.evaluator,
                rollout: rollout, endgame: group == "endgame" ? base.endgame : policy.endgame,
                simulation: policy.simulation, handStrength: policy.handStrength, heuristics: policy.heuristics,
                opponentModeling: group == "opponent" ? base.opponentModeling : policy.opponentModeling)
            return BotTuning(difficulty: candidate.difficulty,
                turnStrategy: group == "turn" ? baseline.turnStrategy : candidate.turnStrategy, bidding: bid,
                trumpSelection: group == "trump" ? baseline.trumpSelection : candidate.trumpSelection,
                runtimePolicy: restored, timing: candidate.timing)
        }
    }
}
