import Foundation

extension BotTrainingRunner {
    private struct ParityFixture: Decodable {
        struct Input: Decodable {
            let block: Int
            let round: Int
            let seat: Int
            let dealer: Int
            let scores: [Int]
            let premiumEligible: Bool
            let declarations: [Int?]
            let blind: [Bool]
            let hand: [String]
            let trump: String?
        }

        let observation: Input
        let stock: Int
        let legal: [Int]
        let predictedDelta: [String: Double]
        let choice: Int

        func publicObservation() throws -> BotOpenBidObservation {
            let input = self.observation
            guard let block = GameBlock(rawValue: input.block) else { throw RunnerError.message("Invalid fixture block") }
            let rounds = GameConstants.allBlockDeals(playerCount: 4)[input.block - 1].count
            let context = BotMatchContext(block: block, roundIndexInBlock: input.round, totalRoundsInBlock: rounds,
                totalScores: input.scores, playerIndex: input.seat, dealerIndex: input.dealer, playerCount: 4,
                premium: .init(completedRoundsInBlock: input.round, remainingRoundsInBlock: rounds - input.round,
                              isPremiumCandidateSoFar: input.premiumEligible, isZeroPremiumRelevantInBlock: false,
                              isZeroPremiumCandidateSoFar: false))
            let deck = Suit.allCases.flatMap { suit in Rank.allCases.map { Card.regular(suit: suit, rank: $0) } } + [.joker]
            let hand = try input.hand.map { name -> Card in
                guard let card = deck.first(where: { $0.description == name }) else {
                    throw RunnerError.message("Invalid fixture card " + name)
                }
                return card
            }
            let trump = try input.trump.map { value -> Suit in
                guard let suit = Suit(rawValue: value) else { throw RunnerError.message("Invalid fixture trump") }
                return suit
            }
            return BotOpenBidObservation(hand: hand, trump: trump, context: context,
                bids: input.declarations.map { $0 ?? 0 }, blind: input.blind, answered: input.declarations.map { $0 != nil })
        }
    }

    static func verifyOpenBidParity(_ args: [String]) throws {
        guard args.count == 1 else { throw RunnerError.message("Usage: --open-bid-parity FIXTURES.json") }
        let fixtures = try JSONDecoder().decode([ParityFixture].self, from: Data(contentsOf: URL(fileURLWithPath: args[0])))
        guard !fixtures.isEmpty else { throw RunnerError.message("Empty fixture set") }
        var largestError = 0.0
        var alternatives = 0
        for (index, fixture) in fixtures.enumerated() {
            let obs = try fixture.publicObservation()
            let scores = BotOpenBidModel.ridgeV1.scores(for: obs, stock: fixture.stock)
            guard obs.allowed == fixture.legal, scores.count == fixture.predictedDelta.count,
                  BotOpenBidModel.best(scores, stock: fixture.stock) == fixture.choice else {
                throw RunnerError.message("Decision or mask mismatch at fixture \(index)")
            }
            for bid in fixture.legal {
                guard let actual = scores[bid], let reference = fixture.predictedDelta[String(bid)],
                      abs(actual - reference) <= 1e-8 else {
                    throw RunnerError.message("Score mismatch at fixture \(index), bid \(bid)")
                }
                alternatives += 1
                largestError = max(largestError, abs(actual - reference))
            }
        }
        print("positions=\(fixtures.count) scores=\(alternatives) maxAbsoluteError=\(largestError)")
    }
}
