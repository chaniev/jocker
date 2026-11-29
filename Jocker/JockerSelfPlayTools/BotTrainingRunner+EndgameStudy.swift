import Foundation

extension BotTrainingRunner {
    struct EndgamePosition: Encodable {
        let block, round, cards, seat: Int
        let hand, trick: [String]
        let completed: [[String]]
        let trump: String?
        let scores, bids, taken: [Int]
        let blind: [Bool]
        let priorScores: [[Int]]
        let premiumCandidates: [Bool]
        let moves, stockSearch: [String]
        let stock, chosen: String
        let marginSums: [Int]
    }

    struct EndgameMatch: Encodable {
        let seed, searchSeed: UInt64
        let table: [BotDifficulty]
        let seat, schedule, samples: Int
        let arm, model: String
        let finalScores: [Int]
        let accuracy: Double?
        let positions: [EndgamePosition]
    }

    static func runEndgameStudy(_ args: [String]) throws {
        guard args.count == 7, ["stock", "search"].contains(args[0]), let seed = UInt64(args[1]),
              let inner = UInt64(args[2]), let seat = Int(args[3]), (0..<4).contains(seat),
              ["hard", "mixed"].contains(args[4]), ["trace", "quiet"].contains(args[5]) else {
            throw RunnerError.message("Usage: --endgame-study stock|search MATCH_SEED SEARCH_SEED SEAT hard|mixed trace|quiet OUTPUT.json")
        }
        var table = Array(repeating: BotDifficulty.hard, count: 4)
        if args[4] == "mixed" {
            table[(seat + 2) % 4] = .normal
            table[(seat + 3) % 4] = .easy
        }
        var tunings = table.map(BotTuning.live(difficulty:))
        for player in table.indices {
            // JCR-019 predates the blind-bid rollout. Keep its registered control reproducible.
            tunings[player].blindSearchSeed = nil
            tunings[player].endgameSearchSeed = player == seat && args[0] == "search" ? inner : nil
        }
        var positions: [EndgamePosition] = []
        func describe(_ move: BotEndgameSearch.Move) -> String {
            guard move.card.isJoker else { return move.card.description }
            return "\(move.card.description) \(move.decision.style) \(String(describing: move.decision.leadDeclaration))"
        }
        func play(_ card: PlayedTrickCard) -> String {
            "\(card.playerIndex) " + describe(.init(card: card.card, decision: .init(style: card.jokerPlayStyle,
                                                                                    leadDeclaration: card.jokerLeadDeclaration)))
        }
        let trace = BotSelfPlayEvolutionEngine.TurnTrace(seat: seat) { request, estimate, stock, searched in
            guard let context = request.matchContext, let round = request.roundState else { return }
            let moves = estimate.moves.map(describe)
            positions.append(.init(block: context.blockNumber, round: context.roundIndexInBlock,
                cards: request.cardsInRound!, seat: seat, hand: request.handCards.map(\.description),
                trick: request.trick.playedCards.map(play), completed: request.completedTricksInRound.map { $0.map(play) },
                trump: request.trump?.rawValue, scores: context.totalScores, bids: round.bids, taken: round.tricksTaken,
                blind: round.isBlindBid, priorScores: request.blockHistory.map { $0.map(\.score) },
                premiumCandidates: request.blockHistory.map { $0.allSatisfy(\.bidMatched) },
                moves: moves, stockSearch: searched.map(describe), stock: describe(stock), chosen: moves[estimate.chosen],
                marginSums: estimate.margins))
        }
        let run = BotSelfPlayEvolutionEngine.simulateFullMatch(tuningsBySeat: tunings, seed: seed,
                                                               turnTrace: args[5] == "trace" ? trace : nil)
        let match = EndgameMatch(seed: seed, searchSeed: inner, table: table, seat: seat,
            schedule: BotSelfPlayEvolutionEngine.dealScheduleVersion, samples: BotEndgameSearch.samples,
            arm: args[0], model: BotOpenBidModel.modelSHA256, finalScores: run.outcome.totalScores,
            accuracy: run.outcome.bidAccuracyRates[seat], positions: positions)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(match).write(to: URL(fileURLWithPath: args[6]), options: .atomic)
    }
}
