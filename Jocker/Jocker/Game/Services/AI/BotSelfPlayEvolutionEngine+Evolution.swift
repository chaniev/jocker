//
//  BotSelfPlayEvolutionEngine+Evolution.swift
//  Jocker
//
//  Created by Codex on 04.03.2026.
//

import Foundation

extension BotSelfPlayEvolutionEngine {
    private final class BlockingResultBox<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: T?

        func store(_ newValue: T) {
            lock.lock()
            value = newValue
            lock.unlock()
        }

        func load() -> T {
            lock.lock()
            defer { lock.unlock() }
            return value!
        }
    }

    /// Запускает эволюционный поиск параметров бота на серии self-play матчей (синхронная обёртка).
    static func evolveViaSelfPlay(
        baseTuning: BotTuning,
        config: SelfPlayEvolutionConfig = SelfPlayEvolutionConfig(),
        seed: UInt64 = 0x5EED,
        progress: ((SelfPlayEvolutionProgress) -> Void)? = nil
    ) -> SelfPlayEvolutionResult {
        if config.runMode == .baselineOnly {
            return evaluateBaseline(
                baseTuning: baseTuning,
                config: config,
                seed: seed,
                progress: progress
            )
        }
        return runBlocking {
            await evolveViaSelfPlayAsync(
                baseTuning: baseTuning,
                config: config,
                seed: seed,
                progress: progress
            )
        }
    }

    /// Асинхронная граница: эволюция с structured concurrency (withTaskGroup), merge по candidateIndex.
    static func evolveViaSelfPlayAsync(
        baseTuning: BotTuning,
        config: SelfPlayEvolutionConfig = SelfPlayEvolutionConfig(),
        seed: UInt64 = 0x5EED,
        progress: ((SelfPlayEvolutionProgress) -> Void)? = nil
    ) async -> SelfPlayEvolutionResult {
        if config.runMode == .baselineOnly {
            return evaluateBaseline(
                baseTuning: baseTuning,
                config: config,
                seed: seed,
                progress: progress
            )
        }

        let playerCount = min(4, max(3, config.playerCount))
        let cardsRange = normalizedCardsPerRoundRange(
            from: config.cardsPerRoundRange,
            playerCount: playerCount
        )
        let populationSize = max(config.populationSize, config.eliteCount)
        let eliteCount = min(max(1, config.eliteCount), populationSize)
        let selectionPoolSize = min(
            populationSize,
            max(2, Int((Double(populationSize) * config.selectionPoolRatio).rounded(.up)))
        )
        let fitnessScoring = FitnessScoringConfig(config: config)

        var rng = SelfPlayRandomGenerator(seed: seed ^ 0xD1B5_4A32_D192_ED03)
        var dealGenerator = SelfPlayRandomGenerator(seed: seed)
        let baseSeeds = makeEvaluationSeeds(
            count: config.gamesPerCandidate,
            using: &dealGenerator
        )
        let executionConfig = EvolutionExecutionConfig(
            playerCount: playerCount,
            roundsPerGame: config.roundsPerGame,
            cardsPerRoundRange: cardsRange,
            useFullMatchRules: config.useFullMatchRules,
            rotateCandidateAcrossSeats: config.rotateCandidateAcrossSeats,
            fitnessScoring: fitnessScoring
        )

        var population: [EvolutionGenome] = [.identity]
        while population.count < populationSize {
            let seededGenome = applyingEvolutionScopeMask(
                randomGenome(
                    around: .identity,
                    magnitude: max(config.mutationMagnitude, 0.08),
                    using: &rng
                ),
                config: config
            )
            population.append(seededGenome)
        }

        let runStartedAt = Date()
        let totalWorkUnits = 1 + config.generationCount * populationSize
        var completedWorkUnits = 0

        func notifyProgress(
            stage: SelfPlayEvolutionProgress.Stage,
            generationIndex: Int? = nil,
            candidateIndex: Int? = nil,
            evaluatedCandidatesInGeneration: Int? = nil,
            currentFitness: Double? = nil,
            generationBestFitness: Double? = nil,
            overallBestFitness: Double? = nil,
            averageDistanceToElite: Double? = nil,
            averagePairwiseDistance: Double? = nil,
            uniqueGenomeRatio: Double? = nil,
            generationsWithoutImprovement: Int? = nil,
            isStagnating: Bool? = nil
        ) {
            guard let progress else { return }
            let elapsed = Date().timeIntervalSince(runStartedAt)
            let estimatedRemaining: Double?
            if completedWorkUnits > 0 {
                let averagePerUnit = elapsed / Double(completedWorkUnits)
                let unitsLeft = max(0, totalWorkUnits - completedWorkUnits)
                estimatedRemaining = averagePerUnit * Double(unitsLeft)
            } else {
                estimatedRemaining = nil
            }

            progress(
                SelfPlayEvolutionProgress(
                    stage: stage,
                    generationIndex: generationIndex,
                    candidateIndex: candidateIndex,
                    totalGenerations: config.generationCount,
                    evaluatedCandidatesInGeneration: evaluatedCandidatesInGeneration,
                    populationSize: populationSize,
                    currentFitness: currentFitness,
                    generationBestFitness: generationBestFitness,
                    overallBestFitness: overallBestFitness,
                    averageDistanceToElite: averageDistanceToElite,
                    averagePairwiseDistance: averagePairwiseDistance,
                    uniqueGenomeRatio: uniqueGenomeRatio,
                    generationsWithoutImprovement: generationsWithoutImprovement,
                    isStagnating: isStagnating,
                    completedWorkUnits: completedWorkUnits,
                    totalWorkUnits: totalWorkUnits,
                    elapsedSeconds: elapsed,
                    estimatedRemainingSeconds: estimatedRemaining
                )
            )
        }

        notifyProgress(stage: .started)

        let identityTuning = tuning(byApplying: .identity, to: baseTuning)
        let baselineResult = evaluateCandidate(
            candidateTuning: identityTuning,
            opponentTuning: baseTuning,
            config: executionConfig,
            baseSeeds: baseSeeds,
            generationIndex: 0,
            candidateIndex: 0
        )
        var baselineBreakdown = baselineResult.fitnessBreakdown
        completedWorkUnits += 1
        notifyProgress(
            stage: .baselineCompleted,
            currentFitness: baselineBreakdown.finalFitness,
            generationBestFitness: baselineBreakdown.finalFitness,
            overallBestFitness: baselineBreakdown.finalFitness
        )

        var simulatedGames = baselineResult.candidateSummary.evaluationsCount
        var evaluationSeconds = [baselineResult.elapsedSeconds]
        var effectiveBiddingValues: [[String: Int]] = []
        var bestGenome = EvolutionGenome.identity
        var bestBreakdown = baselineBreakdown
        var generationBestFitness: [Double] = []
        generationBestFitness.reserveCapacity(config.generations)
        var generationAverageDistanceToElite: [Double] = []
        generationAverageDistanceToElite.reserveCapacity(config.generations)
        var generationAveragePairwiseDistance: [Double] = []
        generationAveragePairwiseDistance.reserveCapacity(config.generations)
        var generationUniqueGenomeRatio: [Double] = []
        generationUniqueGenomeRatio.reserveCapacity(config.generations)
        var generationGenerationsWithoutImprovement: [Int] = []
        generationGenerationsWithoutImprovement.reserveCapacity(config.generations)
        var completedGenerations = 0
        var stoppedEarly = false
        var lastMeaningfulImprovementGeneration = 0
        var lastMeaningfulStagnationImprovementGeneration = 0
        var isStagnating = false

        let maxParallel = config.maxParallelEvaluations.resolved()

        for generation in 0..<config.generations {
            notifyProgress(
                stage: .generationStarted,
                generationIndex: generation,
                overallBestFitness: bestBreakdown.finalFitness
            )

            let tunings = population.map { tuning(byApplying: $0, to: baseTuning) }
            effectiveBiddingValues.append([
                "expectedRankWeight": Set(tunings.map(\.bidding.expectedRankWeight)).count,
                "expectedTrumpBaseBonus": Set(tunings.map(\.bidding.expectedTrumpBaseBonus)).count,
                "expectedHighRankBonus": Set(tunings.map(\.bidding.expectedHighRankBonus)).count
            ])
            var cache: [BotTuning: CandidateEvaluationResult] = generation == 0 ? [identityTuning: baselineResult] : [:]
            var seen = Set(cache.keys)
            let pending = (tunings + [identityTuning]).filter { seen.insert($0).inserted }
            let evaluated = await evaluateGeneration(pending, opponent: baseTuning, config: executionConfig,
                                                     seeds: baseSeeds, generation: generation, workers: maxParallel)
            for (candidate, result) in evaluated {
                cache[candidate] = result
                simulatedGames += result.candidateSummary.evaluationsCount
                evaluationSeconds.append(result.elapsedSeconds)
            }
            // The incumbent occupies the first seat in every generation's population.
            baselineBreakdown = cache[identityTuning]!.fitnessBreakdown
            bestBreakdown = cache[tunings[0]]!.fitnessBreakdown
            var scoredPopulation: [ScoredGenome] = []
            var bestSoFar = bestBreakdown.finalFitness
            for (index, genome) in population.enumerated() {
                let result = cache[tunings[index]]!
                scoredPopulation.append(ScoredGenome(genome: genome, result: result))
                completedWorkUnits += 1
                bestSoFar = max(bestSoFar, result.fitnessBreakdown.finalFitness)
                notifyProgress(stage: .candidateEvaluated, generationIndex: generation, candidateIndex: index,
                               evaluatedCandidatesInGeneration: index + 1, currentFitness: result.fitnessBreakdown.finalFitness,
                               generationBestFitness: bestSoFar, overallBestFitness: bestSoFar)
            }

            scoredPopulation.sort(by: { (lhs: ScoredGenome, rhs: ScoredGenome) -> Bool in
                    let lFinal = lhs.result.fitnessBreakdown.finalFitness
                    let rFinal = rhs.result.fitnessBreakdown.finalFitness
                    if lFinal == rFinal {
                        return isLexicographicallySmaller(
                            lhs.genome.lexicographicKey,
                            than: rhs.genome.lexicographicKey
                        )
                    }
                    return lFinal > rFinal
                })

            guard var generationBest = scoredPopulation.first else { continue }
            if baselineBreakdown.finalFitness > generationBest.result.fitnessBreakdown.finalFitness {
                generationBest = ScoredGenome(genome: .identity, result: cache[identityTuning]!)
            }
            let generationBestBreakdown = generationBest.result.fitnessBreakdown
            generationBestFitness.append(generationBestBreakdown.finalFitness)
            completedGenerations = generation + 1

            let fitnessImprovement = generationBestBreakdown.finalFitness - bestBreakdown.finalFitness
            if generationBestBreakdown.finalFitness > bestBreakdown.finalFitness {
                bestBreakdown = generationBestBreakdown
                bestGenome = generationBest.genome
                if fitnessImprovement > config.earlyStoppingMinImprovement {
                    lastMeaningfulImprovementGeneration = completedGenerations
                }
                if fitnessImprovement > config.minimumMeaningfulImprovement {
                    lastMeaningfulStagnationImprovementGeneration = completedGenerations
                }
            }
            let diversityTelemetry = makeGenerationDiversityTelemetry(
                population: scoredPopulation,
                eliteCount: eliteCount, uniqueTuningCount: Set(tunings).count
            )
            let generationsWithoutImprovement = max(
                0,
                completedGenerations - lastMeaningfulStagnationImprovementGeneration
            )
            isStagnating = config.stagnationWindow > 0 &&
                completedGenerations >= config.stagnationWindow &&
                generationsWithoutImprovement >= config.stagnationWindow
            generationAverageDistanceToElite.append(diversityTelemetry.averageDistanceToElite)
            generationAveragePairwiseDistance.append(diversityTelemetry.averagePairwiseDistance)
            generationUniqueGenomeRatio.append(diversityTelemetry.uniqueGenomeRatio)
            generationGenerationsWithoutImprovement.append(generationsWithoutImprovement)
            notifyProgress(
                stage: .generationCompleted,
                generationIndex: generation,
                generationBestFitness: generationBestBreakdown.finalFitness,
                overallBestFitness: bestBreakdown.finalFitness,
                averageDistanceToElite: diversityTelemetry.averageDistanceToElite,
                averagePairwiseDistance: diversityTelemetry.averagePairwiseDistance,
                uniqueGenomeRatio: diversityTelemetry.uniqueGenomeRatio,
                generationsWithoutImprovement: generationsWithoutImprovement,
                isStagnating: isStagnating
            )

            let shouldEarlyStop = config.earlyStoppingPatience > 0 &&
                completedGenerations >= config.earlyStoppingWarmupGenerations &&
                (completedGenerations - lastMeaningfulImprovementGeneration) >= config.earlyStoppingPatience
            if shouldEarlyStop {
                stoppedEarly = generation + 1 < config.generations
                break
            }

            guard generation + 1 < config.generations else { continue }

            var nextPopulation: [EvolutionGenome] = scoredPopulation
                .prefix(eliteCount)
                .map { $0.genome }

            nextPopulation[0] = bestGenome
            while nextPopulation.count < populationSize {
                let firstParent = scoredPopulation[
                    Int.random(in: 0..<selectionPoolSize, using: &rng)
                ].genome
                let secondParent = scoredPopulation[
                    Int.random(in: 0..<selectionPoolSize, using: &rng)
                ].genome

                let crossoverChild = crossover(firstParent, secondParent, using: &rng)
                let mutatedChild = mutateGenome(
                    crossoverChild,
                    chance: config.mutationChance,
                    magnitude: config.mutationMagnitude,
                    using: &rng
                )
                nextPopulation.append(
                    applyingEvolutionScopeMask(
                        mutatedChild,
                        config: config
                    )
                )
            }

            population = nextPopulation
        }

        let bestTuning = tuning(byApplying: bestGenome, to: baseTuning)
        notifyProgress(
            stage: .finished,
            overallBestFitness: bestBreakdown.finalFitness
        )
        let finalAverageDistanceToElite = generationAverageDistanceToElite.last ?? 0.0
        let finalAveragePairwiseDistance = generationAveragePairwiseDistance.last ?? 0.0
        let finalUniqueGenomeRatio = generationUniqueGenomeRatio.last ?? 1.0
        let finalGenerationsWithoutImprovement = generationGenerationsWithoutImprovement.last ?? 0
        return SelfPlayEvolutionResult(
            runMode: config.runMode,
            bestTuning: bestTuning,
            baselineFitness: baselineBreakdown.finalFitness,
            bestFitness: bestBreakdown.finalFitness,
            baselineLegacyFitness: baselineBreakdown.legacyFitness,
            bestLegacyFitness: bestBreakdown.legacyFitness,
            baselinePrimaryFitness: baselineBreakdown.primaryFitness,
            bestPrimaryFitness: bestBreakdown.primaryFitness,
            baselineGuardrailPenalty: baselineBreakdown.guardrailPenalty,
            bestGuardrailPenalty: bestBreakdown.guardrailPenalty,
            baselineFinalFitness: baselineBreakdown.finalFitness,
            bestFinalFitness: bestBreakdown.finalFitness,
            generationBestFitness: generationBestFitness,
            completedGenerations: completedGenerations,
            stoppedEarly: stoppedEarly,
            baselineWinRate: baselineBreakdown.winRate,
            bestWinRate: bestBreakdown.winRate,
            baselineAverageScoreDiff: baselineBreakdown.averageScoreDiff,
            bestAverageScoreDiff: bestBreakdown.averageScoreDiff,
            baselineAverageUnderbidLoss: baselineBreakdown.averageUnderbidLoss,
            bestAverageUnderbidLoss: bestBreakdown.averageUnderbidLoss,
            baselineAverageTrumpDensityUnderbidLoss: baselineBreakdown.averageTrumpDensityUnderbidLoss,
            bestAverageTrumpDensityUnderbidLoss: bestBreakdown.averageTrumpDensityUnderbidLoss,
            baselineAverageNoTrumpControlUnderbidLoss: baselineBreakdown.averageNoTrumpControlUnderbidLoss,
            bestAverageNoTrumpControlUnderbidLoss: bestBreakdown.averageNoTrumpControlUnderbidLoss,
            baselineAveragePremiumAssistLoss: baselineBreakdown.averagePremiumAssistLoss,
            bestAveragePremiumAssistLoss: bestBreakdown.averagePremiumAssistLoss,
            baselineAveragePremiumPenaltyTargetLoss: baselineBreakdown.averagePremiumPenaltyTargetLoss,
            bestAveragePremiumPenaltyTargetLoss: bestBreakdown.averagePremiumPenaltyTargetLoss,
            baselinePremiumCaptureRate: baselineBreakdown.premiumCaptureRate,
            bestPremiumCaptureRate: bestBreakdown.premiumCaptureRate,
            baselineBlindSuccessRate: baselineBreakdown.blindSuccessRate,
            bestBlindSuccessRate: bestBreakdown.blindSuccessRate,
            baselineJokerWishWinRate: baselineBreakdown.jokerWishWinRate,
            bestJokerWishWinRate: bestBreakdown.jokerWishWinRate,
            baselineEarlyJokerSpendRate: baselineBreakdown.earlyJokerSpendRate,
            bestEarlyJokerSpendRate: bestBreakdown.earlyJokerSpendRate,
            baselinePenaltyTargetRate: baselineBreakdown.penaltyTargetRate,
            bestPenaltyTargetRate: bestBreakdown.penaltyTargetRate,
            baselineBidAccuracyRate: baselineBreakdown.bidAccuracyRate,
            bestBidAccuracyRate: bestBreakdown.bidAccuracyRate,
            baselineOverbidRate: baselineBreakdown.overbidRate,
            bestOverbidRate: bestBreakdown.overbidRate,
            baselineBlindBidRateBlock4: baselineBreakdown.blindBidRateBlock4,
            bestBlindBidRateBlock4: bestBreakdown.blindBidRateBlock4,
            baselineAverageBlindBidSize: baselineBreakdown.averageBlindBidSize,
            bestAverageBlindBidSize: bestBreakdown.averageBlindBidSize,
            baselineBlindBidWhenBehindRate: baselineBreakdown.blindBidWhenBehindRate,
            bestBlindBidWhenBehindRate: bestBreakdown.blindBidWhenBehindRate,
            baselineBlindBidWhenLeadingRate: baselineBreakdown.blindBidWhenLeadingRate,
            bestBlindBidWhenLeadingRate: bestBreakdown.blindBidWhenLeadingRate,
            baselineEarlyLeadWishJokerRate: baselineBreakdown.earlyLeadWishJokerRate,
            bestEarlyLeadWishJokerRate: bestBreakdown.earlyLeadWishJokerRate,
            baselineLeftNeighborPremiumAssistRate: baselineBreakdown.leftNeighborPremiumAssistRate,
            bestLeftNeighborPremiumAssistRate: bestBreakdown.leftNeighborPremiumAssistRate,
            generationAverageDistanceToElite: generationAverageDistanceToElite,
            generationAveragePairwiseDistance: generationAveragePairwiseDistance,
            generationUniqueGenomeRatio: generationUniqueGenomeRatio,
            generationGenerationsWithoutImprovement: generationGenerationsWithoutImprovement,
            finalAverageDistanceToElite: finalAverageDistanceToElite,
            finalAveragePairwiseDistance: finalAveragePairwiseDistance,
            finalUniqueGenomeRatio: finalUniqueGenomeRatio,
            finalGenerationsWithoutImprovement: finalGenerationsWithoutImprovement,
            lastMeaningfulImprovementGeneration: lastMeaningfulStagnationImprovementGeneration,
            isStagnating: isStagnating,
            baselineEvents: baselineBreakdown.events, bestEvents: bestBreakdown.events,
            baselineContributions: baselineBreakdown.contributions, bestContributions: bestBreakdown.contributions,
            simulatedGames: simulatedGames,
            effectiveBiddingValues: effectiveBiddingValues,
            evaluationSeconds: evaluationSeconds
        )
    }

    private static func evaluateBaseline(
        baseTuning: BotTuning,
        config: SelfPlayEvolutionConfig,
        seed: UInt64,
        progress: ((SelfPlayEvolutionProgress) -> Void)?
    ) -> SelfPlayEvolutionResult {
        let playerCount = min(4, max(3, config.playerCount))
        let cardsRange = normalizedCardsPerRoundRange(
            from: config.cardsPerRoundRange,
            playerCount: playerCount
        )
        let fitnessScoring = FitnessScoringConfig(config: config)

        var rng = SelfPlayRandomGenerator(seed: seed)
        let baseSeeds = makeEvaluationSeeds(
            count: config.gamesPerCandidate,
            using: &rng
        )
        let executionConfig = EvolutionExecutionConfig(
            playerCount: playerCount,
            roundsPerGame: config.roundsPerGame,
            cardsPerRoundRange: cardsRange,
            useFullMatchRules: config.useFullMatchRules,
            rotateCandidateAcrossSeats: config.rotateCandidateAcrossSeats,
            fitnessScoring: fitnessScoring
        )

        let runStartedAt = Date()
        let totalWorkUnits = 1
        var completedWorkUnits = 0

        func notifyProgress(
            stage: SelfPlayEvolutionProgress.Stage,
            currentFitness: Double? = nil,
            overallBestFitness: Double? = nil
        ) {
            guard let progress else { return }
            let elapsed = Date().timeIntervalSince(runStartedAt)
            let estimatedRemaining: Double?
            if completedWorkUnits > 0 {
                let averagePerUnit = elapsed / Double(completedWorkUnits)
                let unitsLeft = max(0, totalWorkUnits - completedWorkUnits)
                estimatedRemaining = averagePerUnit * Double(unitsLeft)
            } else {
                estimatedRemaining = nil
            }

            progress(
                SelfPlayEvolutionProgress(
                    stage: stage,
                    generationIndex: nil,
                    candidateIndex: nil,
                    totalGenerations: 0,
                    evaluatedCandidatesInGeneration: nil,
                    populationSize: 0,
                    currentFitness: currentFitness,
                    generationBestFitness: nil,
                    overallBestFitness: overallBestFitness,
                    averageDistanceToElite: nil,
                    averagePairwiseDistance: nil,
                    uniqueGenomeRatio: nil,
                    generationsWithoutImprovement: nil,
                    isStagnating: nil,
                    completedWorkUnits: completedWorkUnits,
                    totalWorkUnits: totalWorkUnits,
                    elapsedSeconds: elapsed,
                    estimatedRemainingSeconds: estimatedRemaining
                )
            )
        }

        notifyProgress(stage: .started)
        let identityTuning = tuning(byApplying: .identity, to: baseTuning)
        let baselineResult = evaluateCandidate(
            candidateTuning: identityTuning,
            opponentTuning: baseTuning,
            config: executionConfig,
            baseSeeds: baseSeeds,
            generationIndex: 0,
            candidateIndex: 0
        )
        let baselineBreakdown = baselineResult.fitnessBreakdown
        completedWorkUnits = 1
        notifyProgress(
            stage: .baselineCompleted,
            currentFitness: baselineBreakdown.finalFitness,
            overallBestFitness: baselineBreakdown.finalFitness
        )
        notifyProgress(
            stage: .finished,
            overallBestFitness: baselineBreakdown.finalFitness
        )

        return SelfPlayEvolutionResult(
            runMode: config.runMode,
            bestTuning: baseTuning,
            baselineFitness: baselineBreakdown.finalFitness,
            bestFitness: baselineBreakdown.finalFitness,
            baselineLegacyFitness: baselineBreakdown.legacyFitness,
            bestLegacyFitness: baselineBreakdown.legacyFitness,
            baselinePrimaryFitness: baselineBreakdown.primaryFitness,
            bestPrimaryFitness: baselineBreakdown.primaryFitness,
            baselineGuardrailPenalty: baselineBreakdown.guardrailPenalty,
            bestGuardrailPenalty: baselineBreakdown.guardrailPenalty,
            baselineFinalFitness: baselineBreakdown.finalFitness,
            bestFinalFitness: baselineBreakdown.finalFitness,
            generationBestFitness: [],
            completedGenerations: 0,
            stoppedEarly: false,
            baselineWinRate: baselineBreakdown.winRate,
            bestWinRate: baselineBreakdown.winRate,
            baselineAverageScoreDiff: baselineBreakdown.averageScoreDiff,
            bestAverageScoreDiff: baselineBreakdown.averageScoreDiff,
            baselineAverageUnderbidLoss: baselineBreakdown.averageUnderbidLoss,
            bestAverageUnderbidLoss: baselineBreakdown.averageUnderbidLoss,
            baselineAverageTrumpDensityUnderbidLoss: baselineBreakdown.averageTrumpDensityUnderbidLoss,
            bestAverageTrumpDensityUnderbidLoss: baselineBreakdown.averageTrumpDensityUnderbidLoss,
            baselineAverageNoTrumpControlUnderbidLoss: baselineBreakdown.averageNoTrumpControlUnderbidLoss,
            bestAverageNoTrumpControlUnderbidLoss: baselineBreakdown.averageNoTrumpControlUnderbidLoss,
            baselineAveragePremiumAssistLoss: baselineBreakdown.averagePremiumAssistLoss,
            bestAveragePremiumAssistLoss: baselineBreakdown.averagePremiumAssistLoss,
            baselineAveragePremiumPenaltyTargetLoss: baselineBreakdown.averagePremiumPenaltyTargetLoss,
            bestAveragePremiumPenaltyTargetLoss: baselineBreakdown.averagePremiumPenaltyTargetLoss,
            baselinePremiumCaptureRate: baselineBreakdown.premiumCaptureRate,
            bestPremiumCaptureRate: baselineBreakdown.premiumCaptureRate,
            baselineBlindSuccessRate: baselineBreakdown.blindSuccessRate,
            bestBlindSuccessRate: baselineBreakdown.blindSuccessRate,
            baselineJokerWishWinRate: baselineBreakdown.jokerWishWinRate,
            bestJokerWishWinRate: baselineBreakdown.jokerWishWinRate,
            baselineEarlyJokerSpendRate: baselineBreakdown.earlyJokerSpendRate,
            bestEarlyJokerSpendRate: baselineBreakdown.earlyJokerSpendRate,
            baselinePenaltyTargetRate: baselineBreakdown.penaltyTargetRate,
            bestPenaltyTargetRate: baselineBreakdown.penaltyTargetRate,
            baselineBidAccuracyRate: baselineBreakdown.bidAccuracyRate,
            bestBidAccuracyRate: baselineBreakdown.bidAccuracyRate,
            baselineOverbidRate: baselineBreakdown.overbidRate,
            bestOverbidRate: baselineBreakdown.overbidRate,
            baselineBlindBidRateBlock4: baselineBreakdown.blindBidRateBlock4,
            bestBlindBidRateBlock4: baselineBreakdown.blindBidRateBlock4,
            baselineAverageBlindBidSize: baselineBreakdown.averageBlindBidSize,
            bestAverageBlindBidSize: baselineBreakdown.averageBlindBidSize,
            baselineBlindBidWhenBehindRate: baselineBreakdown.blindBidWhenBehindRate,
            bestBlindBidWhenBehindRate: baselineBreakdown.blindBidWhenBehindRate,
            baselineBlindBidWhenLeadingRate: baselineBreakdown.blindBidWhenLeadingRate,
            bestBlindBidWhenLeadingRate: baselineBreakdown.blindBidWhenLeadingRate,
            baselineEarlyLeadWishJokerRate: baselineBreakdown.earlyLeadWishJokerRate,
            bestEarlyLeadWishJokerRate: baselineBreakdown.earlyLeadWishJokerRate,
            baselineLeftNeighborPremiumAssistRate: baselineBreakdown.leftNeighborPremiumAssistRate,
            bestLeftNeighborPremiumAssistRate: baselineBreakdown.leftNeighborPremiumAssistRate,
            generationAverageDistanceToElite: [],
            generationAveragePairwiseDistance: [],
            generationUniqueGenomeRatio: [],
            generationGenerationsWithoutImprovement: [],
            finalAverageDistanceToElite: 0.0,
            finalAveragePairwiseDistance: 0.0,
            finalUniqueGenomeRatio: 1.0,
            finalGenerationsWithoutImprovement: 0,
            lastMeaningfulImprovementGeneration: 0,
            isStagnating: false,
            baselineEvents: baselineBreakdown.events, bestEvents: baselineBreakdown.events,
            baselineContributions: baselineBreakdown.contributions, bestContributions: baselineBreakdown.contributions,
            simulatedGames: baselineResult.candidateSummary.evaluationsCount,
            evaluationSeconds: [baselineResult.elapsedSeconds]
        )
    }

    private struct ScoredGenome {
        let genome: EvolutionGenome
        let result: CandidateEvaluationResult
    }

    private struct GenerationDiversityTelemetry {
        let averageDistanceToElite: Double
        let averagePairwiseDistance: Double
        let uniqueGenomeRatio: Double
    }

    private static func makeGenerationDiversityTelemetry(
        population: [ScoredGenome],
        eliteCount: Int, uniqueTuningCount: Int
    ) -> GenerationDiversityTelemetry {
        guard !population.isEmpty else {
            return GenerationDiversityTelemetry(
                averageDistanceToElite: 0.0,
                averagePairwiseDistance: 0.0,
                uniqueGenomeRatio: 1.0
            )
        }

        let genomes = population.map(\.genome)
        let elites = Array(genomes.prefix(max(1, min(eliteCount, genomes.count))))

        let distanceToEliteValues = genomes.map { genome in
            elites.map { elite in genomeDistance(genome, elite) }.min() ?? 0.0
        }
        let averageDistanceToElite = distanceToEliteValues.reduce(0.0, +) / Double(distanceToEliteValues.count)

        var pairwiseDistances: [Double] = []
        if genomes.count > 1 {
            pairwiseDistances.reserveCapacity((genomes.count * (genomes.count - 1)) / 2)
            for lhsIndex in 0..<(genomes.count - 1) {
                for rhsIndex in (lhsIndex + 1)..<genomes.count {
                    pairwiseDistances.append(
                        genomeDistance(genomes[lhsIndex], genomes[rhsIndex])
                    )
                }
            }
        }
        let averagePairwiseDistance = pairwiseDistances.isEmpty
            ? 0.0
            : pairwiseDistances.reduce(0.0, +) / Double(pairwiseDistances.count)

        let uniqueGenomeRatio = Double(uniqueTuningCount) / Double(genomes.count)

        return GenerationDiversityTelemetry(
            averageDistanceToElite: averageDistanceToElite,
            averagePairwiseDistance: averagePairwiseDistance,
            uniqueGenomeRatio: uniqueGenomeRatio
        )
    }

    private static func normalizedCardsPerRoundRange(
        from range: ClosedRange<Int>,
        playerCount: Int
    ) -> ClosedRange<Int> {
        let deckLimit = max(1, Deck().cards.count / max(1, playerCount))
        let lowerCards = min(max(1, range.lowerBound), deckLimit)
        let upperCards = min(max(lowerCards, range.upperBound), deckLimit)
        return lowerCards...upperCards
    }

    private static func makeEvaluationSeeds(
        count: Int,
        using rng: inout SelfPlayRandomGenerator
    ) -> [UInt64] {
        var seeds: [UInt64] = []
        seeds.reserveCapacity(max(0, count))
        for _ in 0..<max(0, count) {
            seeds.append(rng.next())
        }
        return seeds
    }

    static let dealScheduleVersion = 2

    static func deriveEvaluationSeed(
        baseSeed: UInt64,
        generationIndex: Int,
        gameIndex: Int
    ) -> UInt64 {
        let generation = UInt64(truncatingIfNeeded: generationIndex)
        let game = UInt64(truncatingIfNeeded: gameIndex)
        return baseSeed ^ (generation &* 0x9E37_79B9_7F4A_7C15 &+ game &* 0xD1B5_4A32_D192_ED03)
    }

    private static func headToHeadValidationResult(
        from breakdown: FitnessBreakdown
    ) -> SelfPlayHeadToHeadValidationResult {
        return SelfPlayHeadToHeadValidationResult(
            events: breakdown.events, contributions: breakdown.contributions,
            fitness: breakdown.finalFitness,
            legacyFitness: breakdown.legacyFitness,
            primaryFitness: breakdown.primaryFitness,
            guardrailPenalty: breakdown.guardrailPenalty,
            finalFitness: breakdown.finalFitness,
            winRate: breakdown.winRate,
            averageScoreDiff: breakdown.averageScoreDiff,
            averageUnderbidLoss: breakdown.averageUnderbidLoss,
            averageTrumpDensityUnderbidLoss: breakdown.averageTrumpDensityUnderbidLoss,
            averageNoTrumpControlUnderbidLoss: breakdown.averageNoTrumpControlUnderbidLoss,
            averagePremiumAssistLoss: breakdown.averagePremiumAssistLoss,
            averagePremiumPenaltyTargetLoss: breakdown.averagePremiumPenaltyTargetLoss,
            premiumCaptureRate: breakdown.premiumCaptureRate,
            blindSuccessRate: breakdown.blindSuccessRate,
            jokerWishWinRate: breakdown.jokerWishWinRate,
            earlyJokerSpendRate: breakdown.earlyJokerSpendRate,
            penaltyTargetRate: breakdown.penaltyTargetRate,
            bidAccuracyRate: breakdown.bidAccuracyRate,
            overbidRate: breakdown.overbidRate,
            blindBidRateBlock4: breakdown.blindBidRateBlock4,
            averageBlindBidSize: breakdown.averageBlindBidSize,
            blindBidWhenBehindRate: breakdown.blindBidWhenBehindRate,
            blindBidWhenLeadingRate: breakdown.blindBidWhenLeadingRate,
            earlyLeadWishJokerRate: breakdown.earlyLeadWishJokerRate,
            leftNeighborPremiumAssistRate: breakdown.leftNeighborPremiumAssistRate
        )
    }

    private static func evaluateGenome(
        _ genome: EvolutionGenome,
        baseTuning: BotTuning,
        context: FitnessEvaluationContext
    ) -> FitnessBreakdown {
        let candidateTuning = tuning(byApplying: genome, to: baseTuning)
        return evaluateCandidateTuning(
            candidateTuning: candidateTuning,
            opponentTuning: baseTuning,
            context: context
        )
    }

    private static func evaluateGeneration(
        _ tunings: [BotTuning], opponent: BotTuning, config: EvolutionExecutionConfig,
        seeds: [UInt64], generation: Int, workers: Int
    ) async -> [(BotTuning, CandidateEvaluationResult)] {
        func evaluate(_ index: Int) -> CandidateEvaluationResult {
            evaluateCandidate(candidateTuning: tunings[index], opponentTuning: opponent,
                              config: config, baseSeeds: seeds, generationIndex: generation, candidateIndex: index)
        }

        if workers == 1 {
            return tunings.indices.map { (tunings[$0], evaluate($0)) }
        }
        var ordered: [(BotTuning, CandidateEvaluationResult)] = []
        for start in stride(from: 0, to: tunings.count, by: workers) {
            let end = min(start + workers, tunings.count)
            let batch = await withTaskGroup(of: (Int, CandidateEvaluationResult).self) { group in
                for index in start..<end {
                    group.addTask { (index, evaluate(index)) }
                }
                var results: [(Int, CandidateEvaluationResult)] = []
                for await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }
            }
            ordered.append(contentsOf: batch.map { (tunings[$0.0], $0.1) })
        }
        return ordered
    }

    /// Блокирующий запуск async-кода для синхронного API.
    private static func runBlocking<T>(_ body: @escaping () async -> T) -> T {
        let box = BlockingResultBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            let value = await body()
            box.store(value)
            semaphore.signal()
        }
        semaphore.wait()
        return box.load()
    }

    /// Head-to-head оценка фиксированного кандидата против фиксированных оппонентов.
    /// Удобно для CLI A/B-валидации после обучения.
    static func evaluateHeadToHead(
        candidateTuning: BotTuning,
        opponentTuning: BotTuning,
        config: SelfPlayEvolutionConfig = SelfPlayEvolutionConfig(),
        seed: UInt64 = 0x5EED,
        measureDecisionCoverage: Bool = false
    ) -> SelfPlayHeadToHeadValidationResult {
        let playerCount = min(4, max(3, config.playerCount))
        let cardsRange = normalizedCardsPerRoundRange(
            from: config.cardsPerRoundRange,
            playerCount: playerCount
        )
        let fitnessScoring = FitnessScoringConfig(config: config)

        var rng = SelfPlayRandomGenerator(seed: seed)
        let evaluationSeeds = makeEvaluationSeeds(
            count: config.gamesPerCandidate,
            using: &rng
        )
        let evaluationContext = FitnessEvaluationContext(
            playerCount: playerCount,
            roundsPerGame: config.roundsPerGame,
            cardsPerRoundRange: cardsRange,
            evaluationSeeds: evaluationSeeds,
            useFullMatchRules: config.useFullMatchRules,
            rotateCandidateAcrossSeats: config.rotateCandidateAcrossSeats,
            fitnessScoring: fitnessScoring
        )
        let coverage = measureDecisionCoverage ? DecisionCoverage(candidate: candidateTuning, baseline: opponentTuning) : nil
        let breakdown = evaluateCandidateTuning(
            candidateTuning: candidateTuning,
            opponentTuning: opponentTuning,
            context: evaluationContext, coverage: coverage
        )
        var result = headToHeadValidationResult(from: breakdown)
        result.decisionChanges = coverage?.counts ?? [:]
        return result
    }

    private static func isLexicographicallySmaller(
        _ lhs: [Double],
        than rhs: [Double]
    ) -> Bool {
        let comparedCount = min(lhs.count, rhs.count)
        for index in 0..<comparedCount {
            if lhs[index] == rhs[index] {
                continue
            }
            return lhs[index] < rhs[index]
        }
        return lhs.count < rhs.count
    }
}
