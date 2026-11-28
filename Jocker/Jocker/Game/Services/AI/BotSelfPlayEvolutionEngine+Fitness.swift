//
//  BotSelfPlayEvolutionEngine+Fitness.swift
//  Jocker
//
//  Created by Codex on 04.03.2026.
//

import Foundation

extension BotSelfPlayEvolutionEngine {
    /// Веса и нормализации только для основной цели (winRate, scoreDiff, underbid, premiumAssist, premiumPenaltyTarget).
    struct PrimaryFitnessWeights {
        let winRateWeight: Double
        let scoreDiffWeight: Double
        let underbidLossWeight: Double
        let premiumAssistWeight: Double
        let premiumPenaltyTargetWeight: Double
        let scoreDiffNormalization: Double
        let underbidLossNormalization: Double
        let premiumAssistNormalization: Double
        let premiumPenaltyTargetNormalization: Double
    }

    /// Веса штрафов за guardrail-метрики (чем выше вклад — тем сильнее штраф за отклонение).
    struct GuardrailPenaltyWeights {
        let bidAccuracyWeight: Double
        let overbidWeight: Double
        let blindSuccessWeight: Double
        let penaltyTargetWeight: Double
        let earlyJokerSpendWeight: Double
        let leftNeighborPremiumAssistWeight: Double
        let jokerWishWinWeight: Double
    }

    /// Приемлемые диапазоны guardrail-метрик.
    /// Для метрик "higher is better" штрафуется только часть ниже минимума.
    /// Для метрик "lower is better" штрафуется только часть выше максимума.
    struct GuardrailThresholds {
        let bidAccuracyMinimum: Double
        let overbidMaximum: Double
        let blindSuccessMinimum: Double
        let penaltyTargetMaximum: Double
        let earlyJokerSpendMaximum: Double
        let leftNeighborPremiumAssistMaximum: Double
        let jokerWishWinMinimum: Double
    }

    struct EventCount: Codable, Equatable {
        var numerator = 0
        var denominator = 0

        var rate: Double? {
            denominator > 0 ? Double(numerator) / Double(denominator) : nil
        }

        mutating func add(_ numerator: Int, of denominator: Int) {
            self.numerator += numerator
            self.denominator += denominator
        }
    }

    struct FitnessBreakdown {
        /// Итоговый критерий отбора: primaryFitness - guardrailPenalty.
        let fitness: Double
        let legacyFitness: Double
        let primaryFitness: Double
        let guardrailPenalty: Double
        let finalFitness: Double
        let winRate: Double
        let averageScoreDiff: Double
        let averageUnderbidLoss: Double
        let averageTrumpDensityUnderbidLoss: Double
        let averageNoTrumpControlUnderbidLoss: Double
        let averagePremiumAssistLoss: Double
        let averagePremiumPenaltyTargetLoss: Double
        let premiumCaptureRate: Double
        let blindSuccessRate: Double
        let jokerWishWinRate: Double
        let earlyJokerSpendRate: Double
        let penaltyTargetRate: Double
        let bidAccuracyRate: Double
        let overbidRate: Double
        let blindBidRateBlock4: Double
        let averageBlindBidSize: Double
        let blindBidWhenBehindRate: Double
        let blindBidWhenLeadingRate: Double
        let earlyLeadWishJokerRate: Double
        let leftNeighborPremiumAssistRate: Double

        var events: [String: EventCount] = [:]
        var contributions: [String: Double] = [:]

        static let zero = FitnessBreakdown(
            fitness: 0.0,
            legacyFitness: 0.0,
            primaryFitness: 0.0,
            guardrailPenalty: 0.0,
            finalFitness: 0.0,
            winRate: 0.0,
            averageScoreDiff: 0.0,
            averageUnderbidLoss: 0.0,
            averageTrumpDensityUnderbidLoss: 0.0,
            averageNoTrumpControlUnderbidLoss: 0.0,
            averagePremiumAssistLoss: 0.0,
            averagePremiumPenaltyTargetLoss: 0.0,
            premiumCaptureRate: 0.0,
            blindSuccessRate: 0.0,
            jokerWishWinRate: 0.0,
            earlyJokerSpendRate: 0.0,
            penaltyTargetRate: 0.0,
            bidAccuracyRate: 0.0,
            overbidRate: 0.0,
            blindBidRateBlock4: 0.0,
            averageBlindBidSize: 0.0,
            blindBidWhenBehindRate: 0.0,
            blindBidWhenLeadingRate: 0.0,
            earlyLeadWishJokerRate: 0.0,
            leftNeighborPremiumAssistRate: 0.0
        )
    }

