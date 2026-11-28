//
//  BotTrainingRunner.swift
//  Jocker
//
//  Created by Codex on 07.03.2026.
//

import Foundation

struct BotTrainingRunner {
    enum EnsembleMethod: String {
        case median
        case mean
    }

    enum TuningScope: String {
        case all
        case turnStrategyOnly = "turnStrategy-only"
        case runtimePolicyOnly = "runtimePolicy-only"
    }

    private static let runtimePolicyStrengthRefinementWindow = 0.03
    private static let runtimePolicyStrengthRefinementStrengths = [0.50, 0.75]
    private static let runtimePolicyScopeRefinementWindow = 0.03
    private static let runtimePolicyPrimarySafetyAlternativeWindow = 0.03
    private static let runtimePolicyPrimarySafetyUnderbidRegressionThreshold = 0.5

    struct Invocation {
        var difficulty: BotDifficulty = .hard
        var seed: UInt64 = 20_260_220
        var seedList: [UInt64] = []
        var ensembleMethod: EnsembleMethod = .median
        var runMode: BotTuning.SelfPlayEvolutionConfig.RunMode = .evolution
        var maxParallelEvaluations: BotTuning.SelfPlayEvolutionConfig.MaxParallelEvaluations = .one
        var populationSize = 12
        var generations = 10
        var gamesPerCandidate = 20
        var roundsPerGame = 8
        var playerCount = 4
        var cardsMin = 2
        var cardsMax = 9
        var eliteCount = 3
        var mutationChance = 0.34
        var mutationMagnitude = 0.16
        var selectionPoolRatio = 0.55
        var tuningScope: TuningScope = .all
        var useFullMatchRules = true
        var rotateCandidateAcrossSeats = true
        var fitnessWinRateWeight = 1.0
        var fitnessScoreDiffWeight = 1.0
        var fitnessUnderbidLossWeight = 0.85
        var fitnessTrumpDensityUnderbidWeight = 0.60
        var fitnessNoTrumpControlUnderbidWeight = 0.70
        var fitnessPremiumAssistWeight = 0.55
        var fitnessPremiumPenaltyTargetWeight = 1.10
        var scoreDiffNormalization = 450.0
        var underbidLossNormalization = 6_000.0
        var trumpDensityUnderbidNormalization = 2_800.0
        var noTrumpControlUnderbidNormalization = 2_200.0
        var premiumAssistNormalization = 1_800.0
        var premiumPenaltyTargetNormalization = 1_600.0
        var guardrailBidAccuracyWeight = 0.0
        var guardrailOverbidWeight = 0.0
        var guardrailBlindSuccessWeight = 0.0
        var guardrailPenaltyTargetWeight = 0.0
        var guardrailEarlyJokerSpendWeight = 0.0
        var guardrailLeftNeighborPremiumAssistWeight = 0.0
        var guardrailJokerWishWinWeight = 0.0
        var guardrailBidAccuracyMinimum = 1.0
        var guardrailOverbidMaximum = 0.0
        var guardrailBlindSuccessMinimum = 1.0
        var guardrailPenaltyTargetMaximum = 0.0
        var guardrailEarlyJokerSpendMaximum = 0.0
        var guardrailLeftNeighborPremiumAssistMaximum = 0.0
        var guardrailJokerWishWinMinimum = 1.0
        var showProgress = true
        var progressCandidateStep = 1
        var earlyStoppingPatience = 0
        var earlyStoppingMinImprovement = 0.0
        var earlyStoppingWarmupGenerations = 0
        var stagnationWindow = 0
        var minimumMeaningfulImprovement = 0.0
        var abValidate = true
        var abValidationSeedList: [UInt64] = [20260226, 20260227]
        var candidateInput: String?
        var candidateOutput: String?
        var selectionOnly = false
        var tuneBlindPhaseOnly = false
        var abValidationHoldoutSeedList: [UInt64] = []
        var abValidationGamesPerCandidate = 0
        var outputCandidateMinimumPrimaryEffectMargin = 0.03

        var cardsPerRoundRange: ClosedRange<Int> {
            cardsMin...max(cardsMin, cardsMax)
        }

        var tuneTurnStrategy: Bool { tuningScope != .runtimePolicyOnly }
        var tuneBidding: Bool { tuningScope == .all }
        var tuneTrumpSelection: Bool { tuningScope == .all }
        var tuneRankingPolicy: Bool = true
        var tuneRolloutPolicy: Bool = true
        var tuneEndgamePolicy: Bool = false
        var tuneOpponentModelingPolicy: Bool = true
        var tuneJokerDeclarationPolicy: Bool = false
        var tunePhasePolicy: Bool = false

        var runSeeds: [UInt64] {
            seedList.isEmpty ? [seed] : seedList
        }

        var abValidationPrimarySeeds: [UInt64] {
            abValidationSeedList
        }

        var resolvedABValidationGamesPerCandidate: Int {
            abValidationGamesPerCandidate > 0
                ? abValidationGamesPerCandidate
                : gamesPerCandidate
        }
    }

    struct CandidateSnapshot: Codable {
        let scheduleVersion: Int
        let commit: String
        let command: [String]
        let training: BotTuning.SelfPlayEvolutionConfig
        let validation: BotTuning.SelfPlayEvolutionConfig
        let evolutionSeeds: [UInt64]
        let selectionSeeds: [UInt64]
        let finalSeeds: [UInt64]
        let candidate: BotTuning
        let opponent: BotTuning

        func validate(finalSeeds: [UInt64]) throws {
            guard self.scheduleVersion == BotSelfPlayEvolutionEngine.dealScheduleVersion else {
                throw RunnerError.message("Unsupported deal schedule version")
            }
            try validateSeedPanels([self.evolutionSeeds, self.selectionSeeds, finalSeeds])
        }
    }

    static func validateSeedPanels(_ panels: [[UInt64]]) throws {
        let seeds = panels.flatMap { $0 }
        guard seeds.count == Set(seeds).count else {
            throw RunnerError.message("Duplicate seed within or across evolution, selection and final panels.")
        }
    }

    private struct SeedRun {
        let seed: UInt64
        let result: BotTuning.SelfPlayEvolutionResult
    }

    private struct ABValidationSeedRun {
        let seed: UInt64
        let bVsA: BotTuning.SelfPlayHeadToHeadValidationResult
        let aVsB: BotTuning.SelfPlayHeadToHeadValidationResult
    }

    struct OutputCandidateOption {
        let label: String
        let runtimeGeneSource: String
        let tuning: BotTuning
        let runtimePolicyStrength: Double
        let runtimePolicyScopeVariant: String
        let runtimePolicyActiveGroupCount: Int

        init(
            label: String,
            runtimeGeneSource: String,
            tuning: BotTuning,
            runtimePolicyStrength: Double = 1.0,
            runtimePolicyScopeVariant: String = "full",
            runtimePolicyActiveGroupCount: Int = 3
        ) {
            self.label = label
            self.runtimeGeneSource = runtimeGeneSource
            self.tuning = tuning
            self.runtimePolicyStrength = runtimePolicyStrength
            self.runtimePolicyScopeVariant = runtimePolicyScopeVariant
            self.runtimePolicyActiveGroupCount = runtimePolicyActiveGroupCount
        }
    }

    struct OutputCandidateSelectionScore {
        let option: OutputCandidateOption
        let primaryFinalFitnessEffectSize: Double
        let primaryWinRateEffectSize: Double
        let primaryScoreDiffEffectSize: Double
        let primaryUnderbidEffectSize: Double
    }

    struct OutputCandidateSelectionDecision {
        let chosen: OutputCandidateSelectionScore
        let preferred: OutputCandidateSelectionScore
        let baseline: OutputCandidateSelectionScore
        let rankedScores: [OutputCandidateSelectionScore]
        let selectionMargin: Double
        let fallbackReason: String
    }

    struct OutputCandidateSelection {
        let strategy: String
        let chosen: OutputCandidateOption
        let preferred: OutputCandidateOption
        let baseline: OutputCandidateOption
        let scores: [OutputCandidateSelectionScore]
        let rankedScores: [OutputCandidateSelectionScore]
        let selectionMargin: Double
        let fallbackReason: String
    }

    enum RunnerError: Error {
        case usageRequested
        case message(String)

        var text: String {
            switch self {
            case .usageRequested:
                return Self.usageHint
            case .message(let message):
                return message
            }
        }

        private static let usageHint = "Use --help to show BotTrainingRunner options."
    }

    static func main(arguments: [String]) -> Int32 {
        do {
            let invocation = try parse(arguments: Array(arguments.dropFirst()))
            try run(invocation: invocation, arguments: arguments)
            return 0
        } catch RunnerError.usageRequested {
            print(usageText)
            return 0
        } catch let error as RunnerError {
            writeToStderr(error.text + "\n")
            return 1
        } catch {
            writeToStderr("Unexpected error: \(error)\n")
            return 1
        }
    }

    static var usageText: String {
        """
        Usage:
          scripts/train_bot_tuning.sh [options]

        Purpose:
          Runs offline BotTuning self-play training and prints a summary plus
          suggested tuned values. Baseline evaluation uses --run-mode baselineOnly.

        Options:
          --difficulty <easy|normal|hard>
          --candidate-input <snapshot.json>   Replay the stored A/B configuration
          --candidate-output <snapshot.json>
          --selection-only <true|false>        Reserve the final panel for later
          --tune-blind-phase-only <true|false>
          --seed <uint64>
          --seed-list <a,b,c>
          --ensemble-method <median|mean>
          --run-mode <evolution|baselineOnly>
          --max-parallel-evaluations <1|2|4|auto>
          --population-size <int>
          --generations <int>
          --games-per-candidate <int>
          --rounds-per-game <int>
          --player-count <int>
          --cards-min <int>
          --cards-max <int>
          --elite-count <int>
          --mutation-chance <double>
          --mutation-magnitude <double>
          --selection-pool-ratio <double>
          --tuning-scope <all|turnStrategy-only|runtimePolicy-only>
          --use-full-match-rules <true|false>
          --rotate-candidate-across-seats <true|false>
          --fitness-win-rate-weight <double>
          --fitness-score-diff-weight <double>
          --fitness-underbid-loss-weight <double>
          --fitness-trump-density-underbid-weight <double>
          --fitness-notrump-control-underbid-weight <double>
          --fitness-premium-assist-weight <double>
          --fitness-premium-penalty-target-weight <double>
          --score-diff-normalization <double>
          --underbid-loss-normalization <double>
          --trump-density-underbid-normalization <double>
          --notrump-control-underbid-normalization <double>
          --premium-assist-normalization <double>
          --premium-penalty-target-normalization <double>
          --guardrail-bid-accuracy-weight <double>
          --guardrail-overbid-weight <double>
          --guardrail-blind-success-weight <double>
          --guardrail-penalty-target-weight <double>
          --guardrail-early-joker-spend-weight <double>
          --guardrail-left-neighbor-premium-assist-weight <double>
          --guardrail-joker-wish-win-weight <double>
          --guardrail-bid-accuracy-minimum <double>
          --guardrail-overbid-maximum <double>
          --guardrail-blind-success-minimum <double>
          --guardrail-penalty-target-maximum <double>
          --guardrail-early-joker-spend-maximum <double>
          --guardrail-left-neighbor-premium-assist-maximum <double>
          --guardrail-joker-wish-win-minimum <double>
          --show-progress <true|false>
          --progress-candidate-step <int>
          --early-stop-patience <int>
          --early-stop-min-improvement <double>
          --early-stop-warmup-generations <int>
          --stagnation-window <int>
          --minimum-meaningful-improvement <double>
          --ab-validate <true|false>
          --ab-validation-seed-list <a,b,c>
          --ab-validation-holdout-seed-list <a,b,c>
          --ab-validation-games-per-candidate <int>
          --output-candidate-minimum-primary-effect-margin <double>
          --tune-ranking-policy <true|false>
          --tune-rollout-policy <true|false>
          --tune-endgame-policy <true|false>
          --tune-opponent-modeling-policy <true|false>
          --tune-joker-declaration-policy <true|false>
          --tune-phase-policy <true|false>
          -h, --help

        Examples:
          scripts/train_bot_tuning.sh
          scripts/train_bot_tuning.sh --run-mode baselineOnly --seed-list 20260220,20260221
          scripts/train_bot_tuning.sh --seed 123456 --generations 4 --games-per-candidate 6
          scripts/train_bot_tuning.sh --seed-list 20260220,20260221,20260222 --ensemble-method median
        """
    }

