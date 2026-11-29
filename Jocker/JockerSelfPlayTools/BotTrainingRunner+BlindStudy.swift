import Foundation

extension BotTrainingRunner {
    struct BlindPosition: Encodable {
        let round, dealer: Int
        let totals: [Int]
        let prior: [Int?]
        let premiumCandidates: [Bool]
        let stock, chosen: Int?
        let options: [BotBlindBidSearch.Alternative]
    }

    struct DeclarationStudyMatch<Position: Encodable>: Encodable {
        let seed, searchSeed: UInt64
        let seat, schedule, samples: Int
        let table: [BotDifficulty]
        let arm, model: String
        let finalScores: [Int]
        let accuracy: Double?
        let positions: [Position]
    }

    static func runBlindStudy(_ args: [String]) throws {
        guard args.count == 7, ["stock", "search"].contains(args[0]), let seed = UInt64(args[1]),
              let inner = UInt64(args[2]), let seat = Int(args[3]), (0..<4).contains(seat),
              ["hard", "mixed"].contains(args[4]), ["trace", "quiet"].contains(args[5]) else {
            throw RunnerError.message("Usage: --blind-study stock|search MATCH_SEED SEARCH_SEED SEAT hard|mixed trace|quiet OUTPUT.json")
        }
        var table = Array(repeating: BotDifficulty.hard, count: 4)
        if args[4] == "mixed" {
            table[(seat + 2) % 4] = .normal
            table[(seat + 3) % 4] = .easy
        }
        var tunings = table.map(BotTuning.live(difficulty:))
        for player in table.indices {
            if table[player] == .hard { tunings[player].endgameSearchSeed = inner }
            tunings[player].blindSearchSeed = player == seat && args[0] == "search" ? BotTuning.blindBidSearchSeed(forMatchSeed: inner) : nil
        }
        var positions: [BlindPosition] = []
        let trace = BotSelfPlayEvolutionEngine.BlindTrace(seat: seat) { match, bids, blind, stock, options in
            positions.append(.init(round: match.state.currentRoundInBlock, dealer: match.state.currentDealer,
                totals: match.scores.totalScoresIncludingCurrentBlock,
                prior: bids.indices.map { blind[$0] ? bids[$0] : nil },
                premiumCandidates: match.scores.currentBlockRoundResults.map { $0.allSatisfy(\.bidMatched) },
                stock: stock, chosen: BotBlindBidSearch.choice(options), options: options))
        }
        let run = BotSelfPlayEvolutionEngine.simulateFullMatch(tuningsBySeat: tunings, seed: seed,
                                                               blindTrace: args[5] == "trace" ? trace : nil)
        let result = DeclarationStudyMatch(seed: seed, searchSeed: inner, seat: seat, schedule: BotSelfPlayEvolutionEngine.dealScheduleVersion,
            samples: BotBlindBidSearch.samples, table: table, arm: args[0], model: BotOpenBidModel.modelSHA256,
            finalScores: run.outcome.totalScores, accuracy: run.outcome.bidAccuracyRates[seat], positions: positions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(result).write(to: URL(fileURLWithPath: args[6]), options: .atomic)
    }
}