    struct FitnessScoringConfig {
        let primaryWeights: PrimaryFitnessWeights
        let guardrailWeights: GuardrailPenaltyWeights
        let guardrailThresholds: GuardrailThresholds
        /// Legacy: все 7 компонент (включая trumpDensity и noTrumpControl).
        let legacyWinRateWeight: Double
        let legacyScoreDiffWeight: Double
        let legacyUnderbidLossWeight: Double
        let legacyTrumpDensityUnderbidWeight: Double
        let legacyNoTrumpControlUnderbidWeight: Double
        let legacyPremiumAssistWeight: Double
        let legacyPremiumPenaltyTargetWeight: Double
        let legacyScoreDiffNormalization: Double
        let legacyUnderbidLossNormalization: Double
        let legacyTrumpDensityUnderbidNormalization: Double
        let legacyNoTrumpControlUnderbidNormalization: Double
        let legacyPremiumAssistNormalization: Double
        let legacyPremiumPenaltyTargetNormalization: Double

        init(config: SelfPlayEvolutionConfig) {
            self.primaryWeights = PrimaryFitnessWeights(
                winRateWeight: config.fitnessWinRateWeight,
                scoreDiffWeight: config.fitnessScoreDiffWeight,
                underbidLossWeight: config.fitnessUnderbidLossWeight,
                premiumAssistWeight: config.fitnessPremiumAssistWeight,
                premiumPenaltyTargetWeight: config.fitnessPremiumPenaltyTargetWeight,
                scoreDiffNormalization: config.scoreDiffNormalization,
                underbidLossNormalization: config.underbidLossNormalization,
                premiumAssistNormalization: config.premiumAssistNormalization,
                premiumPenaltyTargetNormalization: config.premiumPenaltyTargetNormalization
            )
            self.guardrailWeights = GuardrailPenaltyWeights(
                bidAccuracyWeight: config.guardrailBidAccuracyWeight,
                overbidWeight: config.guardrailOverbidWeight,
                blindSuccessWeight: config.guardrailBlindSuccessWeight,
                penaltyTargetWeight: config.guardrailPenaltyTargetWeight,
                earlyJokerSpendWeight: config.guardrailEarlyJokerSpendWeight,
                leftNeighborPremiumAssistWeight: config.guardrailLeftNeighborPremiumAssistWeight,
                jokerWishWinWeight: config.guardrailJokerWishWinWeight
            )
            self.guardrailThresholds = GuardrailThresholds(
                bidAccuracyMinimum: config.guardrailBidAccuracyMinimum,
                overbidMaximum: config.guardrailOverbidMaximum,
                blindSuccessMinimum: config.guardrailBlindSuccessMinimum,
                penaltyTargetMaximum: config.guardrailPenaltyTargetMaximum,
                earlyJokerSpendMaximum: config.guardrailEarlyJokerSpendMaximum,
                leftNeighborPremiumAssistMaximum: config.guardrailLeftNeighborPremiumAssistMaximum,
                jokerWishWinMinimum: config.guardrailJokerWishWinMinimum
            )
            self.legacyWinRateWeight = config.fitnessWinRateWeight
            self.legacyScoreDiffWeight = config.fitnessScoreDiffWeight
            self.legacyUnderbidLossWeight = config.fitnessUnderbidLossWeight
            self.legacyTrumpDensityUnderbidWeight = config.fitnessTrumpDensityUnderbidWeight
            self.legacyNoTrumpControlUnderbidWeight = config.fitnessNoTrumpControlUnderbidWeight
            self.legacyPremiumAssistWeight = config.fitnessPremiumAssistWeight
            self.legacyPremiumPenaltyTargetWeight = config.fitnessPremiumPenaltyTargetWeight
            self.legacyScoreDiffNormalization = config.scoreDiffNormalization
            self.legacyUnderbidLossNormalization = config.underbidLossNormalization
            self.legacyTrumpDensityUnderbidNormalization = config.trumpDensityUnderbidNormalization
            self.legacyNoTrumpControlUnderbidNormalization = config.noTrumpControlUnderbidNormalization
            self.legacyPremiumAssistNormalization = config.premiumAssistNormalization
            self.legacyPremiumPenaltyTargetNormalization = config.premiumPenaltyTargetNormalization
        }