    private static func run(invocation: Invocation, arguments: [String]) throws {
        if let input = invocation.candidateInput {
            let snapshot = try JSONDecoder().decode(CandidateSnapshot.self, from: Data(contentsOf: URL(fileURLWithPath: input)))
            let seeds = invocation.abValidationHoldoutSeedList.isEmpty ? snapshot.finalSeeds : invocation.abValidationHoldoutSeedList
            guard !seeds.isEmpty else { throw RunnerError.message("Supply --ab-validation-holdout-seed-list for this development snapshot.") }
            try snapshot.validate(finalSeeds: seeds)
            print("abValidationHoldoutSeeds=\(seeds)")
            logABValidationSet(label: "holdout", seeds: seeds, baseTuning: snapshot.opponent,
                               tunedTuning: snapshot.candidate, config: snapshot.validation)
            return
        }
        let baseTuning = BotTuning(difficulty: invocation.difficulty)
        let config = BotTuning.SelfPlayEvolutionConfig(
            runMode: invocation.runMode,
            maxParallelEvaluations: invocation.maxParallelEvaluations,
            populationSize: invocation.populationSize,
            generations: invocation.generations,
            gamesPerCandidate: invocation.gamesPerCandidate,
            roundsPerGame: invocation.roundsPerGame,
            playerCount: invocation.playerCount,
            cardsPerRoundRange: invocation.cardsPerRoundRange,
            eliteCount: invocation.eliteCount,
            mutationChance: invocation.mutationChance,
            mutationMagnitude: invocation.mutationMagnitude,
            selectionPoolRatio: invocation.selectionPoolRatio,
            useFullMatchRules: invocation.useFullMatchRules,
            rotateCandidateAcrossSeats: invocation.rotateCandidateAcrossSeats,
            fitnessWinRateWeight: invocation.fitnessWinRateWeight,
            fitnessScoreDiffWeight: invocation.fitnessScoreDiffWeight,
            fitnessUnderbidLossWeight: invocation.fitnessUnderbidLossWeight,
            fitnessTrumpDensityUnderbidWeight: invocation.fitnessTrumpDensityUnderbidWeight,
            fitnessNoTrumpControlUnderbidWeight: invocation.fitnessNoTrumpControlUnderbidWeight,
            fitnessPremiumAssistWeight: invocation.fitnessPremiumAssistWeight,
            fitnessPremiumPenaltyTargetWeight: invocation.fitnessPremiumPenaltyTargetWeight,
            scoreDiffNormalization: invocation.scoreDiffNormalization,
            underbidLossNormalization: invocation.underbidLossNormalization,
            trumpDensityUnderbidNormalization: invocation.trumpDensityUnderbidNormalization,
            noTrumpControlUnderbidNormalization: invocation.noTrumpControlUnderbidNormalization,
            premiumAssistNormalization: invocation.premiumAssistNormalization,
            premiumPenaltyTargetNormalization: invocation.premiumPenaltyTargetNormalization,
            guardrailBidAccuracyWeight: invocation.guardrailBidAccuracyWeight,
            guardrailOverbidWeight: invocation.guardrailOverbidWeight,
            guardrailBlindSuccessWeight: invocation.guardrailBlindSuccessWeight,
            guardrailPenaltyTargetWeight: invocation.guardrailPenaltyTargetWeight,
            guardrailEarlyJokerSpendWeight: invocation.guardrailEarlyJokerSpendWeight,
            guardrailLeftNeighborPremiumAssistWeight: invocation.guardrailLeftNeighborPremiumAssistWeight,
            guardrailJokerWishWinWeight: invocation.guardrailJokerWishWinWeight,
            guardrailBidAccuracyMinimum: invocation.guardrailBidAccuracyMinimum,
            guardrailOverbidMaximum: invocation.guardrailOverbidMaximum,
            guardrailBlindSuccessMinimum: invocation.guardrailBlindSuccessMinimum,
            guardrailPenaltyTargetMaximum: invocation.guardrailPenaltyTargetMaximum,
            guardrailEarlyJokerSpendMaximum: invocation.guardrailEarlyJokerSpendMaximum,
            guardrailLeftNeighborPremiumAssistMaximum: invocation.guardrailLeftNeighborPremiumAssistMaximum,
            guardrailJokerWishWinMinimum: invocation.guardrailJokerWishWinMinimum,
            earlyStoppingPatience: invocation.earlyStoppingPatience,
            earlyStoppingMinImprovement: invocation.earlyStoppingMinImprovement,
            earlyStoppingWarmupGenerations: invocation.earlyStoppingWarmupGenerations,
            stagnationWindow: invocation.stagnationWindow,
            minimumMeaningfulImprovement: invocation.minimumMeaningfulImprovement,
            tuneTurnStrategy: invocation.tuneTurnStrategy,
            tuneBidding: invocation.tuneBidding,
            tuneTrumpSelection: invocation.tuneTrumpSelection,
            tuneRankingPolicy: invocation.tuneRankingPolicy,
            tuneRolloutPolicy: invocation.tuneRolloutPolicy,
            tuneEndgamePolicy: invocation.tuneEndgamePolicy,
            tuneOpponentModelingPolicy: invocation.tuneOpponentModelingPolicy,
            tuneJokerDeclarationPolicy: invocation.tuneJokerDeclarationPolicy,
            tunePhasePolicy: invocation.tunePhasePolicy,
            tuneBlindPhaseOnly: invocation.tuneBlindPhaseOnly
        )

        let abValidationConfig = BotTuning.SelfPlayEvolutionConfig(
            runMode: .baselineOnly,
            maxParallelEvaluations: .one,
            populationSize: config.populationSize,
            generations: 1,
            gamesPerCandidate: invocation.resolvedABValidationGamesPerCandidate,
            roundsPerGame: config.roundsPerGame,
            playerCount: config.playerCount,
            cardsPerRoundRange: config.cardsPerRoundRange,
            eliteCount: 1,
            mutationChance: 0.0,
            mutationMagnitude: 0.0,
            selectionPoolRatio: 0.5,
            useFullMatchRules: config.useFullMatchRules,
            rotateCandidateAcrossSeats: config.rotateCandidateAcrossSeats,
            fitnessWinRateWeight: config.fitnessWinRateWeight,
            fitnessScoreDiffWeight: config.fitnessScoreDiffWeight,
            fitnessUnderbidLossWeight: config.fitnessUnderbidLossWeight,
            fitnessTrumpDensityUnderbidWeight: config.fitnessTrumpDensityUnderbidWeight,
            fitnessNoTrumpControlUnderbidWeight: config.fitnessNoTrumpControlUnderbidWeight,
            fitnessPremiumAssistWeight: config.fitnessPremiumAssistWeight,
            fitnessPremiumPenaltyTargetWeight: config.fitnessPremiumPenaltyTargetWeight,
            scoreDiffNormalization: config.scoreDiffNormalization,
            underbidLossNormalization: config.underbidLossNormalization,
            trumpDensityUnderbidNormalization: config.trumpDensityUnderbidNormalization,
            noTrumpControlUnderbidNormalization: config.noTrumpControlUnderbidNormalization,
            premiumAssistNormalization: config.premiumAssistNormalization,
            premiumPenaltyTargetNormalization: config.premiumPenaltyTargetNormalization,
            guardrailBidAccuracyWeight: config.guardrailBidAccuracyWeight,
            guardrailOverbidWeight: config.guardrailOverbidWeight,
            guardrailBlindSuccessWeight: config.guardrailBlindSuccessWeight,
            guardrailPenaltyTargetWeight: config.guardrailPenaltyTargetWeight,
            guardrailEarlyJokerSpendWeight: config.guardrailEarlyJokerSpendWeight,
            guardrailLeftNeighborPremiumAssistWeight: config.guardrailLeftNeighborPremiumAssistWeight,
            guardrailJokerWishWinWeight: config.guardrailJokerWishWinWeight,
            guardrailBidAccuracyMinimum: config.guardrailBidAccuracyMinimum,
            guardrailOverbidMaximum: config.guardrailOverbidMaximum,
            guardrailBlindSuccessMinimum: config.guardrailBlindSuccessMinimum,
            guardrailPenaltyTargetMaximum: config.guardrailPenaltyTargetMaximum,
            guardrailEarlyJokerSpendMaximum: config.guardrailEarlyJokerSpendMaximum,
            guardrailLeftNeighborPremiumAssistMaximum: config.guardrailLeftNeighborPremiumAssistMaximum,
            guardrailJokerWishWinMinimum: config.guardrailJokerWishWinMinimum,
            earlyStoppingPatience: 0,
            earlyStoppingMinImprovement: 0.0,
            earlyStoppingWarmupGenerations: 0,
            stagnationWindow: 0,
            minimumMeaningfulImprovement: 0.0,
            tuneTurnStrategy: config.tuneTurnStrategy,
            tuneBidding: config.tuneBidding,
            tuneTrumpSelection: config.tuneTrumpSelection,
            tuneRankingPolicy: config.tuneRankingPolicy,
            tuneRolloutPolicy: config.tuneRolloutPolicy,
            tuneEndgamePolicy: config.tuneEndgamePolicy,
            tuneOpponentModelingPolicy: config.tuneOpponentModelingPolicy,
            tuneJokerDeclarationPolicy: config.tuneJokerDeclarationPolicy,
            tunePhasePolicy: config.tunePhasePolicy
        )

        let evolutionStart = ProcessInfo.processInfo.systemUptime
        let seedRuns = invocation.runSeeds.map { runSeed in
            SeedRun(
                seed: runSeed,
                result: BotTuning.evolveViaSelfPlay(
                    baseTuning: baseTuning,
                    config: config,
                    seed: runSeed,
                    progress: invocation.showProgress
                        ? { event in
                            logProgress(
                                seed: runSeed,
                                event: event,
                                candidateStep: invocation.progressCandidateStep
                            )
                        }
                        : nil
                )
            )
        }

        print("evolutionSeconds=\(fmt(ProcessInfo.processInfo.systemUptime - evolutionStart))")
        for run in seedRuns {
            for (generation, values) in run.result.effectiveBiddingValues.enumerated() {
                for name in values.keys.sorted() {
                    print("seed=\(run.seed) generation=\(generation) unique.\(name)=\(values[name]!)")
                }
            }
            print("evolutionSeed=\(run.seed) simulatedGames=\(run.result.simulatedGames) candidateSeconds=\(run.result.evaluationSeconds.map(fmt))")
        }

        if invocation.showProgress {
            for run in seedRuns where run.result.stoppedEarly {
                print(
                    "[progress] seed=\(run.seed) early-stop " +
                    "generationCount=\(run.result.completedGenerations)/\(config.generationCount) " +
                    "bestFitness=\(fmt(run.result.bestFitness))"
                )
            }
        }

        guard let selectedRun = seedRuns.max(by: { $0.result.bestFitness < $1.result.bestFitness }) else {
            throw RunnerError.message("Failed to run self-play evolution.")
        }

        let outputCandidateSelection = selectOutputCandidate(
            invocation: invocation,
            seedRuns: seedRuns,
            selectedRun: selectedRun,
            baseTuning: baseTuning,
            abValidationConfig: abValidationConfig
        )
        let tunedForOutput = outputCandidateSelection.chosen.tuning

        if invocation.abValidate || invocation.candidateOutput != nil {
            let output = URL(fileURLWithPath: invocation.candidateOutput ??
                ".derivedData/bot-candidates/\(UUID().uuidString).json")
            let snapshot = CandidateSnapshot(scheduleVersion: BotSelfPlayEvolutionEngine.dealScheduleVersion,
                commit: ProcessInfo.processInfo.environment["JOCKER_SOURCE_COMMIT"] ?? "unknown",
                command: arguments, training: config, validation: abValidationConfig,
                evolutionSeeds: invocation.runSeeds, selectionSeeds: invocation.abValidationPrimarySeeds,
                finalSeeds: invocation.abValidationHoldoutSeedList, candidate: tunedForOutput, opponent: baseTuning)
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot).write(to: output, options: .atomic)
            print("candidateSnapshot=\(output.path)")
        }

