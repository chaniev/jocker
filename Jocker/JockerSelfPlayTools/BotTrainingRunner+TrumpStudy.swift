import Foundation

extension BotTrainingRunner {
    struct TrumpPosition: Encodable {
        let block, round, dealer: Int
        let totals: [Int]
        let hand, suits: [String]
        let locked: [Int?]
        let stock, chosen: String?
        let margins: [Int] // No trump, followed by Suit.allCases.
    }

    static func runTrumpStudy(_ args: [String]) throws {
        guard args.count == 7, ["stock", "search"].contains(args[0]), let seed = UInt64(args[1]),
              let inner = UInt64(args[2]), let seat = Int(args[3]), (0..<4).contains(seat),
              ["hard", "mixed"].contains(args[4]), ["trace", "quiet"].contains(args[5]) else {
            throw RunnerError.message("Usage: --trump-study stock|search MATCH_SEED SEARCH_SEED SEAT hard|mixed trace|quiet OUTPUT.json")
        }
        var table = Array(repeating: BotDifficulty.hard, count: 4)
        if args[4] == "mixed" {
            table[(seat + 2) % 4] = .normal
            table[(seat + 3) % 4] = .easy
        }
        var tunings = table.map(BotTuning.live(difficulty:))
        for player in table.indices {
            if table[player] == .hard {
                tunings[player].endgameSearchSeed = inner
                tunings[player].blindSearchSeed = BotTuning.blindBidSearchSeed(forMatchSeed: inner)
            }
            tunings[player].trumpSearchSeed = player == seat && args[0] == "search" ? inner ^ 0xBC21 : nil
        }
        var positions: [TrumpPosition] = []
        let trace: BotSelfPlayEvolutionEngine.TrumpTrace = { match, hand, locked, stock, chosen, options in
            positions.append(.init(block: match.state.currentBlock.rawValue, round: match.state.currentRoundInBlock,
                dealer: match.state.currentDealer, totals: match.scores.totalScoresIncludingCurrentBlock,
                hand: hand.map(\.description), suits: hand.compactMap { $0.suit?.rawValue }, locked: locked,
                stock: stock?.rawValue, chosen: chosen?.rawValue, margins: options.map(\.margin)))
        }
        let run = BotSelfPlayEvolutionEngine.simulateFullMatch(tuningsBySeat: tunings, seed: seed,
                                                               trumpTrace: args[5] == "trace" ? trace : nil)
        let result = DeclarationStudyMatch(seed: seed, searchSeed: inner, seat: seat, schedule: BotSelfPlayEvolutionEngine.dealScheduleVersion,
            samples: BotTrumpSearch.samples, table: table, arm: args[0], model: BotOpenBidModel.modelSHA256,
            finalScores: run.outcome.totalScores, accuracy: run.outcome.bidAccuracyRates[seat], positions: positions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(result).write(to: URL(fileURLWithPath: args[6]), options: .atomic)
    }
}