        /// Только winRate, scoreDiff, underbidLoss, premiumAssist, premiumPenaltyTarget.
        func primaryFitness(
            winRate: Double,
            averageScoreDiff: Double,
            averageUnderbidLoss: Double,
            averagePremiumAssistLoss: Double,
            averagePremiumPenaltyTargetLoss: Double
        ) -> Double {
            primaryFitnessComponents(
                winRate: winRate,
                averageScoreDiff: averageScoreDiff,
                averageUnderbidLoss: averageUnderbidLoss,
                averagePremiumAssistLoss: averagePremiumAssistLoss,
                averagePremiumPenaltyTargetLoss: averagePremiumPenaltyTargetLoss
            ).reduce(0.0) { $0 + $1.1 }
        }

        func primaryFitnessComponents(
            winRate: Double,
            averageScoreDiff: Double,
            averageUnderbidLoss: Double,
            averagePremiumAssistLoss: Double,
            averagePremiumPenaltyTargetLoss: Double
        ) -> [(String, Double)] {
            let w = primaryWeights
            return [
                ("winRate", winRate * w.winRateWeight),
                ("averageScoreDiff", (averageScoreDiff / w.scoreDiffNormalization) * w.scoreDiffWeight),
                ("averageUnderbidLoss", -(averageUnderbidLoss / w.underbidLossNormalization) * w.underbidLossWeight),
                ("averagePremiumAssistLoss", -(averagePremiumAssistLoss / w.premiumAssistNormalization) * w.premiumAssistWeight),
                ("averagePremiumPenaltyTargetLoss", -(averagePremiumPenaltyTargetLoss / w.premiumPenaltyTargetNormalization) * w.premiumPenaltyTargetWeight)
            ]
        }

        /// Сумма штрафов по guardrail-метрикам. nil = нет данных, вклад по этой метрике 0.
        func guardrailPenalty(
            bidAccuracyRate: Double?,
            overbidRate: Double?,
            blindSuccessRate: Double?,
            penaltyTargetRate: Double?,
            earlyJokerSpendRate: Double?,
            leftNeighborPremiumAssistRate: Double?,
            jokerWishWinRate: Double?
        ) -> Double {
            guardrailPenaltyComponents(
                bidAccuracyRate: bidAccuracyRate,
                overbidRate: overbidRate,
                blindSuccessRate: blindSuccessRate,
                penaltyTargetRate: penaltyTargetRate,
                earlyJokerSpendRate: earlyJokerSpendRate,
                leftNeighborPremiumAssistRate: leftNeighborPremiumAssistRate,
                jokerWishWinRate: jokerWishWinRate
            ).reduce(0.0) { $0 + $1.1 }
        }

        func guardrailPenaltyComponents(
            bidAccuracyRate: Double?,
            overbidRate: Double?,
            blindSuccessRate: Double?,
            penaltyTargetRate: Double?,
            earlyJokerSpendRate: Double?,
            leftNeighborPremiumAssistRate: Double?,
            jokerWishWinRate: Double?
        ) -> [(String, Double)] {
            let g = guardrailWeights
            let t = guardrailThresholds
            return [
                ("bidAccuracyRate", normalizedShortfallPenalty(rate: bidAccuracyRate, minimum: t.bidAccuracyMinimum, weight: g.bidAccuracyWeight)),
                ("overbidRate", normalizedExcessPenalty(rate: overbidRate, maximum: t.overbidMaximum, weight: g.overbidWeight)),
                ("blindSuccessRate", normalizedShortfallPenalty(rate: blindSuccessRate, minimum: t.blindSuccessMinimum, weight: g.blindSuccessWeight)),
                ("penaltyTargetRate", normalizedExcessPenalty(rate: penaltyTargetRate, maximum: t.penaltyTargetMaximum, weight: g.penaltyTargetWeight)),
                ("earlyJokerSpendRate", normalizedExcessPenalty(rate: earlyJokerSpendRate, maximum: t.earlyJokerSpendMaximum, weight: g.earlyJokerSpendWeight)),
                ("leftNeighborPremiumAssistRate", normalizedExcessPenalty(rate: leftNeighborPremiumAssistRate, maximum: t.leftNeighborPremiumAssistMaximum, weight: g.leftNeighborPremiumAssistWeight)),
                ("jokerWishWinRate", normalizedShortfallPenalty(rate: jokerWishWinRate, minimum: t.jokerWishWinMinimum, weight: g.jokerWishWinWeight))
            ]
        }

