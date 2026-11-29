import Foundation

extension BotTrainingRunner {
    enum OpenBidMode: String, Codable {
        case baseline, teacher, label, student
    }

    struct OpenBidSample: Codable {
        let block: Int
        let round: Int
        let hand: [String]
        let trump: String?
        let dealer: Int
        let declarations: [Int?]
        let blind: [Bool]
        let scores: [Int]
        let premiumEligible: Bool
        let estimate: BotSelfPlayEvolutionEngine.OpenBidTeacher.Estimate
        var actualTricks: Int?
    }

    struct StudentSnapshot: Codable, Equatable {
        let model: BotOpenBidModel
        let features: Int
        let modelSHA256: String
        let weightsSHA256: String

        static let ridgeV1 = Self(model: .ridgeV1, features: BotOpenBidModel.featureVersion,
                                  modelSHA256: BotOpenBidModel.modelSHA256, weightsSHA256: BotOpenBidModel.weightsSHA256)
    }

    struct BidTime: Codable {
        let cards: Int
        let nanoseconds: UInt64
    }

    private static func openBidTunings(_ table: [BotDifficulty], seat: Int, student: StudentSnapshot?) -> [BotTuning] {
        var tunings = table.map { BotTuning(difficulty: $0) }
        tunings[seat].openBidModel = student?.model
        return tunings
    }

    struct OpenBidRun: Codable {
        let version: Int
        let scheduleVersion: Int
        let sourceCommit: String
        let mode: OpenBidMode
        let seed: UInt64
        let teacherSeed: UInt64
        let seat: Int
        let table: [BotDifficulty]
        let rollouts: Int
        let samples: [OpenBidSample]
        let finalScores: [Int]
        let student: StudentSnapshot?
        let bidTimes: [BidTime]?
        let elapsedSeconds: Double
    }

    /// Replays immutable bids through ordinary game rules to recover the full training diagnostics.
    static func replayOpenBidFitness(_ args: [String]) throws {
        guard let output = args.first, args.count > 1 else {
            throw RunnerError.message("Usage: --open-bid-replay OUTPUT.json MATCH.json [MATCH.json ...]")
        }
        var accumulator = BotSelfPlayEvolutionEngine.FitnessAccumulator()
        for input in args.dropFirst() {
            try autoreleasepool {
                let data = try Data(contentsOf: URL(fileURLWithPath: input))
                let match = try JSONDecoder().decode(OpenBidRun.self, from: data)
                guard [1, 2].contains(match.version),
                      match.student == (match.mode == .student ? StudentSnapshot.ridgeV1 : nil), match.scheduleVersion == BotSelfPlayEvolutionEngine.dealScheduleVersion,
                      match.table.count == 4, match.table.indices.contains(match.seat) else {
                    throw RunnerError.message("Incompatible open-bid recording at " + input)
                }
                var index = 0
                var consistent = true
                let run = BotSelfPlayEvolutionEngine.simulateFullMatch(
                    tuningsBySeat: self.openBidTunings(match.table, seat: match.seat, student: match.student), seed: match.seed,
                    openBidDecision: { observation, baseline, _ in
                    guard match.mode == .teacher || match.mode == .label, observation.context.playerIndex == match.seat else { return baseline }
                    guard match.samples.indices.contains(index) else {
                        consistent = false
                        return baseline
                    }
                    let sample = match.samples[index]
                    let bid = match.mode == .teacher ? sample.estimate.chosen : baseline
                    index += 1
                    consistent = consistent && sample.block == observation.context.blockNumber
                        && sample.round == observation.context.roundIndexInBlock && sample.estimate.baseline == baseline
                        && sample.hand == observation.hand.map(\.description)
                        && sample.declarations == observation.declarations.map(\.value) && observation.allowed.contains(bid)
                    return bid
                })
                guard consistent, index == match.samples.count, run.outcome.totalScores == match.finalScores else {
                    throw RunnerError.message("Open-bid replay diverged at " + input)
                }
                accumulator.append(run, seat: match.seat)
            }
        }
        let fitness = accumulator.makeBreakdown(fitnessScoring: .init(config: .init()))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(fitness).write(to: URL(fileURLWithPath: output), options: .atomic)
    }

    static func runOpenBidStudy(_ args: [String]) throws {
        guard args.count == 7, let mode = OpenBidMode(rawValue: args[0]),
              let seed = UInt64(args[1]), let teacherSeed = UInt64(args[2]),
              let seat = Int(args[3]), (0..<4).contains(seat),
              ["hard", "mixed"].contains(args[4]), let count = Int(args[5]), count > 0 else {
            throw RunnerError.message("Usage: --open-bid-study baseline|teacher|student|label MATCH_SEED TEACHER_SEED SEAT hard|mixed ROLLOUTS OUTPUT.json")
        }
        var table = Array(repeating: BotDifficulty.hard, count: 4)
        if args[4] == "mixed" {
            table[(seat + 2) % 4] = .normal
            table[(seat + 3) % 4] = .easy
        }
        let teacher = BotSelfPlayEvolutionEngine.OpenBidTeacher(seed: teacherSeed, rollouts: count)
        let start = ProcessInfo.processInfo.systemUptime
        var samples: [OpenBidSample] = []
        var ledger: ScoreManager?
        let student: StudentSnapshot? = mode == .student ? .ridgeV1 : nil
        var times: [BidTime] = []
        let run = BotSelfPlayEvolutionEngine.simulateFullMatch(
            tuningsBySeat: self.openBidTunings(table, seat: seat, student: student),
            seed: seed, timedBidSeat: seat, recordBidTime: { times.append(BidTime(cards: $0, nanoseconds: $1)) }) { observation, baseline, match in
                guard mode == .teacher || mode == .label, observation.context.playerIndex == seat else { return baseline }
                ledger = match.scores
                let estimate = teacher.estimate(observation, baseline: baseline, match: match)
                samples.append(OpenBidSample(block: observation.context.blockNumber, round: observation.context.roundIndexInBlock,
                    hand: observation.hand.map(\.description), trump: observation.trump?.rawValue, dealer: observation.context.dealerIndex,
                    declarations: observation.declarations.map(\.value),
                    blind: observation.declarations.map { if case .blind = $0 { return true }; return false },
                    scores: observation.context.totalScores, premiumEligible: observation.context.premium?.isPremiumCandidateSoFar ?? false,
                    estimate: estimate))
                return mode == .teacher ? estimate.chosen : baseline
            }
        for index in samples.indices {
            let sample = samples[index]
            samples[index].actualTricks = ledger?.completedBlocks[sample.block - 1].roundResults[seat][sample.round].tricksTaken
        }
        let result = OpenBidRun(version: 2, scheduleVersion: BotSelfPlayEvolutionEngine.dealScheduleVersion,
            sourceCommit: ProcessInfo.processInfo.environment["JOCKER_SOURCE_COMMIT"] ?? "unknown",
            mode: mode, seed: seed, teacherSeed: teacherSeed, seat: seat, table: table, rollouts: count,
            samples: samples, finalScores: run.outcome.totalScores, student: student, bidTimes: times,
            elapsedSeconds: ProcessInfo.processInfo.systemUptime - start)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(result).write(to: URL(fileURLWithPath: args[6]), options: .atomic)
    }
}