        printSummary(
            invocation: invocation,
            config: config,
            seedRuns: seedRuns,
            selectedRun: selectedRun,
            baseTuning: baseTuning,
            tunedForOutput: tunedForOutput,
            outputCandidateSelection: outputCandidateSelection,
            abValidationConfig: abValidationConfig
        )
    }

    private static func printSummary(
        invocation: Invocation,
        config: BotTuning.SelfPlayEvolutionConfig,
        seedRuns: [SeedRun],
        selectedRun: SeedRun,
        baseTuning: BotTuning,
        tunedForOutput: BotTuning,
        outputCandidateSelection: OutputCandidateSelection,
        abValidationConfig: BotTuning.SelfPlayEvolutionConfig
    ) {
        let turn = tunedForOutput.turnStrategy
        let bidding = tunedForOutput.bidding
        let trump = tunedForOutput.trumpSelection

        print("=== Bot Self-Play Training ===")
        print("difficulty=\(invocation.difficulty.rawValue)")
        if seedRuns.count == 1 {
            print("seed=\(selectedRun.seed)")
        } else {
            print("seedList=[\(invocation.runSeeds.map(String.init).joined(separator: ", "))]")
            print("ensembleMethod=\(invocation.ensembleMethod.rawValue)")
            print("ensembleRuns=\(seedRuns.count)")
        }
        print("mode=\(selectedRun.result.runMode.rawValue)")
        print("maxParallelEvaluations=\(config.maxParallelEvaluations.resolved())")
        print("useFullMatchRules=\(config.useFullMatchRules)")
        print("rotateCandidateAcrossSeats=\(config.rotateCandidateAcrossSeats)")
        print("tuningScope=\(invocation.tuningScope.rawValue)")
        print(
            "tuningScopeFlags " +
            "turnStrategy=\(config.tuneTurnStrategy) " +
            "bidding=\(config.tuneBidding) " +
            "trumpSelection=\(config.tuneTrumpSelection) " +
            "rankingPolicy=\(config.tuneRankingPolicy) " +
            "rolloutPolicy=\(config.tuneRolloutPolicy) " +
            "endgamePolicy=\(config.tuneEndgamePolicy) " +
            "opponentModelingPolicy=\(config.tuneOpponentModelingPolicy) " +
            "jokerDeclarationPolicy=\(config.tuneJokerDeclarationPolicy) " +
            "phasePolicy=\(config.tunePhasePolicy)"
        )
        print("fitnessWinRateWeight=\(fmt(config.fitnessWinRateWeight))")
        print("fitnessScoreDiffWeight=\(fmt(config.fitnessScoreDiffWeight))")
        print("fitnessUnderbidLossWeight=\(fmt(config.fitnessUnderbidLossWeight))")
        print("fitnessTrumpDensityUnderbidWeight=\(fmt(config.fitnessTrumpDensityUnderbidWeight))")
        print("fitnessNoTrumpControlUnderbidWeight=\(fmt(config.fitnessNoTrumpControlUnderbidWeight))")
        print("fitnessPremiumAssistWeight=\(fmt(config.fitnessPremiumAssistWeight))")
        print("fitnessPremiumPenaltyTargetWeight=\(fmt(config.fitnessPremiumPenaltyTargetWeight))")
        print("scoreDiffNormalization=\(fmt(config.scoreDiffNormalization))")
        print("underbidLossNormalization=\(fmt(config.underbidLossNormalization))")
        print("trumpDensityUnderbidNormalization=\(fmt(config.trumpDensityUnderbidNormalization))")
        print("noTrumpControlUnderbidNormalization=\(fmt(config.noTrumpControlUnderbidNormalization))")
        print("premiumAssistNormalization=\(fmt(config.premiumAssistNormalization))")
        print("premiumPenaltyTargetNormalization=\(fmt(config.premiumPenaltyTargetNormalization))")
        print("guardrailBidAccuracyWeight=\(fmt(config.guardrailBidAccuracyWeight))")
        print("guardrailOverbidWeight=\(fmt(config.guardrailOverbidWeight))")
        print("guardrailBlindSuccessWeight=\(fmt(config.guardrailBlindSuccessWeight))")
        print("guardrailPenaltyTargetWeight=\(fmt(config.guardrailPenaltyTargetWeight))")
        print("guardrailEarlyJokerSpendWeight=\(fmt(config.guardrailEarlyJokerSpendWeight))")
        print("guardrailLeftNeighborPremiumAssistWeight=\(fmt(config.guardrailLeftNeighborPremiumAssistWeight))")
        print("guardrailJokerWishWinWeight=\(fmt(config.guardrailJokerWishWinWeight))")
        print("guardrailBidAccuracyMinimum=\(fmt(config.guardrailBidAccuracyMinimum))")
        print("guardrailOverbidMaximum=\(fmt(config.guardrailOverbidMaximum))")
        print("guardrailBlindSuccessMinimum=\(fmt(config.guardrailBlindSuccessMinimum))")
        print("guardrailPenaltyTargetMaximum=\(fmt(config.guardrailPenaltyTargetMaximum))")
        print("guardrailEarlyJokerSpendMaximum=\(fmt(config.guardrailEarlyJokerSpendMaximum))")
        print("guardrailLeftNeighborPremiumAssistMaximum=\(fmt(config.guardrailLeftNeighborPremiumAssistMaximum))")
        print("guardrailJokerWishWinMinimum=\(fmt(config.guardrailJokerWishWinMinimum))")
        print("showProgress=\(invocation.showProgress)")
        print("progressCandidateStep=\(invocation.progressCandidateStep)")
        print("earlyStopPatience=\(config.earlyStoppingPatience)")
        print("earlyStopMinImprovement=\(fmt(config.earlyStoppingMinImprovement))")
        print("earlyStopWarmupGenerations=\(config.earlyStoppingWarmupGenerations)")
        print("stagnationWindow=\(config.stagnationWindow)")
        print("minimumMeaningfulImprovement=\(fmt(config.minimumMeaningfulImprovement))")
        if seedRuns.count > 1 {
            let perSeedFitness = seedRuns
                .map { "\($0.seed):\(fmt($0.result.bestFitness))" }
                .joined(separator: ", ")
            print("perSeedBestFitness=[\(perSeedFitness)]")
            let perSeedGenerationCounts = seedRuns
                .map { "\($0.seed):\($0.result.completedGenerations)" }
                .joined(separator: ", ")
            print("perSeedGenerationCount=[\(perSeedGenerationCounts)]")
            let perSeedStoppedEarly = seedRuns
                .map { "\($0.seed):\($0.result.stoppedEarly)" }
                .joined(separator: ", ")
            print("perSeedStoppedEarly=[\(perSeedStoppedEarly)]")
            print("ensembleAverageBestFitness=\(fmt(average(seedRuns.map { $0.result.bestFitness })))")
            print("ensembleAverageBestLegacyFitness=\(fmt(average(seedRuns.map { $0.result.bestLegacyFitness })))")
            print("ensembleAverageBestPrimaryFitness=\(fmt(average(seedRuns.map { $0.result.bestPrimaryFitness })))")
            print("ensembleAverageBestGuardrailPenalty=\(fmt(average(seedRuns.map { $0.result.bestGuardrailPenalty })))")
            print("ensembleAverageBestFinalFitness=\(fmt(average(seedRuns.map { $0.result.bestFinalFitness })))")
            print("ensembleAverageBestWinRate=\(fmt(average(seedRuns.map { $0.result.bestWinRate })))")
            print("ensembleAverageBestScoreDiff=\(fmt(average(seedRuns.map { $0.result.bestAverageScoreDiff })))")
            print("ensembleAverageBestUnderbidLoss=\(fmt(average(seedRuns.map { $0.result.bestAverageUnderbidLoss })))")
            print("ensembleAverageBestTrumpDensityUnderbidLoss=\(fmt(average(seedRuns.map { $0.result.bestAverageTrumpDensityUnderbidLoss })))")
            print("ensembleAverageBestNoTrumpControlUnderbidLoss=\(fmt(average(seedRuns.map { $0.result.bestAverageNoTrumpControlUnderbidLoss })))")
            print("ensembleAverageBestPremiumAssistLoss=\(fmt(average(seedRuns.map { $0.result.bestAveragePremiumAssistLoss })))")
            print("ensembleAverageBestPremiumPenaltyTargetLoss=\(fmt(average(seedRuns.map { $0.result.bestAveragePremiumPenaltyTargetLoss })))")
            print("ensembleAverageBestPremiumCaptureRate=\(fmt(average(seedRuns.map { $0.result.bestPremiumCaptureRate })))")
            print("ensembleAverageBestBlindSuccessRate=\(fmt(average(seedRuns.map { $0.result.bestBlindSuccessRate })))")
            print("ensembleAverageBestJokerWishWinRate=\(fmt(average(seedRuns.map { $0.result.bestJokerWishWinRate })))")
            print("ensembleAverageBestEarlyJokerSpendRate=\(fmt(average(seedRuns.map { $0.result.bestEarlyJokerSpendRate })))")
            print("ensembleAverageBestPenaltyTargetRate=\(fmt(average(seedRuns.map { $0.result.bestPenaltyTargetRate })))")
            print("ensembleAverageBestBidAccuracyRate=\(fmt(average(seedRuns.map { $0.result.bestBidAccuracyRate })))")
            print("ensembleAverageBestOverbidRate=\(fmt(average(seedRuns.map { $0.result.bestOverbidRate })))")
            print("ensembleAverageBestBlindBidRateBlock4=\(fmt(average(seedRuns.map { $0.result.bestBlindBidRateBlock4 })))")
            print("ensembleAverageBestAverageBlindBidSize=\(fmt(average(seedRuns.map { $0.result.bestAverageBlindBidSize })))")
            print("ensembleAverageBestBlindBidWhenBehindRate=\(fmt(average(seedRuns.map { $0.result.bestBlindBidWhenBehindRate })))")
            print("ensembleAverageBestBlindBidWhenLeadingRate=\(fmt(average(seedRuns.map { $0.result.bestBlindBidWhenLeadingRate })))")
            print("ensembleAverageBestEarlyLeadWishJokerRate=\(fmt(average(seedRuns.map { $0.result.bestEarlyLeadWishJokerRate })))")
            print("ensembleAverageBestLeftNeighborPremiumAssistRate=\(fmt(average(seedRuns.map { $0.result.bestLeftNeighborPremiumAssistRate })))")
        }
        print("selectedSeed=\(selectedRun.seed)")
        print("baselineFitness=\(fmt(selectedRun.result.baselineFitness))")
        print("bestFitness=\(fmt(selectedRun.result.bestFitness))")
        print("baselineLegacyFitness=\(fmt(selectedRun.result.baselineLegacyFitness))")
        print("bestLegacyFitness=\(fmt(selectedRun.result.bestLegacyFitness))")
        print("baselinePrimaryFitness=\(fmt(selectedRun.result.baselinePrimaryFitness))")
        print("bestPrimaryFitness=\(fmt(selectedRun.result.bestPrimaryFitness))")
        print("baselineGuardrailPenalty=\(fmt(selectedRun.result.baselineGuardrailPenalty))")
        print("bestGuardrailPenalty=\(fmt(selectedRun.result.bestGuardrailPenalty))")
        print("baselineFinalFitness=\(fmt(selectedRun.result.baselineFinalFitness))")
        print("bestFinalFitness=\(fmt(selectedRun.result.bestFinalFitness))")
        print("improvement=\(fmt(selectedRun.result.improvement))")
        print("generationCount=\(selectedRun.result.completedGenerations)")
        print("completedGenerations=\(selectedRun.result.completedGenerations)")
        print("stoppedEarly=\(selectedRun.result.stoppedEarly)")
        print("baselineWinRate=\(fmt(selectedRun.result.baselineWinRate))")
        print("bestWinRate=\(fmt(selectedRun.result.bestWinRate))")
        print("baselineAverageScoreDiff=\(fmt(selectedRun.result.baselineAverageScoreDiff))")
        print("bestAverageScoreDiff=\(fmt(selectedRun.result.bestAverageScoreDiff))")
        print("baselineAverageUnderbidLoss=\(fmt(selectedRun.result.baselineAverageUnderbidLoss))")
        print("bestAverageUnderbidLoss=\(fmt(selectedRun.result.bestAverageUnderbidLoss))")
        print("baselineAverageTrumpDensityUnderbidLoss=\(fmt(selectedRun.result.baselineAverageTrumpDensityUnderbidLoss))")
        print("bestAverageTrumpDensityUnderbidLoss=\(fmt(selectedRun.result.bestAverageTrumpDensityUnderbidLoss))")
        print("baselineAverageNoTrumpControlUnderbidLoss=\(fmt(selectedRun.result.baselineAverageNoTrumpControlUnderbidLoss))")
        print("bestAverageNoTrumpControlUnderbidLoss=\(fmt(selectedRun.result.bestAverageNoTrumpControlUnderbidLoss))")
        print("baselineAveragePremiumAssistLoss=\(fmt(selectedRun.result.baselineAveragePremiumAssistLoss))")
        print("bestAveragePremiumAssistLoss=\(fmt(selectedRun.result.bestAveragePremiumAssistLoss))")
        print("baselineAveragePremiumPenaltyTargetLoss=\(fmt(selectedRun.result.baselineAveragePremiumPenaltyTargetLoss))")
        print("bestAveragePremiumPenaltyTargetLoss=\(fmt(selectedRun.result.bestAveragePremiumPenaltyTargetLoss))")
        print("baselinePremiumCaptureRate=\(fmt(selectedRun.result.baselinePremiumCaptureRate))")
        print("bestPremiumCaptureRate=\(fmt(selectedRun.result.bestPremiumCaptureRate))")
        print("baselineBlindSuccessRate=\(fmt(selectedRun.result.baselineBlindSuccessRate))")
        print("bestBlindSuccessRate=\(fmt(selectedRun.result.bestBlindSuccessRate))")
        print("baselineJokerWishWinRate=\(fmt(selectedRun.result.baselineJokerWishWinRate))")
        print("bestJokerWishWinRate=\(fmt(selectedRun.result.bestJokerWishWinRate))")
        print("baselineEarlyJokerSpendRate=\(fmt(selectedRun.result.baselineEarlyJokerSpendRate))")
        print("bestEarlyJokerSpendRate=\(fmt(selectedRun.result.bestEarlyJokerSpendRate))")
        print("baselinePenaltyTargetRate=\(fmt(selectedRun.result.baselinePenaltyTargetRate))")
        print("bestPenaltyTargetRate=\(fmt(selectedRun.result.bestPenaltyTargetRate))")
        print("baselineBidAccuracyRate=\(fmt(selectedRun.result.baselineBidAccuracyRate))")
        print("bestBidAccuracyRate=\(fmt(selectedRun.result.bestBidAccuracyRate))")
        print("baselineOverbidRate=\(fmt(selectedRun.result.baselineOverbidRate))")
        print("bestOverbidRate=\(fmt(selectedRun.result.bestOverbidRate))")
        print("baselineBlindBidRateBlock4=\(fmt(selectedRun.result.baselineBlindBidRateBlock4))")
        print("bestBlindBidRateBlock4=\(fmt(selectedRun.result.bestBlindBidRateBlock4))")
        print("baselineAverageBlindBidSize=\(fmt(selectedRun.result.baselineAverageBlindBidSize))")
        print("bestAverageBlindBidSize=\(fmt(selectedRun.result.bestAverageBlindBidSize))")
        print("baselineBlindBidWhenBehindRate=\(fmt(selectedRun.result.baselineBlindBidWhenBehindRate))")
        print("bestBlindBidWhenBehindRate=\(fmt(selectedRun.result.bestBlindBidWhenBehindRate))")
        print("baselineBlindBidWhenLeadingRate=\(fmt(selectedRun.result.baselineBlindBidWhenLeadingRate))")
        print("bestBlindBidWhenLeadingRate=\(fmt(selectedRun.result.bestBlindBidWhenLeadingRate))")
        print("baselineEarlyLeadWishJokerRate=\(fmt(selectedRun.result.baselineEarlyLeadWishJokerRate))")
        print("bestEarlyLeadWishJokerRate=\(fmt(selectedRun.result.bestEarlyLeadWishJokerRate))")
        print("baselineLeftNeighborPremiumAssistRate=\(fmt(selectedRun.result.baselineLeftNeighborPremiumAssistRate))")
        print("bestLeftNeighborPremiumAssistRate=\(fmt(selectedRun.result.bestLeftNeighborPremiumAssistRate))")
        print("generationBestFitness=[\(selectedRun.result.generationBestFitness.map(fmt).joined(separator: ", "))]")
        print("finalAverageDistanceToElite=\(fmt(selectedRun.result.finalAverageDistanceToElite))")
        print("finalAveragePairwiseDistance=\(fmt(selectedRun.result.finalAveragePairwiseDistance))")
        print("finalUniqueGenomeRatio=\(fmt(selectedRun.result.finalUniqueGenomeRatio))")
        print("finalGenerationsWithoutImprovement=\(selectedRun.result.finalGenerationsWithoutImprovement)")
        print("lastMeaningfulImprovementGeneration=\(selectedRun.result.lastMeaningfulImprovementGeneration)")
        print("isStagnating=\(selectedRun.result.isStagnating)")
        print(
            "generationAverageDistanceToElite=[\(selectedRun.result.generationAverageDistanceToElite.map(fmt).joined(separator: ", "))]"
        )
        print(
            "generationAveragePairwiseDistance=[\(selectedRun.result.generationAveragePairwiseDistance.map(fmt).joined(separator: ", "))]"
        )
        print(
            "generationUniqueGenomeRatio=[\(selectedRun.result.generationUniqueGenomeRatio.map(fmt).joined(separator: ", "))]"
        )
        print(
            "generationGenerationsWithoutImprovement=[\(selectedRun.result.generationGenerationsWithoutImprovement.map(String.init).joined(separator: ", "))]"
        )
        print("outputCandidateSelectionStrategy=\(outputCandidateSelection.strategy)")
        print("outputCandidateSource=\(outputCandidateSelection.chosen.label)")
        print(
            "outputCandidateRuntimePolicyStrength=" +
            "\(fmt(outputCandidateSelection.chosen.runtimePolicyStrength))"
        )
        print(
            "outputCandidateRuntimePolicyScopeVariant=" +
            "\(outputCandidateSelection.chosen.runtimePolicyScopeVariant)"
        )
        print(
            "outputCandidateRuntimePolicyActiveGroupCount=" +
            "\(outputCandidateSelection.chosen.runtimePolicyActiveGroupCount)"
        )
        print("outputCandidatePreferredSource=\(outputCandidateSelection.preferred.label)")
        print(
            "outputCandidatePreferredRuntimePolicyStrength=" +
            "\(fmt(outputCandidateSelection.preferred.runtimePolicyStrength))"
        )
        print(
            "outputCandidatePreferredRuntimePolicyScopeVariant=" +
            "\(outputCandidateSelection.preferred.runtimePolicyScopeVariant)"
        )
        print(
            "outputCandidatePreferredRuntimePolicyActiveGroupCount=" +
            "\(outputCandidateSelection.preferred.runtimePolicyActiveGroupCount)"
        )
        print("outputCandidatePreferredBaseline=\(outputCandidateSelection.baseline.label)")
        print(
            "outputCandidateBaselineRuntimePolicyStrength=" +
            "\(fmt(outputCandidateSelection.baseline.runtimePolicyStrength))"
        )
        print(
            "outputCandidateBaselineRuntimePolicyScopeVariant=" +
            "\(outputCandidateSelection.baseline.runtimePolicyScopeVariant)"
        )
        print(
            "outputCandidateBaselineRuntimePolicyActiveGroupCount=" +
            "\(outputCandidateSelection.baseline.runtimePolicyActiveGroupCount)"
        )
        print(
            "outputCandidateMinimumPrimaryEffectMargin=" +
            "\(fmt(invocation.outputCandidateMinimumPrimaryEffectMargin))"
        )
        print("outputCandidateSelectionMargin=\(fmt(outputCandidateSelection.selectionMargin))")
        print("outputCandidateFallbackReason=\(outputCandidateSelection.fallbackReason)")
        for (index, rankedScore) in outputCandidateSelection.rankedScores.enumerated() {
            print("outputCandidateRank.\(rankedScore.option.label)=\(index + 1)")
        }
        for score in outputCandidateSelection.scores {
            print(
                "outputCandidateOption.\(score.option.label)." +
                "runtimePolicyStrength=\(fmt(score.option.runtimePolicyStrength))"
            )
            print(
                "outputCandidateOption.\(score.option.label)." +
                "runtimePolicyScopeVariant=\(score.option.runtimePolicyScopeVariant)"
            )
            print(
                "outputCandidateOption.\(score.option.label)." +
                "runtimePolicyActiveGroupCount=\(score.option.runtimePolicyActiveGroupCount)"
            )
            print(
                "outputCandidateOption.\(score.option.label)." +
                "abPrimaryFinalFitnessEffectSize=\(fmt(score.primaryFinalFitnessEffectSize))"
            )
            print(
                "outputCandidateOption.\(score.option.label)." +
                "abPrimaryWinRateEffectSize=\(fmt(score.primaryWinRateEffectSize))"
            )
            print(
                "outputCandidateOption.\(score.option.label)." +
                "abPrimaryScoreDiffEffectSize=\(fmt(score.primaryScoreDiffEffectSize))"
            )
            print(
                "outputCandidateOption.\(score.option.label)." +
                "abPrimaryUnderbidLossEffectSize=\(fmt(score.primaryUnderbidEffectSize))"
            )
        }
        print("")
        print("=== Suggested Tuned Values ===")
        print("turnStrategy.chaseWinProbabilityWeight=\(fmt(turn.chaseWinProbabilityWeight))")
        print("turnStrategy.chaseThreatPenaltyWeight=\(fmt(turn.chaseThreatPenaltyWeight))")
        print("turnStrategy.chaseSpendJokerPenalty=\(fmt(turn.chaseSpendJokerPenalty))")
        print("turnStrategy.dumpAvoidWinWeight=\(fmt(turn.dumpAvoidWinWeight))")
        print("turnStrategy.dumpThreatRewardWeight=\(fmt(turn.dumpThreatRewardWeight))")
        print("turnStrategy.dumpSpendJokerPenalty=\(fmt(turn.dumpSpendJokerPenalty))")
        print("turnStrategy.holdFromDistributionWeight=\(fmt(turn.holdFromDistributionWeight))")
        print("turnStrategy.powerConfidenceWeight=\(fmt(turn.powerConfidenceWeight))")
        print("turnStrategy.futureJokerPower=\(fmt(turn.futureJokerPower))")
        print("turnStrategy.futureTricksScale=\(fmt(turn.futureTricksScale))")
        print("turnStrategy.threatTrumpBonus=\(fmt(turn.threatTrumpBonus))")
        print("turnStrategy.threatHighRankBonus=\(fmt(turn.threatHighRankBonus))")
        print("bidding.expectedJokerPower=\(fmt(bidding.expectedJokerPower))")
        print("bidding.expectedRankWeight=\(fmt(bidding.expectedRankWeight))")
        print("bidding.expectedTrumpBaseBonus=\(fmt(bidding.expectedTrumpBaseBonus))")
        print("bidding.expectedTrumpRankWeight=\(fmt(bidding.expectedTrumpRankWeight))")
        print("bidding.expectedHighRankBonus=\(fmt(bidding.expectedHighRankBonus))")
        print("bidding.expectedLongSuitBonusPerCard=\(fmt(bidding.expectedLongSuitBonusPerCard))")
        print("bidding.expectedTrumpDensityBonus=\(fmt(bidding.expectedTrumpDensityBonus))")
        print("bidding.expectedNoTrumpHighCardBonus=\(fmt(bidding.expectedNoTrumpHighCardBonus))")
        print("bidding.expectedNoTrumpJokerSynergy=\(fmt(bidding.expectedNoTrumpJokerSynergy))")
        print("bidding.blindDesperateBehindThreshold=\(bidding.blindDesperateBehindThreshold)")
        print("bidding.blindCatchUpBehindThreshold=\(bidding.blindCatchUpBehindThreshold)")
        print("bidding.blindSafeLeadThreshold=\(bidding.blindSafeLeadThreshold)")
        print("bidding.blindDesperateTargetShare=\(fmt(bidding.blindDesperateTargetShare))")
        print("bidding.blindCatchUpTargetShare=\(fmt(bidding.blindCatchUpTargetShare))")
        print("bidding.blindCatchUpConservativeTargetShare=\(fmt(bidding.blindCatchUpConservativeTargetShare))")
        print("trumpSelection.cardBasePower=\(fmt(trump.cardBasePower))")
        print("trumpSelection.minimumPowerToDeclareTrump=\(fmt(trump.minimumPowerToDeclareTrump))")
        print("trumpSelection.playerChosenPairBonus=\(fmt(trump.playerChosenPairBonus))")
        print("trumpSelection.lengthBonusPerExtraCard=\(fmt(trump.lengthBonusPerExtraCard))")
        print("trumpSelection.densityBonusWeight=\(fmt(trump.densityBonusWeight))")
        print("trumpSelection.sequenceBonusWeight=\(fmt(trump.sequenceBonusWeight))")
        print("trumpSelection.controlBonusWeight=\(fmt(trump.controlBonusWeight))")
        print("trumpSelection.jokerSynergyBase=\(fmt(trump.jokerSynergyBase))")
        print("trumpSelection.jokerSynergyControlWeight=\(fmt(trump.jokerSynergyControlWeight))")
        print("")
        let baselinePolicy = BotRuntimePolicy.preset(for: invocation.difficulty)
        let tunedPolicy = tunedForOutput.runtimePolicy
        let effectiveRuntimePolicyPatch = BotSelfPlayEvolutionEngine.runtimePolicyPatch(
            from: tunedPolicy,
            relativeTo: baselinePolicy
        )
        print("=== Runtime Policy Genes ===")
        print("runtimeGeneSource=\(outputCandidateSelection.chosen.runtimeGeneSource)")
        logRuntimePolicyPatchMetrics(effectiveRuntimePolicyPatch)
        print("")
        print("=== Runtime Policy Patch (diff vs baseline) ===")
        logRuntimePolicyDiffs(
            baseline: baselinePolicy,
            tuned: tunedPolicy
        )
        print("")
        print("=== Post-Training A/B Validation ===")
        print("abValidate=\(invocation.abValidate)")
        if invocation.abValidate {
            print("abValidationGamesPerCandidate=\(abValidationConfig.gamesPerCandidate)")
            print("abValidationPrimarySeeds=[\(invocation.abValidationPrimarySeeds.map(String.init).joined(separator: ", "))]")
            if invocation.abValidationHoldoutSeedList.isEmpty {
                print("abValidationHoldoutSeeds=[]")
            } else {
                print("abValidationHoldoutSeeds=[\(invocation.abValidationHoldoutSeedList.map(String.init).joined(separator: ", "))]")
            }
            print("")
            logABValidationSet(
                label: "primary",
                seeds: invocation.abValidationPrimarySeeds,
                baseTuning: baseTuning,
                tunedTuning: tunedForOutput,
                config: abValidationConfig
            )
            if !invocation.abValidationHoldoutSeedList.isEmpty {
                logABValidationSet(
                    label: "holdout",
                    seeds: invocation.abValidationHoldoutSeedList,
                    baseTuning: baseTuning,
                    tunedTuning: tunedForOutput,
                    config: abValidationConfig
                )
            }
        }
    }

    private static func parse(arguments: [String]) throws -> Invocation {
        var invocation = Invocation()
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "-h", "--help":
                throw RunnerError.usageRequested
            case "--difficulty":
                invocation.difficulty = try parseDifficulty(
                    try value(after: argument, in: arguments, at: &index)
                )
            case "--seed":
                invocation.seed = try parseUInt64(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--seed-list":
                invocation.seedList = try parseSeedList(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--ensemble-method":
                invocation.ensembleMethod = try parseEnum(
                    EnsembleMethod.self,
                    value: try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--run-mode":
                invocation.runMode = try parseEnum(
                    BotTuning.SelfPlayEvolutionConfig.RunMode.self,
                    value: try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--max-parallel-evaluations":
                invocation.maxParallelEvaluations = try parseMaxParallelEvaluations(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--population-size":
                invocation.populationSize = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 2
                )
            case "--generations":
                invocation.generations = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--games-per-candidate":
                invocation.gamesPerCandidate = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--rounds-per-game":
                invocation.roundsPerGame = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--player-count":
                invocation.playerCount = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 3
                )
            case "--cards-min":
                invocation.cardsMin = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--cards-max":
                invocation.cardsMax = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--elite-count":
                invocation.eliteCount = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--mutation-chance":
                invocation.mutationChance = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--mutation-magnitude":
                invocation.mutationMagnitude = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--selection-pool-ratio":
                invocation.selectionPoolRatio = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--tuning-scope":
                invocation.tuningScope = try parseEnum(
                    TuningScope.self,
                    value: try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--use-full-match-rules":
                invocation.useFullMatchRules = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--rotate-candidate-across-seats":
                invocation.rotateCandidateAcrossSeats = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--fitness-win-rate-weight":
                invocation.fitnessWinRateWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--fitness-score-diff-weight":
                invocation.fitnessScoreDiffWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--fitness-underbid-loss-weight":
                invocation.fitnessUnderbidLossWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--fitness-trump-density-underbid-weight":
                invocation.fitnessTrumpDensityUnderbidWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--fitness-notrump-control-underbid-weight":
                invocation.fitnessNoTrumpControlUnderbidWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--fitness-premium-assist-weight":
                invocation.fitnessPremiumAssistWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--fitness-premium-penalty-target-weight":
                invocation.fitnessPremiumPenaltyTargetWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--score-diff-normalization":
                invocation.scoreDiffNormalization = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1.0
                )
            case "--underbid-loss-normalization":
                invocation.underbidLossNormalization = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1.0
                )
            case "--trump-density-underbid-normalization":
                invocation.trumpDensityUnderbidNormalization = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1.0
                )
            case "--notrump-control-underbid-normalization":
                invocation.noTrumpControlUnderbidNormalization = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1.0
                )
            case "--premium-assist-normalization":
                invocation.premiumAssistNormalization = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1.0
                )
            case "--premium-penalty-target-normalization":
                invocation.premiumPenaltyTargetNormalization = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1.0
                )
            case "--guardrail-bid-accuracy-weight":
                invocation.guardrailBidAccuracyWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-overbid-weight":
                invocation.guardrailOverbidWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-blind-success-weight":
                invocation.guardrailBlindSuccessWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-penalty-target-weight":
                invocation.guardrailPenaltyTargetWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-early-joker-spend-weight":
                invocation.guardrailEarlyJokerSpendWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-left-neighbor-premium-assist-weight":
                invocation.guardrailLeftNeighborPremiumAssistWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-joker-wish-win-weight":
                invocation.guardrailJokerWishWinWeight = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--guardrail-bid-accuracy-minimum":
                invocation.guardrailBidAccuracyMinimum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--guardrail-overbid-maximum":
                invocation.guardrailOverbidMaximum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--guardrail-blind-success-minimum":
                invocation.guardrailBlindSuccessMinimum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--guardrail-penalty-target-maximum":
                invocation.guardrailPenaltyTargetMaximum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--guardrail-early-joker-spend-maximum":
                invocation.guardrailEarlyJokerSpendMaximum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--guardrail-left-neighbor-premium-assist-maximum":
                invocation.guardrailLeftNeighborPremiumAssistMaximum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--guardrail-joker-wish-win-minimum":
                invocation.guardrailJokerWishWinMinimum = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0,
                    maximum: 1.0
                )
            case "--show-progress":
                invocation.showProgress = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--progress-candidate-step":
                invocation.progressCandidateStep = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 1
                )
            case "--early-stop-patience":
                invocation.earlyStoppingPatience = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0
                )
            case "--early-stop-min-improvement":
                invocation.earlyStoppingMinImprovement = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--early-stop-warmup-generations":
                invocation.earlyStoppingWarmupGenerations = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0
                )
            case "--stagnation-window":
                invocation.stagnationWindow = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0
                )
            case "--minimum-meaningful-improvement":
                invocation.minimumMeaningfulImprovement = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--candidate-input":
                invocation.candidateInput = try value(after: argument, in: arguments, at: &index)
            case "--candidate-output":
                invocation.candidateOutput = try value(after: argument, in: arguments, at: &index)
            case "--selection-only":
                invocation.selectionOnly = try parseBool(try value(after: argument, in: arguments, at: &index), flag: argument)
            case "--tune-blind-phase-only":
                invocation.tuneBlindPhaseOnly = try parseBool(try value(after: argument, in: arguments, at: &index), flag: argument)
            case "--ab-validate":
                invocation.abValidate = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--ab-validation-seed-list":
                invocation.abValidationSeedList = try parseSeedList(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--ab-validation-holdout-seed-list":
                invocation.abValidationHoldoutSeedList = try parseSeedList(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--ab-validation-games-per-candidate":
                invocation.abValidationGamesPerCandidate = try parseInt(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0
                )
            case "--output-candidate-minimum-primary-effect-margin":
                invocation.outputCandidateMinimumPrimaryEffectMargin = try parseDouble(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument,
                    minimum: 0.0
                )
            case "--tune-ranking-policy":
                invocation.tuneRankingPolicy = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--tune-rollout-policy":
                invocation.tuneRolloutPolicy = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--tune-endgame-policy":
                invocation.tuneEndgamePolicy = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--tune-opponent-modeling-policy":
                invocation.tuneOpponentModelingPolicy = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--tune-joker-declaration-policy":
                invocation.tuneJokerDeclarationPolicy = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            case "--tune-phase-policy":
                invocation.tunePhasePolicy = try parseBool(
                    try value(after: argument, in: arguments, at: &index),
                    flag: argument
                )
            default:
                throw RunnerError.message("Unknown option: \(argument)")
            }
            index += 1
        }

        if invocation.candidateInput == nil {
            if invocation.selectionOnly && !invocation.abValidationHoldoutSeedList.isEmpty {
                throw RunnerError.message("--selection-only conflicts with a final panel")
            }
            if invocation.abValidate && !invocation.selectionOnly && invocation.abValidationHoldoutSeedList.isEmpty {
                var used = Set(invocation.runSeeds + invocation.abValidationPrimarySeeds)
                while invocation.abValidationHoldoutSeedList.count < invocation.abValidationPrimarySeeds.count {
                    let seed = UInt64.random(in: UInt64.min...UInt64.max)
                    if used.insert(seed).inserted { invocation.abValidationHoldoutSeedList.append(seed) }
                }
            }
            try validateSeedPanels([invocation.runSeeds, invocation.abValidationPrimarySeeds, invocation.abValidationHoldoutSeedList])
        }
        return invocation
    }

    private static func logABValidationSet(
        label: String,
        seeds: [UInt64],
        baseTuning: BotTuning,
        tunedTuning: BotTuning,
        config: BotTuning.SelfPlayEvolutionConfig
    ) {
        guard !seeds.isEmpty else { return }

        print("=== A/B Validation :: \(label) ===")
        print(
            "gamesPerCandidate=\(config.gamesPerCandidate) " +
            "useFullMatchRules=\(config.useFullMatchRules) " +
            "rotateCandidateAcrossSeats=\(config.rotateCandidateAcrossSeats)"
        )
        print("A=basePreset B=tunedOutput")

        let started = ProcessInfo.processInfo.systemUptime
        let runs = makeABValidationRuns(
            seeds: seeds,
            baseTuning: baseTuning,
            tunedTuning: tunedTuning,
            config: config, measureDecisionCoverage: label == "primary"
        )
        print("abSeconds=\(fmt(ProcessInfo.processInfo.systemUptime - started)) simulatedGames=\(runs.count * 2 * config.gamesPerCandidate * (config.rotateCandidateAcrossSeats ? config.playerCount : 1))")
        for run in runs {
            for (name, count) in run.bVsA.decisionChanges.sorted(by: { $0.key < $1.key }) {
                print("seed=\(run.seed) decisionChanges.\(name)=\(count.numerator)/\(count.denominator)")
            }
            for (direction, result) in [("BvA", run.bVsA), ("AvB", run.aVsB)] {
                for (name, count) in result.events.sorted(by: { $0.key < $1.key }) {
                    print("seed=\(run.seed) \(direction) \(name)=\(count.numerator)/\(count.denominator) rate=\(count.rate.map(fmt) ?? "N/A")")
                }
                for (name, value) in result.contributions.sorted(by: { $0.key < $1.key }) {
                    print("seed=\(run.seed) \(direction) contribution.\(name)=\(fmt(value))")
                }
            }
            print(
                "seed=\(run.seed) " +
                "finalFitness BvA=\(fmt(run.bVsA.finalFitness)) AvB=\(fmt(run.aVsB.finalFitness)) Badv=\(fmt(run.bVsA.finalFitness - run.aVsB.finalFitness)) | " +
                "legacyFitness BvA=\(fmt(run.bVsA.legacyFitness)) AvB=\(fmt(run.aVsB.legacyFitness)) | " +
                "primaryFitness BvA=\(fmt(run.bVsA.primaryFitness)) AvB=\(fmt(run.aVsB.primaryFitness)) | " +
                "guardrailPenalty BvA=\(fmt(run.bVsA.guardrailPenalty)) AvB=\(fmt(run.aVsB.guardrailPenalty)) | " +
                "wr BvA=\(fmt(run.bVsA.winRate)) AvB=\(fmt(run.aVsB.winRate)) Badv=\(fmt(run.bVsA.winRate - run.aVsB.winRate)) | " +
                "scoreDiff BvA=\(fmt(run.bVsA.averageScoreDiff)) AvB=\(fmt(run.aVsB.averageScoreDiff)) Badv=\(fmt(run.bVsA.averageScoreDiff - run.aVsB.averageScoreDiff))"
            )
        }

        let bVaFitnessValues = runs.map(\.bVsA.finalFitness)
        let aVbFitnessValues = runs.map(\.aVsB.finalFitness)
        let bVaWinRateValues = runs.map(\.bVsA.winRate)
        let aVbWinRateValues = runs.map(\.aVsB.winRate)
        let bVaScoreDiffValues = runs.map(\.bVsA.averageScoreDiff)
        let aVbScoreDiffValues = runs.map(\.aVsB.averageScoreDiff)
        let bVaUnderbidValues = runs.map(\.bVsA.averageUnderbidLoss)
        let aVbUnderbidValues = runs.map(\.aVsB.averageUnderbidLoss)
        let bVaTrumpDensityValues = runs.map(\.bVsA.averageTrumpDensityUnderbidLoss)
        let aVbTrumpDensityValues = runs.map(\.aVsB.averageTrumpDensityUnderbidLoss)
        let bVaNoTrumpControlValues = runs.map(\.bVsA.averageNoTrumpControlUnderbidLoss)
        let aVbNoTrumpControlValues = runs.map(\.aVsB.averageNoTrumpControlUnderbidLoss)
        let bVaPremiumAssistValues = runs.map(\.bVsA.averagePremiumAssistLoss)
        let aVbPremiumAssistValues = runs.map(\.aVsB.averagePremiumAssistLoss)
        let bVaPremiumPenaltyValues = runs.map(\.bVsA.averagePremiumPenaltyTargetLoss)
        let aVbPremiumPenaltyValues = runs.map(\.aVsB.averagePremiumPenaltyTargetLoss)
        let fitnessDeltaValues = zip(bVaFitnessValues, aVbFitnessValues).map(-)
        let winRateDeltaValues = zip(bVaWinRateValues, aVbWinRateValues).map(-)
        let scoreDiffDeltaValues = zip(bVaScoreDiffValues, aVbScoreDiffValues).map(-)
        let underbidDeltaValues = zip(bVaUnderbidValues, aVbUnderbidValues).map(-)
        let trumpDensityDeltaValues = zip(bVaTrumpDensityValues, aVbTrumpDensityValues).map(-)
        let noTrumpControlDeltaValues = zip(bVaNoTrumpControlValues, aVbNoTrumpControlValues).map(-)
        let premiumAssistDeltaValues = zip(bVaPremiumAssistValues, aVbPremiumAssistValues).map(-)
        let premiumPenaltyDeltaValues = zip(bVaPremiumPenaltyValues, aVbPremiumPenaltyValues).map(-)
        print("summary.mean finalFitness BvA=\(fmt(average(bVaFitnessValues))) AvB=\(fmt(average(aVbFitnessValues))) Badv=\(fmt(average(fitnessDeltaValues)))")
        let bVaLegacyValues = runs.map(\.bVsA.legacyFitness)
        let aVbLegacyValues = runs.map(\.aVsB.legacyFitness)
        let bVaPrimaryValues = runs.map(\.bVsA.primaryFitness)
        let aVbPrimaryValues = runs.map(\.aVsB.primaryFitness)
        let bVaGuardrailValues = runs.map(\.bVsA.guardrailPenalty)
        let aVbGuardrailValues = runs.map(\.aVsB.guardrailPenalty)
        print("summary.mean legacyFitness BvA=\(fmt(average(bVaLegacyValues))) AvB=\(fmt(average(aVbLegacyValues)))")
        print("summary.mean primaryFitness BvA=\(fmt(average(bVaPrimaryValues))) AvB=\(fmt(average(aVbPrimaryValues)))")
        print("summary.mean guardrailPenalty BvA=\(fmt(average(bVaGuardrailValues))) AvB=\(fmt(average(aVbGuardrailValues)))")
        print("summary.mean winRate BvA=\(fmt(average(bVaWinRateValues))) AvB=\(fmt(average(aVbWinRateValues))) Badv=\(fmt(average(winRateDeltaValues)))")
        print("summary.mean scoreDiff BvA=\(fmt(average(bVaScoreDiffValues))) AvB=\(fmt(average(aVbScoreDiffValues))) Badv=\(fmt(average(scoreDiffDeltaValues)))")
        print("summary.mean underbidLoss BvA=\(fmt(average(bVaUnderbidValues))) AvB=\(fmt(average(aVbUnderbidValues))) Badv=\(fmt(average(underbidDeltaValues)))")
        print("summary.mean trumpDensityUnderbidLoss BvA=\(fmt(average(bVaTrumpDensityValues))) AvB=\(fmt(average(aVbTrumpDensityValues))) Badv=\(fmt(average(trumpDensityDeltaValues)))")
        print("summary.mean noTrumpControlUnderbidLoss BvA=\(fmt(average(bVaNoTrumpControlValues))) AvB=\(fmt(average(aVbNoTrumpControlValues))) Badv=\(fmt(average(noTrumpControlDeltaValues)))")
        print("summary.mean premiumAssistLoss BvA=\(fmt(average(bVaPremiumAssistValues))) AvB=\(fmt(average(aVbPremiumAssistValues))) Badv=\(fmt(average(premiumAssistDeltaValues)))")
        print("summary.mean premiumPenaltyTargetLoss BvA=\(fmt(average(bVaPremiumPenaltyValues))) AvB=\(fmt(average(aVbPremiumPenaltyValues))) Badv=\(fmt(average(premiumPenaltyDeltaValues)))")
        let eventNames = Set(runs.flatMap { $0.bVsA.events.keys }).sorted()
        for name in eventNames {
            func pooledRate(_ side: KeyPath<ABValidationSeedRun, BotTuning.SelfPlayHeadToHeadValidationResult>) -> Double? {
                var total = BotSelfPlayEvolutionEngine.EventCount()
                for run in runs {
                    if let count = run[keyPath: side].events[name] {
                        total.add(count.numerator, of: count.denominator)
                    }
                }
                return total.rate
            }
            let candidate = pooledRate(\.bVsA)
            let baseline = pooledRate(\.aVsB)
            let delta = candidate.flatMap { b in baseline.map { b - $0 } }
            print("summary.pooled \(name) BvA=\(candidate.map(fmt) ?? "N/A") AvB=\(baseline.map(fmt) ?? "N/A") Badv=\(delta.map(fmt) ?? "N/A")")
        }
        print("")
    }

    private static func selectOutputCandidate(
        invocation: Invocation,
        seedRuns: [SeedRun],
        selectedRun: SeedRun,
        baseTuning: BotTuning,
        abValidationConfig: BotTuning.SelfPlayEvolutionConfig
    ) -> OutputCandidateSelection {
        let selectedSeedOption = OutputCandidateOption(
            label: "selected_seed_\(selectedRun.seed)",
            runtimeGeneSource: "selectedSeed",
            tuning: selectedRun.result.bestTuning
        )
        guard seedRuns.count > 1 || invocation.abValidate else {
            return OutputCandidateSelection(
                strategy: "singleSeed",
                chosen: selectedSeedOption,
                preferred: selectedSeedOption,
                baseline: selectedSeedOption,
                scores: [],
                rankedScores: [],
                selectionMargin: 0.0,
                fallbackReason: "none"
            )
        }

        let aggregateOption = OutputCandidateOption(
            label: "ensemble_aggregate",
            runtimeGeneSource: "ensembleAggregate",
            tuning: aggregateTunings(
                seedRuns.map(\.result.bestTuning),
                method: invocation.ensembleMethod
            )
        )
        guard invocation.abValidate && invocation.runMode == .evolution else {
            return OutputCandidateSelection(
                strategy: "ensembleAggregate",
                chosen: aggregateOption,
                preferred: aggregateOption,
                baseline: selectedSeedOption,
                scores: [],
                rankedScores: [],
                selectionMargin: 0.0,
                fallbackReason: "none"
            )
        }

        var candidateOptions = runtimePolicyOutputCandidateOptions(
            selectedSeedOption: selectedSeedOption,
            aggregateOption: aggregateOption,
            seedRuns: seedRuns
        )
        let preset = OutputCandidateOption(label: "base_preset", runtimeGeneSource: "basePreset", tuning: baseTuning)
        candidateOptions.insert(preset, at: 0)
        var seen = Set<BotTuning>()
        candidateOptions = candidateOptions.filter { seen.insert($0.tuning).inserted }
        let rawScores = candidateOptions.map { option in
            makeOutputCandidateSelectionScore(
                option: option,
                primarySeeds: invocation.abValidationPrimarySeeds,
                baseTuning: baseTuning,
                config: abValidationConfig
            )
        }
        if !shouldPrimaryValidateRuntimeOutputCandidates(invocation: invocation) ||
            !rawScores.contains(where: { $0.option.label == selectedSeedOption.label }) {
            let decision = resolveOutputCandidateSelectionDecision(scores: rawScores, selectedSeedLabel: preset.label,
                minimumPrimaryEffectMargin: invocation.outputCandidateMinimumPrimaryEffectMargin)
            return OutputCandidateSelection(strategy: "selectionPanel", chosen: decision.chosen.option,
                preferred: decision.preferred.option, baseline: preset, scores: rawScores, rankedScores: decision.rankedScores,
                selectionMargin: decision.selectionMargin, fallbackReason: decision.fallbackReason)
        }
        let refinedScores = refinedRuntimePolicyOutputCandidateScores(
            invocation: invocation,
            scores: rawScores,
            selectedSeedLabel: selectedSeedOption.label,
            baseTuning: baseTuning,
            config: abValidationConfig
        )
        let scopeRefinedScores = scopeRefinedRuntimePolicyOutputCandidateScores(
            invocation: invocation,
            scores: rawScores,
            selectedSeedLabel: selectedSeedOption.label,
            baseTuning: baseTuning,
            config: abValidationConfig
        )
        let scores = mergeOutputCandidateScores(
            sets: [rawScores, refinedScores, scopeRefinedScores]
        )
        let decision = resolveOutputCandidateSelectionDecision(
            scores: scores,
            selectedSeedLabel: preset.label,
            minimumPrimaryEffectMargin: invocation.outputCandidateMinimumPrimaryEffectMargin
        )
        return OutputCandidateSelection(
            strategy: runtimePolicySelectionStrategy(
                hasStrengthRefinement: !refinedScores.isEmpty,
                hasScopeRefinement: !scopeRefinedScores.isEmpty
            ),
            chosen: decision.chosen.option,
            preferred: decision.preferred.option,
            baseline: decision.baseline.option,
            scores: scores,
            rankedScores: decision.rankedScores,
            selectionMargin: decision.selectionMargin,
            fallbackReason: decision.fallbackReason
        )
    }

    private static func shouldPrimaryValidateRuntimeOutputCandidates(
        invocation: Invocation
    ) -> Bool {
        invocation.tuningScope == .runtimePolicyOnly &&
            invocation.abValidate &&
            !invocation.abValidationPrimarySeeds.isEmpty
    }

    private static func runtimePolicyOutputCandidateOptions(
        selectedSeedOption: OutputCandidateOption,
        aggregateOption: OutputCandidateOption,
        seedRuns: [SeedRun]
    ) -> [OutputCandidateOption] {
        let sortedSeedRuns = seedRuns.sorted { lhs, rhs in
            if abs(lhs.result.bestFitness - rhs.result.bestFitness) > 1e-9 {
                return lhs.result.bestFitness > rhs.result.bestFitness
            }
            return lhs.seed < rhs.seed
        }

        let selectedSeed = selectedSeedSeed(from: selectedSeedOption)
        var options = [selectedSeedOption, aggregateOption]
        for run in sortedSeedRuns.filter({ $0.seed != selectedSeed }) {
            options.append(
                OutputCandidateOption(
                    label: "seed_\(run.seed)",
                    runtimeGeneSource: "primaryValidatedSeed_\(run.seed)",
                    tuning: run.result.bestTuning
                )
            )
        }
        return options
    }

    private static func makeRuntimePolicyStrengthAdjustedOption(
        from option: OutputCandidateOption,
        difficulty: BotDifficulty,
        strength: Double
    ) -> OutputCandidateOption {
        let clampedStrength = clamp(strength, to: 0.0...1.0)
        guard clampedStrength < (1.0 - 1e-9) else { return option }

        let baselinePolicy = BotRuntimePolicy.preset(for: difficulty)
        let scaledPatch = BotSelfPlayEvolutionEngine.runtimePolicyPatch(
            from: option.tuning.runtimePolicy,
            relativeTo: baselinePolicy
        ).scaledTowardIdentity(strength: clampedStrength)
        let adjustedTuning = replacingRuntimePolicy(
            scaledPatch.apply(to: baselinePolicy),
            in: option.tuning
        )
        let strengthSuffix = runtimePolicyStrengthSuffix(clampedStrength)
        return OutputCandidateOption(
            label: "\(option.label)_patch\(strengthSuffix)",
            runtimeGeneSource: "\(option.runtimeGeneSource)_patch\(strengthSuffix)",
            tuning: adjustedTuning,
            runtimePolicyStrength: clampedStrength,
            runtimePolicyScopeVariant: option.runtimePolicyScopeVariant,
            runtimePolicyActiveGroupCount: option.runtimePolicyActiveGroupCount
        )
    }

    private static func makeRuntimePolicyScopeAdjustedOption(
        from option: OutputCandidateOption,
        difficulty: BotDifficulty,
        labelSuffix: String,
        runtimeGeneSuffix: String,
        keepRanking: Bool,
        keepRollout: Bool,
        keepOpponentModeling: Bool
    ) -> OutputCandidateOption {
        let baselinePolicy = BotRuntimePolicy.preset(for: difficulty)
        let maskedPatch = BotSelfPlayEvolutionEngine.runtimePolicyPatch(
            from: option.tuning.runtimePolicy,
            relativeTo: baselinePolicy
        ).maskingRuntimePolicyGroups(
            keepRanking: keepRanking,
            keepRollout: keepRollout,
            keepOpponentModeling: keepOpponentModeling
        )
        let adjustedTuning = replacingRuntimePolicy(
            maskedPatch.apply(to: baselinePolicy),
            in: option.tuning
        )
        let activeGroupCount = [keepRanking, keepRollout, keepOpponentModeling]
            .filter { $0 }
            .count
        return OutputCandidateOption(
            label: "\(option.label)_\(labelSuffix)",
            runtimeGeneSource: "\(option.runtimeGeneSource)_\(runtimeGeneSuffix)",
            tuning: adjustedTuning,
            runtimePolicyStrength: option.runtimePolicyStrength,
            runtimePolicyScopeVariant: labelSuffix,
            runtimePolicyActiveGroupCount: activeGroupCount
        )
    }

    static func resolveOutputCandidateSelectionDecision(
        scores: [OutputCandidateSelectionScore],
        selectedSeedLabel: String,
        minimumPrimaryEffectMargin: Double
    ) -> OutputCandidateSelectionDecision {
        let rankedScores = scores.sorted { lhs, rhs in
            isBetterOutputCandidateScore(lhs, than: rhs)
        }
        guard
            let preferred = rankedScores.first,
            let baseline = scores.first(where: { $0.option.label == selectedSeedLabel })
        else {
            fatalError("Output candidate selection requires a selected-seed baseline score.")
        }

        let selectionMargin = preferred.primaryFinalFitnessEffectSize - baseline.primaryFinalFitnessEffectSize
        let minimumMargin = max(0.0, minimumPrimaryEffectMargin)

        let chosen: OutputCandidateSelectionScore
        let fallbackReason: String
        if preferred.option.label == baseline.option.label {
            chosen = preferred
            fallbackReason = "none"
        } else if let saferAlternative = saferRuntimePolicyAlternative(
            rankedScores: rankedScores,
            preferred: preferred,
            minimumPrimaryEffectMargin: minimumMargin
        ) {
            chosen = saferAlternative
            fallbackReason = "preferredPrimaryEffectFailedScoreDiffUnderbidSafetyCheck"
        } else if preferred.primaryFinalFitnessEffectSize < minimumMargin {
            chosen = baseline
            fallbackReason = "preferredPrimaryEffectBelowMinimumMargin"
        } else if selectionMargin < minimumMargin {
            chosen = baseline
            fallbackReason = "preferredPrimaryEffectDidNotBeatSelectedSeedByMinimumMargin"
        } else {
            chosen = preferred
            fallbackReason = "none"
        }

        return OutputCandidateSelectionDecision(
            chosen: chosen,
            preferred: preferred,
            baseline: baseline,
            rankedScores: rankedScores,
            selectionMargin: selectionMargin,
            fallbackReason: fallbackReason
        )
    }

    private static func saferRuntimePolicyAlternative(
        rankedScores: [OutputCandidateSelectionScore],
        preferred: OutputCandidateSelectionScore,
        minimumPrimaryEffectMargin: Double
    ) -> OutputCandidateSelectionScore? {
        guard
            preferred.primaryUnderbidEffectSize >
                runtimePolicyPrimarySafetyUnderbidRegressionThreshold
        else {
            return nil
        }

        let safetyWindow = max(
            minimumPrimaryEffectMargin,
            runtimePolicyPrimarySafetyAlternativeWindow
        )
        let minimumAcceptableFinalFitness =
            preferred.primaryFinalFitnessEffectSize - safetyWindow
        let minimumRequiredUnderbidImprovement =
            preferred.primaryUnderbidEffectSize -
            runtimePolicyPrimarySafetyUnderbidRegressionThreshold

        return rankedScores.first { score in
            score.option.label != preferred.option.label &&
                score.primaryFinalFitnessEffectSize >= minimumAcceptableFinalFitness &&
                score.primaryFinalFitnessEffectSize >= 0.0 &&
                score.primaryScoreDiffEffectSize >= 0.0 &&
                score.primaryUnderbidEffectSize <= minimumRequiredUnderbidImprovement
        }
    }

    private static func makeOutputCandidateSelectionScore(
        option: OutputCandidateOption,
        primarySeeds: [UInt64],
        baseTuning: BotTuning,
        config: BotTuning.SelfPlayEvolutionConfig
    ) -> OutputCandidateSelectionScore {
        let started = ProcessInfo.processInfo.systemUptime
        let runs = makeABValidationRuns(
            seeds: primarySeeds,
            baseTuning: baseTuning,
            tunedTuning: option.tuning,
            config: config
        )
        print("selectionCandidate=\(option.label) seconds=\(fmt(ProcessInfo.processInfo.systemUptime - started)) simulatedGames=\(runs.count * 2 * config.gamesPerCandidate * (config.rotateCandidateAcrossSeats ? config.playerCount : 1))")
        return OutputCandidateSelectionScore(
            option: option,
            primaryFinalFitnessEffectSize: average(
                runs.map { $0.bVsA.finalFitness - $0.aVsB.finalFitness }
            ),
            primaryWinRateEffectSize: average(
                runs.map { $0.bVsA.winRate - $0.aVsB.winRate }
            ),
            primaryScoreDiffEffectSize: average(
                runs.map { $0.bVsA.averageScoreDiff - $0.aVsB.averageScoreDiff }
            ),
            primaryUnderbidEffectSize: average(
                runs.map { $0.bVsA.averageUnderbidLoss - $0.aVsB.averageUnderbidLoss }
            )
        )
    }

    private static func isBetterOutputCandidateScore(
        _ lhs: OutputCandidateSelectionScore,
        than rhs: OutputCandidateSelectionScore
    ) -> Bool {
        let epsilon = 1e-9

        if abs(lhs.primaryFinalFitnessEffectSize - rhs.primaryFinalFitnessEffectSize) > epsilon {
            return lhs.primaryFinalFitnessEffectSize > rhs.primaryFinalFitnessEffectSize
        }
        if abs(lhs.primaryWinRateEffectSize - rhs.primaryWinRateEffectSize) > epsilon {
            return lhs.primaryWinRateEffectSize > rhs.primaryWinRateEffectSize
        }
        if abs(lhs.primaryScoreDiffEffectSize - rhs.primaryScoreDiffEffectSize) > epsilon {
            return lhs.primaryScoreDiffEffectSize > rhs.primaryScoreDiffEffectSize
        }
        if abs(lhs.primaryUnderbidEffectSize - rhs.primaryUnderbidEffectSize) > epsilon {
            return lhs.primaryUnderbidEffectSize < rhs.primaryUnderbidEffectSize
        }

        if lhs.option.runtimePolicyActiveGroupCount != rhs.option.runtimePolicyActiveGroupCount {
            return lhs.option.runtimePolicyActiveGroupCount < rhs.option.runtimePolicyActiveGroupCount
        }
        if abs(lhs.option.runtimePolicyStrength - rhs.option.runtimePolicyStrength) > epsilon {
            return lhs.option.runtimePolicyStrength < rhs.option.runtimePolicyStrength
        }
        let lhsIsAggregate = lhs.option.label == "ensemble_aggregate"
        let rhsIsAggregate = rhs.option.label == "ensemble_aggregate"
        if lhsIsAggregate != rhsIsAggregate {
            return lhsIsAggregate
        }
        return lhs.option.label < rhs.option.label
    }

    private static func replacingRuntimePolicy(
        _ runtimePolicy: BotRuntimePolicy,
        in tuning: BotTuning
    ) -> BotTuning {
        BotTuning(
            difficulty: tuning.difficulty,
            turnStrategy: tuning.turnStrategy,
            bidding: tuning.bidding,
            trumpSelection: tuning.trumpSelection,
            runtimePolicy: runtimePolicy,
            timing: tuning.timing
        )
    }

    private static func runtimePolicyStrengthSuffix(_ strength: Double) -> String {
        let percentage = Int((strength * 100.0).rounded())
        return String(format: "%02d", percentage)
    }

    private static func selectedSeedSeed(
        from option: OutputCandidateOption
    ) -> UInt64? {
        guard option.label.hasPrefix("selected_seed_") else { return nil }
        return UInt64(option.label.replacingOccurrences(of: "selected_seed_", with: ""))
    }

    private static func makeABValidationRuns(
        seeds: [UInt64],
        baseTuning: BotTuning,
        tunedTuning: BotTuning,
        config: BotTuning.SelfPlayEvolutionConfig,
        measureDecisionCoverage: Bool = false
    ) -> [ABValidationSeedRun] {
        var runs: [ABValidationSeedRun] = []
        runs.reserveCapacity(seeds.count)

        for seed in seeds {
            let bVsA = BotSelfPlayEvolutionEngine.evaluateHeadToHead(
                candidateTuning: tunedTuning,
                opponentTuning: baseTuning,
                config: config,
                seed: seed, measureDecisionCoverage: measureDecisionCoverage
            )
            let aVsB = BotTuning.evaluateHeadToHead(
                candidateTuning: baseTuning,
                opponentTuning: tunedTuning,
                config: config,
                seed: seed
            )
            runs.append(
                ABValidationSeedRun(
                    seed: seed,
                    bVsA: bVsA,
                    aVsB: aVsB
                )
            )
        }

        return runs
    }

    private static func logRuntimePolicyPatchMetrics(
        _ patch: BotSelfPlayEvolutionEngine.RuntimePolicyEvolutionPatch
    ) {
        print("runtimeGene.rankingMatchCatchUpScale=\(fmt(patch.rankingMatchCatchUpScale))")
        print("runtimeGene.rankingPremiumScale=\(fmt(patch.rankingPremiumScale))")
        print("runtimeGene.rankingPenaltyAvoidScale=\(fmt(patch.rankingPenaltyAvoidScale))")
        print("runtimeGene.jokerDeclarationScale=\(fmt(patch.jokerDeclarationScale))")
        print("runtimeGene.rolloutActivationScale=\(fmt(patch.rolloutActivationScale))")
        print("runtimeGene.rolloutAdjustmentScale=\(fmt(patch.rolloutAdjustmentScale))")
        print("runtimeGene.endgameActivationScale=\(fmt(patch.endgameActivationScale))")
        print("runtimeGene.endgameAdjustmentScale=\(fmt(patch.endgameAdjustmentScale))")
        print("runtimeGene.opponentPressureScale=\(fmt(patch.opponentPressureScale))")
        print("runtimeGene.phaseRankingScale=\(fmt(patch.phaseRankingScale))")
        print("runtimeGene.phaseRolloutScale=\(fmt(patch.phaseRolloutScale))")
        print("runtimeGene.phaseJokerScale=\(fmt(patch.phaseJokerScale))")
        print("runtimeGene.phaseBlindScale=\(fmt(patch.phaseBlindScale))")

        print("runtimePolicyPatch.ranking.matchCatchUpScale=\(fmt(patch.rankingMatchCatchUpScale))")
        print("runtimePolicyPatch.ranking.premiumScale=\(fmt(patch.rankingPremiumScale))")
        print("runtimePolicyPatch.ranking.penaltyAvoidScale=\(fmt(patch.rankingPenaltyAvoidScale))")
        print("runtimePolicyPatch.ranking.jokerDeclarationScale=\(fmt(patch.jokerDeclarationScale))")
        print("runtimePolicyPatch.rollout.activationScale=\(fmt(patch.rolloutActivationScale))")
        print("runtimePolicyPatch.rollout.adjustmentScale=\(fmt(patch.rolloutAdjustmentScale))")
        print("runtimePolicyPatch.endgame.activationScale=\(fmt(patch.endgameActivationScale))")
        print("runtimePolicyPatch.endgame.adjustmentScale=\(fmt(patch.endgameAdjustmentScale))")
        print("runtimePolicyPatch.opponentModeling.pressureScale=\(fmt(patch.opponentPressureScale))")
        print("runtimePolicyPatch.phase.rankingScale=\(fmt(patch.phaseRankingScale))")
        print("runtimePolicyPatch.phase.rolloutScale=\(fmt(patch.phaseRolloutScale))")
        print("runtimePolicyPatch.phase.jokerScale=\(fmt(patch.phaseJokerScale))")
        print("runtimePolicyPatch.phase.blindScale=\(fmt(patch.phaseBlindScale))")
    }

    private static func logRuntimePolicyDiffs(
        baseline: BotRuntimePolicy,
        tuned: BotRuntimePolicy
    ) {
        logRuntimePolicyDiff(
            "ranking.matchCatchUpChaseAggressionBase",
            baseline: baseline.ranking.matchCatchUpChaseAggressionBase,
            tuned: tuned.ranking.matchCatchUpChaseAggressionBase
        )
        logRuntimePolicyDiff(
            "ranking.premiumPreserveChaseBonusBase",
            baseline: baseline.ranking.premiumPreserveChaseBonusBase,
            tuned: tuned.ranking.premiumPreserveChaseBonusBase
        )
        logRuntimePolicyDiff(
            "ranking.premiumDenyChaseBonus",
            baseline: baseline.ranking.premiumDenyChaseBonus,
            tuned: tuned.ranking.premiumDenyChaseBonus
        )
        logRuntimePolicyDiff(
            "ranking.penaltyAvoidOverbidPenalty",
            baseline: baseline.ranking.penaltyAvoidOverbidPenalty,
            tuned: tuned.ranking.penaltyAvoidOverbidPenalty
        )
        logRuntimePolicyDiff(
            "ranking.jokerDeclaration.goalChaseScaleBase",
            baseline: baseline.ranking.jokerDeclaration.goalChaseScaleBase,
            tuned: tuned.ranking.jokerDeclaration.goalChaseScaleBase
        )
        logRuntimePolicyDiff(
            "rollout.chaseUrgencyBase",
            baseline: baseline.rollout.chaseUrgencyBase,
            tuned: tuned.rollout.chaseUrgencyBase
        )
        logRuntimePolicyDiff(
            "rollout.adjustmentBase",
            baseline: baseline.rollout.adjustmentBase,
            tuned: tuned.rollout.adjustmentBase
        )
        logRuntimePolicyDiff(
            "endgame.weightBase",
            baseline: baseline.endgame.weightBase,
            tuned: tuned.endgame.weightBase
        )
        logRuntimePolicyDiff(
            "endgame.adjustmentCap",
            baseline: baseline.endgame.adjustmentCap,
            tuned: tuned.endgame.adjustmentCap
        )
        logRuntimePolicyDiff(
            "opponentModeling.opponentBidPressureChaseBase",
            baseline: baseline.opponentModeling.opponentBidPressureChaseBase,
            tuned: tuned.opponentModeling.opponentBidPressureChaseBase
        )
        logRuntimePolicyDiff(
            "opponentModeling.opponentIntentionChaseBase",
            baseline: baseline.opponentModeling.opponentIntentionChaseBase,
            tuned: tuned.opponentModeling.opponentIntentionChaseBase
        )
    }

    private static func logRuntimePolicyDiff(
        _ key: String,
        baseline: Double,
        tuned: Double
    ) {
        let delta = tuned - baseline
        print("\(key) baseline=\(fmt(baseline)) tuned=\(fmt(tuned)) delta=\(fmt(delta))")
        print("runtimePolicyDiff.\(key).baseline=\(fmt(baseline))")
        print("runtimePolicyDiff.\(key).tuned=\(fmt(tuned))")
        print("runtimePolicyDiff.\(key).delta=\(fmt(delta))")
    }

    private static func logProgress(
        seed: UInt64,
        event: BotTuning.SelfPlayEvolutionProgress,
        candidateStep: Int
    ) {
        let snapshot = TrainingProgressSnapshot(
            stage: trainingProgressStage(from: event.stage),
            generationIndex: event.generationIndex,
            totalGenerations: event.totalGenerations,
            evaluatedCandidatesInGeneration: event.evaluatedCandidatesInGeneration,
            populationSize: event.populationSize,
            currentFitness: event.currentFitness,
            generationBestFitness: event.generationBestFitness,
            overallBestFitness: event.overallBestFitness,
            averageDistanceToElite: event.averageDistanceToElite,
            averagePairwiseDistance: event.averagePairwiseDistance,
            uniqueGenomeRatio: event.uniqueGenomeRatio,
            generationsWithoutImprovement: event.generationsWithoutImprovement,
            isStagnating: event.isStagnating,
            totalWorkUnits: event.totalWorkUnits,
            elapsedSeconds: event.elapsedSeconds,
            estimatedRemainingSeconds: event.estimatedRemainingSeconds
        )
        guard let line = TrainingRunResultFormatter.formatProgressLine(
            seed: seed,
            event: snapshot,
            candidateStep: candidateStep
        ) else { return }
        print(line)
        fflush(stdout)
    }

    private static func trainingProgressStage(
        from stage: BotTuning.SelfPlayEvolutionProgress.Stage
    ) -> TrainingProgressStage {
        switch stage {
        case .started:
            return .started
        case .baselineCompleted:
            return .baselineCompleted
        case .generationStarted:
            return .generationStarted
        case .candidateEvaluated:
            return .candidateEvaluated
        case .generationCompleted:
            return .generationCompleted
        case .finished:
            return .finished
        }
    }

    private static func runtimePolicySelectionStrategy(
        hasStrengthRefinement: Bool,
        hasScopeRefinement: Bool
    ) -> String {
        switch (hasStrengthRefinement, hasScopeRefinement) {
        case (false, false):
            return "runtimePolicyPrimaryAB"
        case (true, false):
            return "runtimePolicyPrimaryAB+strengthRefinement"
        case (false, true):
            return "runtimePolicyPrimaryAB+scopeRefinement"
        case (true, true):
            return "runtimePolicyPrimaryAB+strengthRefinement+scopeRefinement"
        }
    }

    private static func refinedRuntimePolicyOutputCandidateScores(
        invocation: Invocation,
        scores: [OutputCandidateSelectionScore],
        selectedSeedLabel: String,
        baseTuning: BotTuning,
        config: BotTuning.SelfPlayEvolutionConfig
    ) -> [OutputCandidateSelectionScore] {
        let rankedScores = scores.sorted { lhs, rhs in
            isBetterOutputCandidateScore(lhs, than: rhs)
        }
        guard let preferred = rankedScores.first else { return [] }
        guard preferred.option.label != selectedSeedLabel else { return [] }

        let refinementWindow = max(
            invocation.outputCandidateMinimumPrimaryEffectMargin,
            runtimePolicyStrengthRefinementWindow
        )
        let threshold = preferred.primaryFinalFitnessEffectSize - refinementWindow
        let candidatesToRefine = rankedScores.filter { score in
            score.option.label != selectedSeedLabel &&
                score.option.runtimePolicyStrength >= (1.0 - 1e-9) &&
                score.primaryFinalFitnessEffectSize >= threshold
        }
        guard !candidatesToRefine.isEmpty else { return [] }

        return candidatesToRefine.flatMap { score in
            runtimePolicyStrengthRefinementStrengths.map { strength in
                makeOutputCandidateSelectionScore(
                    option: makeRuntimePolicyStrengthAdjustedOption(
                        from: score.option,
                        difficulty: invocation.difficulty,
                        strength: strength
                    ),
                    primarySeeds: invocation.abValidationPrimarySeeds,
                    baseTuning: baseTuning,
                    config: config
                )
            }
        }
    }

    private static func mergeOutputCandidateScores(
        sets: [[OutputCandidateSelectionScore]]
    ) -> [OutputCandidateSelectionScore] {
        var mergedByLabel = [String: OutputCandidateSelectionScore]()
        for scores in sets {
            for score in scores {
                mergedByLabel[score.option.label] = score
            }
        }
        return mergedByLabel.values.sorted { lhs, rhs in
            isBetterOutputCandidateScore(lhs, than: rhs)
        }
    }

    private static func scopeRefinedRuntimePolicyOutputCandidateScores(
        invocation: Invocation,
        scores: [OutputCandidateSelectionScore],
        selectedSeedLabel: String,
        baseTuning: BotTuning,
        config: BotTuning.SelfPlayEvolutionConfig
    ) -> [OutputCandidateSelectionScore] {
        let rankedScores = scores.sorted { lhs, rhs in
            isBetterOutputCandidateScore(lhs, than: rhs)
        }
        guard
            let preferred = rankedScores.first(where: {
                $0.option.label != selectedSeedLabel &&
                    $0.option.runtimePolicyStrength >= (1.0 - 1e-9)
            })
        else {
            return []
        }

        let threshold = preferred.primaryFinalFitnessEffectSize - runtimePolicyScopeRefinementWindow
        let candidatesToRefine = rankedScores.filter { score in
            score.option.label != selectedSeedLabel &&
                score.option.runtimePolicyStrength >= (1.0 - 1e-9) &&
                score.primaryFinalFitnessEffectSize >= threshold
        }
        guard !candidatesToRefine.isEmpty else { return [] }

        return candidatesToRefine.flatMap { score in
            [
                makeRuntimePolicyScopeAdjustedOption(
                    from: score.option,
                    difficulty: invocation.difficulty,
                    labelSuffix: "ranking_rollout",
                    runtimeGeneSuffix: "rankingRollout",
                    keepRanking: true,
                    keepRollout: true,
                    keepOpponentModeling: false
                ),
                makeRuntimePolicyScopeAdjustedOption(
                    from: score.option,
                    difficulty: invocation.difficulty,
                    labelSuffix: "ranking_opponent",
                    runtimeGeneSuffix: "rankingOpponent",
                    keepRanking: true,
                    keepRollout: false,
                    keepOpponentModeling: true
                ),
                makeRuntimePolicyScopeAdjustedOption(
                    from: score.option,
                    difficulty: invocation.difficulty,
                    labelSuffix: "ranking_only",
                    runtimeGeneSuffix: "rankingOnly",
                    keepRanking: true,
                    keepRollout: false,
                    keepOpponentModeling: false
                )
            ].map { option in
                makeOutputCandidateSelectionScore(
                    option: option,
                    primarySeeds: invocation.abValidationPrimarySeeds,
                    baseTuning: baseTuning,
                    config: config
                )
            }
        }
    }

    private static func aggregateTunings(
        _ tunings: [BotTuning],
        method: EnsembleMethod
    ) -> BotTuning {
        guard let template = tunings.first else {
            return BotTuning(difficulty: .hard)
        }

        var turn = template.turnStrategy
        turn.chaseWinProbabilityWeight = aggregate(tunings.map { $0.turnStrategy.chaseWinProbabilityWeight }, method: method)
        turn.chaseThreatPenaltyWeight = aggregate(tunings.map { $0.turnStrategy.chaseThreatPenaltyWeight }, method: method)
        turn.chaseSpendJokerPenalty = aggregate(tunings.map { $0.turnStrategy.chaseSpendJokerPenalty }, method: method)
        turn.chaseLeadWishBonus = aggregate(tunings.map { $0.turnStrategy.chaseLeadWishBonus }, method: method)
        turn.dumpAvoidWinWeight = aggregate(tunings.map { $0.turnStrategy.dumpAvoidWinWeight }, method: method)
        turn.dumpThreatRewardWeight = aggregate(tunings.map { $0.turnStrategy.dumpThreatRewardWeight }, method: method)
        turn.dumpSpendJokerPenalty = aggregate(tunings.map { $0.turnStrategy.dumpSpendJokerPenalty }, method: method)
        turn.dumpFaceUpNonLeadJokerPenalty = aggregate(tunings.map { $0.turnStrategy.dumpFaceUpNonLeadJokerPenalty }, method: method)
        turn.dumpLeadTakesNonTrumpBonus = aggregate(tunings.map { $0.turnStrategy.dumpLeadTakesNonTrumpBonus }, method: method)
        let holdWeight = clamp(
            aggregate(tunings.map { $0.turnStrategy.holdFromDistributionWeight }, method: method),
            to: 0.55...0.97
        )
        turn.holdFromDistributionWeight = holdWeight
        turn.powerConfidenceWeight = 1.0 - holdWeight
        turn.futureJokerPower = aggregate(tunings.map { $0.turnStrategy.futureJokerPower }, method: method)
        turn.futureRegularBasePower = aggregate(tunings.map { $0.turnStrategy.futureRegularBasePower }, method: method)
        turn.futureRegularRankWeight = aggregate(tunings.map { $0.turnStrategy.futureRegularRankWeight }, method: method)
        turn.futureTrumpBaseBonus = aggregate(tunings.map { $0.turnStrategy.futureTrumpBaseBonus }, method: method)
        turn.futureTrumpRankWeight = aggregate(tunings.map { $0.turnStrategy.futureTrumpRankWeight }, method: method)
        turn.futureHighRankBonus = aggregate(tunings.map { $0.turnStrategy.futureHighRankBonus }, method: method)
        turn.futureLongSuitBonusPerCard = aggregate(tunings.map { $0.turnStrategy.futureLongSuitBonusPerCard }, method: method)
        turn.futureTricksScale = aggregate(tunings.map { $0.turnStrategy.futureTricksScale }, method: method)
        turn.threatFaceDownLeadJoker = aggregate(tunings.map { $0.turnStrategy.threatFaceDownLeadJoker }, method: method)
        turn.threatFaceDownNonLeadJoker = aggregate(tunings.map { $0.turnStrategy.threatFaceDownNonLeadJoker }, method: method)
        turn.threatLeadTakesJoker = aggregate(tunings.map { $0.turnStrategy.threatLeadTakesJoker }, method: method)
        turn.threatLeadAboveJoker = aggregate(tunings.map { $0.turnStrategy.threatLeadAboveJoker }, method: method)
        turn.threatLeadWishJoker = aggregate(tunings.map { $0.turnStrategy.threatLeadWishJoker }, method: method)
        turn.threatNonLeadFaceUpJoker = aggregate(tunings.map { $0.turnStrategy.threatNonLeadFaceUpJoker }, method: method)
        turn.threatTrumpBonus = aggregate(tunings.map { $0.turnStrategy.threatTrumpBonus }, method: method)
        turn.threatHighRankBonus = aggregate(tunings.map { $0.turnStrategy.threatHighRankBonus }, method: method)
        turn.powerFaceDownJoker = aggregateInt(tunings.map { $0.turnStrategy.powerFaceDownJoker }, method: method)
        turn.powerLeadTakesJoker = aggregateInt(tunings.map { $0.turnStrategy.powerLeadTakesJoker }, method: method)
        turn.powerLeadAboveJoker = aggregateInt(tunings.map { $0.turnStrategy.powerLeadAboveJoker }, method: method)
        turn.powerLeadWishJoker = aggregateInt(tunings.map { $0.turnStrategy.powerLeadWishJoker }, method: method)
        turn.powerNonLeadFaceUpJoker = aggregateInt(tunings.map { $0.turnStrategy.powerNonLeadFaceUpJoker }, method: method)
        turn.powerTrumpBonus = aggregateInt(tunings.map { $0.turnStrategy.powerTrumpBonus }, method: method)
        turn.powerLeadSuitBonus = aggregateInt(tunings.map { $0.turnStrategy.powerLeadSuitBonus }, method: method)
        turn.powerNormalizationValue = aggregate(tunings.map { $0.turnStrategy.powerNormalizationValue }, method: method)

        var bidding = template.bidding
        bidding.expectedJokerPower = aggregate(tunings.map { $0.bidding.expectedJokerPower }, method: method)
        bidding.expectedRankWeight = aggregate(tunings.map { $0.bidding.expectedRankWeight }, method: method)
        bidding.expectedTrumpBaseBonus = aggregate(tunings.map { $0.bidding.expectedTrumpBaseBonus }, method: method)
        bidding.expectedTrumpRankWeight = aggregate(tunings.map { $0.bidding.expectedTrumpRankWeight }, method: method)
        bidding.expectedHighRankBonus = aggregate(tunings.map { $0.bidding.expectedHighRankBonus }, method: method)
        bidding.expectedLongSuitBonusPerCard = aggregate(tunings.map { $0.bidding.expectedLongSuitBonusPerCard }, method: method)
        bidding.expectedTrumpDensityBonus = aggregate(tunings.map { $0.bidding.expectedTrumpDensityBonus }, method: method)
        bidding.expectedNoTrumpHighCardBonus = aggregate(tunings.map { $0.bidding.expectedNoTrumpHighCardBonus }, method: method)
        bidding.expectedNoTrumpJokerSynergy = aggregate(tunings.map { $0.bidding.expectedNoTrumpJokerSynergy }, method: method)
        let desperateBehind = max(
            100,
            aggregateInt(tunings.map { $0.bidding.blindDesperateBehindThreshold }, method: method)
        )
        let catchUpBehind = max(
            60,
            aggregateInt(tunings.map { $0.bidding.blindCatchUpBehindThreshold }, method: method)
        )
        bidding.blindDesperateBehindThreshold = desperateBehind
        bidding.blindCatchUpBehindThreshold = min(desperateBehind, catchUpBehind)
        bidding.blindSafeLeadThreshold = max(
            80,
            aggregateInt(tunings.map { $0.bidding.blindSafeLeadThreshold }, method: method)
        )
        let catchUpTarget = clamp(
            aggregate(tunings.map { $0.bidding.blindCatchUpTargetShare }, method: method),
            to: 0.10...0.90
        )
        bidding.blindCatchUpTargetShare = catchUpTarget
        bidding.blindCatchUpConservativeTargetShare = min(
            catchUpTarget,
            clamp(
                aggregate(tunings.map { $0.bidding.blindCatchUpConservativeTargetShare }, method: method),
                to: 0.05...0.85
            )
        )
        bidding.blindDesperateTargetShare = max(
            catchUpTarget,
            clamp(
                aggregate(tunings.map { $0.bidding.blindDesperateTargetShare }, method: method),
                to: 0.15...0.95
            )
        )

        var trumpSelection = template.trumpSelection
        trumpSelection.cardBasePower = aggregate(tunings.map { $0.trumpSelection.cardBasePower }, method: method)
        trumpSelection.minimumPowerToDeclareTrump = aggregate(
            tunings.map { $0.trumpSelection.minimumPowerToDeclareTrump },
            method: method
        )
        trumpSelection.playerChosenPairBonus = aggregate(tunings.map { $0.trumpSelection.playerChosenPairBonus }, method: method)
        trumpSelection.lengthBonusPerExtraCard = aggregate(tunings.map { $0.trumpSelection.lengthBonusPerExtraCard }, method: method)
        trumpSelection.densityBonusWeight = aggregate(tunings.map { $0.trumpSelection.densityBonusWeight }, method: method)
        trumpSelection.sequenceBonusWeight = aggregate(tunings.map { $0.trumpSelection.sequenceBonusWeight }, method: method)
        trumpSelection.controlBonusWeight = aggregate(tunings.map { $0.trumpSelection.controlBonusWeight }, method: method)
        trumpSelection.jokerSynergyBase = aggregate(tunings.map { $0.trumpSelection.jokerSynergyBase }, method: method)
        trumpSelection.jokerSynergyControlWeight = aggregate(tunings.map { $0.trumpSelection.jokerSynergyControlWeight }, method: method)
        let runtimePolicy = aggregateRuntimePolicy(
            tunings.map(\.runtimePolicy),
            difficulty: template.difficulty,
            method: method
        )

        return BotTuning(
            difficulty: template.difficulty,
            turnStrategy: turn,
            bidding: bidding,
            trumpSelection: trumpSelection,
            runtimePolicy: runtimePolicy,
            timing: template.timing
        )
    }

    private static func aggregateRuntimePolicy(
        _ policies: [BotRuntimePolicy],
        difficulty: BotDifficulty,
        method: EnsembleMethod
    ) -> BotRuntimePolicy {
        guard !policies.isEmpty else {
            return BotRuntimePolicy.preset(for: difficulty)
        }
        let baseline = BotRuntimePolicy.preset(for: difficulty)
        let patches = policies.map {
            BotSelfPlayEvolutionEngine.runtimePolicyPatch(
                from: $0,
                relativeTo: baseline
            )
        }
        let aggregatedPatch = BotSelfPlayEvolutionEngine.RuntimePolicyEvolutionPatch(
            rankingMatchCatchUpScale: aggregate(
                patches.map(\.rankingMatchCatchUpScale),
                method: method
            ),
            rankingPremiumScale: aggregate(
                patches.map(\.rankingPremiumScale),
                method: method
            ),
            rankingPenaltyAvoidScale: aggregate(
                patches.map(\.rankingPenaltyAvoidScale),
                method: method
            ),
            jokerDeclarationScale: aggregate(
                patches.map(\.jokerDeclarationScale),
                method: method
            ),
            rolloutActivationScale: aggregate(
                patches.map(\.rolloutActivationScale),
                method: method
            ),
            rolloutAdjustmentScale: aggregate(
                patches.map(\.rolloutAdjustmentScale),
                method: method
            ),
            endgameActivationScale: aggregate(
                patches.map(\.endgameActivationScale),
                method: method
            ),
            endgameAdjustmentScale: aggregate(
                patches.map(\.endgameAdjustmentScale),
                method: method
            ),
            opponentPressureScale: aggregate(
                patches.map(\.opponentPressureScale),
                method: method
            ),
            phaseRankingScale: aggregate(
                patches.map(\.phaseRankingScale),
                method: method
            ),
            phaseRolloutScale: aggregate(
                patches.map(\.phaseRolloutScale),
                method: method
            ),
            phaseJokerScale: aggregate(
                patches.map(\.phaseJokerScale),
                method: method
            ),
            phaseBlindScale: aggregate(
                patches.map(\.phaseBlindScale),
                method: method
            )
        )
        return aggregatedPatch.apply(to: baseline)
    }

    private static func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        return values.reduce(0.0, +) / Double(values.count)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    private static func aggregate(_ values: [Double], method: EnsembleMethod) -> Double {
        switch method {
        case .mean:
            return average(values)
        case .median:
            return median(values)
        }
    }

    private static func aggregateInt(_ values: [Int], method: EnsembleMethod) -> Int {
        Int(aggregate(values.map(Double.init), method: method).rounded())
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.6f", value)
    }

    private static func fmtDuration(_ seconds: Double?) -> String {
        guard let seconds else { return "--:--:--" }
        let clamped = max(0, Int(seconds.rounded()))
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d:%02d", hours, minutes, secs)
    }

    private static func value(
        after flag: String,
        in arguments: [String],
        at index: inout Int
    ) throws -> String {
        let nextIndex = index + 1
        guard arguments.indices.contains(nextIndex) else {
            throw RunnerError.message("Missing value for \(flag)")
        }
        index = nextIndex
        return arguments[nextIndex]
    }

    private static func parseDifficulty(_ rawValue: String) throws -> BotDifficulty {
        guard let difficulty = BotDifficulty(rawValue: rawValue) else {
            throw RunnerError.message("Invalid difficulty: \(rawValue) (use easy|normal|hard)")
        }
        return difficulty
    }

    private static func parseInt(
        _ rawValue: String,
        flag: String,
        minimum: Int
    ) throws -> Int {
        guard let value = Int(rawValue), value >= minimum else {
            throw RunnerError.message("Invalid integer for \(flag): \(rawValue)")
        }
        return value
    }

    private static func parseUInt64(
        _ rawValue: String,
        flag: String
    ) throws -> UInt64 {
        guard let value = UInt64(rawValue) else {
            throw RunnerError.message("Invalid uint64 for \(flag): \(rawValue)")
        }
        return value
    }

    private static func parseDouble(
        _ rawValue: String,
        flag: String,
        minimum: Double,
        maximum: Double? = nil
    ) throws -> Double {
        guard let value = Double(rawValue), value >= minimum else {
            throw RunnerError.message("Invalid decimal for \(flag): \(rawValue)")
        }
        if let maximum, value > maximum {
            throw RunnerError.message("Invalid decimal for \(flag): \(rawValue)")
        }
        return value
    }

    private static func parseBool(
        _ rawValue: String,
        flag: String
    ) throws -> Bool {
        switch rawValue {
        case "true":
            return true
        case "false":
            return false
        default:
            throw RunnerError.message("Invalid boolean for \(flag): \(rawValue) (use true|false)")
        }
    }

    private static func parseSeedList(
        _ rawValue: String,
        flag: String
    ) throws -> [UInt64] {
        let values = rawValue.split(separator: ",", omittingEmptySubsequences: false)
        guard !values.isEmpty else {
            throw RunnerError.message("Invalid seed list for \(flag): \(rawValue)")
        }
        let parsed = try values.map { seed in
            guard let value = UInt64(seed) else {
                throw RunnerError.message("Invalid seed list for \(flag): \(rawValue)")
            }
            return value
        }
        return parsed
    }

    private static func parseEnum<T: RawRepresentable>(
        _ type: T.Type,
        value rawValue: String,
        flag: String
    ) throws -> T where T.RawValue == String {
        guard let parsed = T(rawValue: rawValue) else {
            throw RunnerError.message("Invalid value for \(flag): \(rawValue)")
        }
        return parsed
    }

    private static func parseMaxParallelEvaluations(
        _ rawValue: String,
        flag: String
    ) throws -> BotTuning.SelfPlayEvolutionConfig.MaxParallelEvaluations {
        switch rawValue.lowercased() {
        case "1": return .one
        case "2": return .two
        case "4": return .four
        case "auto": return .auto
        default:
            throw RunnerError.message("Invalid value for \(flag): \(rawValue). Use 1, 2, 4, or auto.")
        }
    }

    private static func clamp(
        _ value: Double,
        to range: ClosedRange<Double>
    ) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func writeToStderr(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        FileHandle.standardError.write(data)
    }
}