        private func normalizedShortfallPenalty(
            rate: Double?,
            minimum: Double,
            weight: Double
        ) -> Double {
            guard weight > 0, let rate else { return 0.0 }
            guard minimum > 0 else { return 0.0 }
            let shortfall = max(0.0, minimum - rate)
            return min(1.0, shortfall / minimum) * weight
        }

        private func normalizedExcessPenalty(
            rate: Double?,
            maximum: Double,
            weight: Double
        ) -> Double {
            guard weight > 0, let rate else { return 0.0 }
            guard maximum < 1.0 else { return 0.0 }
            let excess = max(0.0, rate - maximum)
            return min(1.0, excess / max(1.0 - maximum, 1e-9)) * weight
        }

        /// Старая формула: все 7 компонент (включая trumpDensity и noTrumpControl).
        func legacyFitness(
            winRate: Double,
            averageScoreDiff: Double,
            averageUnderbidLoss: Double,
            averageTrumpDensityUnderbidLoss: Double,
            averageNoTrumpControlUnderbidLoss: Double,
            averagePremiumAssistLoss: Double,
            averagePremiumPenaltyTargetLoss: Double
        ) -> Double {
            return winRate * legacyWinRateWeight +
                (averageScoreDiff / legacyScoreDiffNormalization) * legacyScoreDiffWeight +
                -(averageUnderbidLoss / legacyUnderbidLossNormalization) * legacyUnderbidLossWeight +
                -(averageTrumpDensityUnderbidLoss / legacyTrumpDensityUnderbidNormalization) * legacyTrumpDensityUnderbidWeight +
                -(averageNoTrumpControlUnderbidLoss / legacyNoTrumpControlUnderbidNormalization) * legacyNoTrumpControlUnderbidWeight +
                -(averagePremiumAssistLoss / legacyPremiumAssistNormalization) * legacyPremiumAssistWeight +
                -(averagePremiumPenaltyTargetLoss / legacyPremiumPenaltyTargetNormalization) * legacyPremiumPenaltyTargetWeight
        }
    }

    /// Summary payload for one candidate evaluation (games × seat rotations).
    struct CandidateSummary {
        let gamesCount: Int
        let seatRotationsCount: Int
        var evaluationsCount: Int { gamesCount * seatRotationsCount }
    }

    /// Unified worker payload: fitness breakdown + aggregated simulation metrics + candidate summary.
    struct CandidateEvaluationResult {
        var elapsedSeconds: TimeInterval = 0
        let fitnessBreakdown: FitnessBreakdown
        let aggregatedMetrics: SimulatedGameOutcome
        let candidateSummary: CandidateSummary
    }

    /// Неизменяемый конфиг для оценки кандидата (без сидов). Используется в evaluateCandidate для sequential и parallel.
    struct EvolutionExecutionConfig {
        let playerCount: Int
        let roundsPerGame: Int
        let cardsPerRoundRange: ClosedRange<Int>
        let useFullMatchRules: Bool
        let rotateCandidateAcrossSeats: Bool
        let fitnessScoring: FitnessScoringConfig
    }

    struct FitnessEvaluationContext {
        let playerCount: Int
        let roundsPerGame: Int
        let cardsPerRoundRange: ClosedRange<Int>
        let evaluationSeeds: [UInt64]
        let useFullMatchRules: Bool
        let rotateCandidateAcrossSeats: Bool
        let fitnessScoring: FitnessScoringConfig

        func withEvaluationSeeds(_ evaluationSeeds: [UInt64]) -> FitnessEvaluationContext {
            return FitnessEvaluationContext(
                playerCount: playerCount,
                roundsPerGame: roundsPerGame,
                cardsPerRoundRange: cardsPerRoundRange,
                evaluationSeeds: evaluationSeeds,
                useFullMatchRules: useFullMatchRules,
                rotateCandidateAcrossSeats: rotateCandidateAcrossSeats,
                fitnessScoring: fitnessScoring
            )
        }
    }

    private struct CandidateSeatMetrics {
        let winShare: Double
        let scoreDiff: Double
        let underbidLoss: Double
        let trumpDensityUnderbidLoss: Double
        let noTrumpControlUnderbidLoss: Double
        let premiumAssistLoss: Double
        let premiumPenaltyTargetLoss: Double
    }

    private struct FitnessAccumulator {
        private var totalWinRate = 0.0
        private var totalScoreDiff = 0.0
        private var totalUnderbidLoss = 0.0
        private var totalTrumpDensityUnderbidLoss = 0.0
        private var totalNoTrumpControlUnderbidLoss = 0.0
        private var totalPremiumAssistLoss = 0.0
        private var totalPremiumPenaltyTargetLoss = 0.0
        private var events: [String: EventCount] = [:]
        private var samplesCount = 0

        mutating func append(_ metrics: CandidateSeatMetrics, snapshot: SimulationMetricsSnapshot, seat: Int) {
            totalWinRate += metrics.winShare
            totalScoreDiff += metrics.scoreDiff
            totalUnderbidLoss += metrics.underbidLoss
            totalTrumpDensityUnderbidLoss += metrics.trumpDensityUnderbidLoss
            totalNoTrumpControlUnderbidLoss += metrics.noTrumpControlUnderbidLoss
            totalPremiumAssistLoss += metrics.premiumAssistLoss
            totalPremiumPenaltyTargetLoss += metrics.premiumPenaltyTargetLoss
            self.events["premiumCaptureRate", default: EventCount()].add(snapshot.premiumCapturedBlocksCount[seat], of: snapshot.totalBlocksCount[seat])
            self.events["blindSuccessRate", default: EventCount()].add(snapshot.successfulBlindRoundsCount[seat], of: snapshot.totalBlindRoundsCount[seat])
            self.events["jokerWishWinRate", default: EventCount()].add(snapshot.winningWishLeadDeclarationCounts[seat], of: snapshot.totalWishLeadDeclarationCounts[seat])
            self.events["earlyJokerSpendRate", default: EventCount()].add(snapshot.earlyJokerPlayCounts[seat], of: snapshot.totalJokerPlayCounts[seat])
            self.events["penaltyTargetRate", default: EventCount()].add(snapshot.penaltyTargetBlocksCount[seat], of: snapshot.totalBlocksCount[seat])
            self.events["bidAccuracyRate", default: EventCount()].add(snapshot.exactBidRoundsCount[seat], of: snapshot.totalRoundsCount[seat])
            self.events["overbidRate", default: EventCount()].add(snapshot.overbidRoundsCount[seat], of: snapshot.totalRoundsCount[seat])
            self.events["blindBidRateBlock4", default: EventCount()].add(snapshot.blindDealsBlock4Count[seat], of: snapshot.totalDealsBlock4Count[seat])
            self.events["averageBlindBidSize", default: EventCount()].add(snapshot.totalBlindBidAmount[seat], of: snapshot.totalBlindRoundsCount[seat])
            self.events["blindBidWhenBehindRate", default: EventCount()].add(snapshot.blindChosenWhenBehindCount[seat], of: snapshot.blindOpportunitiesWhenBehindCount[seat])
            self.events["blindBidWhenLeadingRate", default: EventCount()].add(snapshot.blindChosenWhenLeadingCount[seat], of: snapshot.blindOpportunitiesWhenLeadingCount[seat])
            self.events["earlyLeadWishJokerRate", default: EventCount()].add(snapshot.totalEarlyLeadWishCounts[seat], of: snapshot.totalRoundsCount[seat])
            self.events["leftNeighborPremiumAssistRate", default: EventCount()].add(snapshot.assistedLeftNeighborPremiumCount[seat], of: snapshot.leftNeighborPremiumEventsCount[seat])
            samplesCount += 1
        }

        func makeBreakdown(fitnessScoring: FitnessScoringConfig) -> FitnessBreakdown {
            guard samplesCount > 0 else { return .zero }

            let denominator = Double(samplesCount)
            let averageWinRate = totalWinRate / denominator
            let averageScoreDiff = totalScoreDiff / denominator
            let averageUnderbidLoss = totalUnderbidLoss / denominator
            let averageTrumpDensityUnderbidLoss = totalTrumpDensityUnderbidLoss / denominator
            let averageNoTrumpControlUnderbidLoss = totalNoTrumpControlUnderbidLoss / denominator
            let averagePremiumAssistLoss = totalPremiumAssistLoss / denominator
            let averagePremiumPenaltyTargetLoss = totalPremiumPenaltyTargetLoss / denominator
            let premiumCaptureRate = self.events["premiumCaptureRate"]?.rate
            let blindSuccessRate = self.events["blindSuccessRate"]?.rate
            let jokerWishWinRate = self.events["jokerWishWinRate"]?.rate
            let earlyJokerSpendRate = self.events["earlyJokerSpendRate"]?.rate
            let penaltyTargetRate = self.events["penaltyTargetRate"]?.rate
            let bidAccuracyRate = self.events["bidAccuracyRate"]?.rate
            let overbidRate = self.events["overbidRate"]?.rate
            let blindBidRateBlock4 = self.events["blindBidRateBlock4"]?.rate
            let averageBlindBidSize = self.events["averageBlindBidSize"]?.rate
            let blindBidWhenBehindRate = self.events["blindBidWhenBehindRate"]?.rate
            let blindBidWhenLeadingRate = self.events["blindBidWhenLeadingRate"]?.rate
            let earlyLeadWishJokerRate = self.events["earlyLeadWishJokerRate"]?.rate
            let leftNeighborPremiumAssistRate = self.events["leftNeighborPremiumAssistRate"]?.rate

            let legacy = fitnessScoring.legacyFitness(
                winRate: averageWinRate,
                averageScoreDiff: averageScoreDiff,
                averageUnderbidLoss: averageUnderbidLoss,
                averageTrumpDensityUnderbidLoss: averageTrumpDensityUnderbidLoss,
                averageNoTrumpControlUnderbidLoss: averageNoTrumpControlUnderbidLoss,
                averagePremiumAssistLoss: averagePremiumAssistLoss,
                averagePremiumPenaltyTargetLoss: averagePremiumPenaltyTargetLoss
            )
            let primaryComponents = fitnessScoring.primaryFitnessComponents(
                winRate: averageWinRate,
                averageScoreDiff: averageScoreDiff,
                averageUnderbidLoss: averageUnderbidLoss,
                averagePremiumAssistLoss: averagePremiumAssistLoss,
                averagePremiumPenaltyTargetLoss: averagePremiumPenaltyTargetLoss
            )
            let penalties = fitnessScoring.guardrailPenaltyComponents(
                bidAccuracyRate: bidAccuracyRate,
                overbidRate: overbidRate,
                blindSuccessRate: blindSuccessRate,
                penaltyTargetRate: penaltyTargetRate,
                earlyJokerSpendRate: earlyJokerSpendRate,
                leftNeighborPremiumAssistRate: leftNeighborPremiumAssistRate,
                jokerWishWinRate: jokerWishWinRate
            )
            let primary = primaryComponents.reduce(0.0) { $0 + $1.1 }
            let guardrail = penalties.reduce(0.0) { $0 + $1.1 }
            let contributions = Dictionary(uniqueKeysWithValues: primaryComponents + penalties.map { ("penalty." + $0.0, -$0.1) })
            let finalFitness = primary - guardrail

            return FitnessBreakdown(
                fitness: finalFitness,
                legacyFitness: legacy,
                primaryFitness: primary,
                guardrailPenalty: guardrail,
                finalFitness: finalFitness,
                winRate: averageWinRate,
                averageScoreDiff: averageScoreDiff,
                averageUnderbidLoss: averageUnderbidLoss,
                averageTrumpDensityUnderbidLoss: averageTrumpDensityUnderbidLoss,
                averageNoTrumpControlUnderbidLoss: averageNoTrumpControlUnderbidLoss,
                averagePremiumAssistLoss: averagePremiumAssistLoss,
                averagePremiumPenaltyTargetLoss: averagePremiumPenaltyTargetLoss,
                premiumCaptureRate: premiumCaptureRate ?? 0.0,
                blindSuccessRate: blindSuccessRate ?? 0.0,
                jokerWishWinRate: jokerWishWinRate ?? 0.0,
                earlyJokerSpendRate: earlyJokerSpendRate ?? 0.0,
                penaltyTargetRate: penaltyTargetRate ?? 0.0,
                bidAccuracyRate: bidAccuracyRate ?? 0.0,
                overbidRate: overbidRate ?? 0.0,
                blindBidRateBlock4: blindBidRateBlock4 ?? 0.0,
                averageBlindBidSize: averageBlindBidSize ?? 0.0,
                blindBidWhenBehindRate: blindBidWhenBehindRate ?? 0.0,
                blindBidWhenLeadingRate: blindBidWhenLeadingRate ?? 0.0,
                earlyLeadWishJokerRate: earlyLeadWishJokerRate ?? 0.0,
                leftNeighborPremiumAssistRate: leftNeighborPremiumAssistRate ?? 0.0,
                events: self.events,
                contributions: contributions
            )
        }

    }

    private static func candidateSeatIndices(
        playerCount: Int,
        rotateCandidateAcrossSeats: Bool
    ) -> [Int] {
        guard playerCount > 0 else { return [] }
        if rotateCandidateAcrossSeats {
            return Array(0..<playerCount)
        }
        return [0]
    }

    private static func doubleMetricValue(
        _ values: [Double],
        at index: Int
    ) -> Double {
        guard values.indices.contains(index) else { return 0.0 }
        return values[index]
    }

    private static func candidateSeatMetrics(
        from gameOutcome: SimulatedGameOutcome,
        candidateSeat: Int,
        playerCount: Int
    ) -> CandidateSeatMetrics? {
        let totalScores = gameOutcome.totalScores
        guard totalScores.indices.contains(candidateSeat) else { return nil }

        let candidateScore = totalScores[candidateSeat]
        let opponentsTotal = totalScores.reduce(0, +) - candidateScore
        let opponentsAverage = Double(opponentsTotal) / Double(max(1, playerCount - 1))
        let maxScore = totalScores.max() ?? candidateScore
        let winnersCount = max(1, totalScores.filter { $0 == maxScore }.count)
        let winShare = candidateScore == maxScore ? 1.0 / Double(winnersCount) : 0.0

        return CandidateSeatMetrics(
            winShare: winShare,
            scoreDiff: Double(candidateScore) - opponentsAverage,
            underbidLoss: doubleMetricValue(gameOutcome.underbidLosses, at: candidateSeat),
            trumpDensityUnderbidLoss: doubleMetricValue(
                gameOutcome.trumpDensityUnderbidLosses,
                at: candidateSeat
            ),
            noTrumpControlUnderbidLoss: doubleMetricValue(
                gameOutcome.noTrumpControlUnderbidLosses,
                at: candidateSeat
            ),
            premiumAssistLoss: doubleMetricValue(gameOutcome.premiumAssistLosses, at: candidateSeat),
            premiumPenaltyTargetLoss: doubleMetricValue(
                gameOutcome.premiumPenaltyTargetLosses,
                at: candidateSeat
            )
        )
    }

    /// Оценка кандидата по явному списку сидов (контекст). Единый путь через evaluateCandidate.
    static func evaluateCandidateTuning(
        candidateTuning: BotTuning,
        opponentTuning: BotTuning,
        context: FitnessEvaluationContext,
        coverage: DecisionCoverage? = nil
    ) -> FitnessBreakdown {
        let config = EvolutionExecutionConfig(
            playerCount: context.playerCount,
            roundsPerGame: context.roundsPerGame,
            cardsPerRoundRange: context.cardsPerRoundRange,
            useFullMatchRules: context.useFullMatchRules,
            rotateCandidateAcrossSeats: context.rotateCandidateAcrossSeats,
            fitnessScoring: context.fitnessScoring
        )
        let result = evaluateCandidate(
            candidateTuning: candidateTuning,
            opponentTuning: opponentTuning,
            config: config,
            baseSeeds: context.evaluationSeeds,
            generationIndex: 0,
            candidateIndex: 0, coverage: coverage
        )
        return result.fitnessBreakdown
    }

    /// Чистая единица работы: оценка одного кандидата по заданным сидам без общего mutable state.
    /// Вход: tuning кандидата, индекс поколения, индекс кандидата, base seeds, неизменяемый config.
    /// Выход: CandidateEvaluationResult (fitness + aggregated metrics + summary). Сиды выводятся детерминированно из (generationIndex, candidateIndex, gameIndex, seatRotationIndex).
    static func evaluateCandidate(
        candidateTuning: BotTuning,
        opponentTuning: BotTuning,
        config: EvolutionExecutionConfig,
        baseSeeds: [UInt64],
        generationIndex: Int,
        candidateIndex _: Int,
        coverage: DecisionCoverage? = nil
    ) -> CandidateEvaluationResult {
        guard !baseSeeds.isEmpty else {
            let emptySnapshot = SimulationMetricsSnapshot.empty(playerCount: config.playerCount)
            return CandidateEvaluationResult(
                fitnessBreakdown: .zero,
                aggregatedMetrics: emptySnapshot.toOutcome(),
                candidateSummary: CandidateSummary(gamesCount: 0, seatRotationsCount: 0)
            )
        }

        let candidateSeats = candidateSeatIndices(
            playerCount: config.playerCount,
            rotateCandidateAcrossSeats: config.rotateCandidateAcrossSeats
        )
        let started = ProcessInfo.processInfo.systemUptime
        var accumulator = FitnessAccumulator()
        var mergedSnapshot: SimulationMetricsSnapshot?

        for (gameIndex, baseSeed) in baseSeeds.enumerated() {
            for candidateSeat in candidateSeats {
                coverage?.candidateSeat = candidateSeat
                let derivedSeed = BotSelfPlayEvolutionEngine.deriveEvaluationSeed(
                    baseSeed: baseSeed,
                    generationIndex: generationIndex,
                    gameIndex: gameIndex
                )
                // Full-match self-play is a long-running CLI workload. Drain autoreleased
                // temporaries after each simulation so canonical benchmark runs do not
                // accumulate per-game objects until the whole candidate finishes.
                let run: SimulatedGameRun = autoreleasepool {
                    var tuningsBySeat = Array(repeating: opponentTuning, count: config.playerCount)
                    tuningsBySeat[candidateSeat] = candidateTuning
                    return simulateGame(
                        tuningsBySeat: tuningsBySeat,
                        rounds: config.roundsPerGame,
                        cardsPerRoundRange: config.cardsPerRoundRange,
                        seed: derivedSeed,
                        useFullMatchRules: config.useFullMatchRules, coverage: coverage
                    )
                }

                if let existing = mergedSnapshot {
                    mergedSnapshot = existing.merged(with: run.metricsSnapshot)
                } else {
                    mergedSnapshot = run.metricsSnapshot
                }

                guard let metrics = candidateSeatMetrics(
                    from: run.outcome,
                    candidateSeat: candidateSeat,
                    playerCount: config.playerCount
                ) else {
                    continue
                }
                accumulator.append(metrics, snapshot: run.metricsSnapshot, seat: candidateSeat)
            }
        }

        let fitnessBreakdown = accumulator.makeBreakdown(fitnessScoring: config.fitnessScoring)
        let aggregatedMetrics = mergedSnapshot.map { $0.toOutcome() } ?? SimulationMetricsSnapshot.empty(playerCount: config.playerCount).toOutcome()
        let summary = CandidateSummary(gamesCount: baseSeeds.count, seatRotationsCount: candidateSeats.count)

        return CandidateEvaluationResult(
            elapsedSeconds: ProcessInfo.processInfo.systemUptime - started,
            fitnessBreakdown: fitnessBreakdown,
            aggregatedMetrics: aggregatedMetrics,
            candidateSummary: summary
        )
    }

}
