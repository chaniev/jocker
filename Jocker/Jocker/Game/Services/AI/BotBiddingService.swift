//
//  BotBiddingService.swift
//  Jocker
//
//  Created by Codex on 15.02.2026.
//

import Foundation

/// Фасад авто-заказа взяток для бота.
/// Делегирует обычный bid selection и blind bidding в отдельные policy/services.
final class BotBiddingService {
    private let blindSearchSeed: UInt64?
    private let blindSearch: BotBlindBidSearch?
    private let openBidModel: BotOpenBidModel?
    private let bidSelectionService: BotBidSelectionService
    private let blindBidPolicy: BotBlindBidPolicy

    init(tuning: BotTuning = BotTuning(difficulty: .hard)) {
        self.blindSearchSeed = tuning.difficulty == .hard ? tuning.blindSearchSeed : nil
        self.blindSearch = self.blindSearchSeed == nil ? nil : BotBlindBidSearch(tuning: tuning)
        self.openBidModel = tuning.difficulty == .hard ? tuning.openBidModel : nil
        let handStrengthModel = BotHandStrengthModel(tuning: tuning)
        let biddingPolicy = tuning.runtimePolicy.bidding
        let blindMonteCarloEstimator = BotBlindBidMonteCarloEstimator(
            policy: biddingPolicy.blindMonteCarlo,
            handStrengthModel: handStrengthModel
        )

        self.bidSelectionService = BotBidSelectionService(
            policy: biddingPolicy.bidSelection,
            handStrengthModel: handStrengthModel
        )
        self.blindBidPolicy = BotBlindBidPolicy(
            tuning: tuning.bidding,
            policy: biddingPolicy.blindPolicy,
            monteCarloEstimator: blindMonteCarloEstimator
        )
    }

    func makeBid(observation: BotOpenBidObservation) -> Int {
        let stock = self.makeBid(hand: observation.hand, cardsInRound: observation.hand.count, trump: observation.trump,
                     forbiddenBid: observation.forbidden, matchContext: observation.context)
        guard let model = self.openBidModel, observation.context.gameMode == .freeForAll,
              observation.context.playerCount == 4, observation.hasCompletePublicInput,
              observation.declarations[observation.context.playerIndex] == .pending else { return stock }
        return model.bid(for: observation, stock: stock)
    }

    func makeBid(
        hand: [Card],
        cardsInRound: Int,
        trump: Suit?,
        forbiddenBid: Int?,
        matchContext: BotMatchContext? = nil
    ) -> Int {
        let tableContext = matchContext?.playerCount == 4 ? matchContext : nil
        return self.bidSelectionService.makeBid(
            hand: hand,
            cardsInRound: cardsInRound,
            trump: trump,
            forbiddenBid: forbiddenBid,
            matchContext: tableContext
        )
    }

    func preDealDecision(for player: Int, state: GameState, scores: ScoreManager, bids: [Int], blind: [Bool],
                         record: ((Int?, [BotBlindBidSearch.Alternative]) -> Void)? = nil) -> Int? {
        guard state.currentBlock == .fourth, state.canChooseBlindBid(forPlayer: player, blindSelections: blind) else {
            return nil
        }
        let allowed = state.allowedBids(forPlayer: player, bids: bids)
        func stock() -> Int? {
            let context = BotMatchContextBuilder.build(gameState: state, scoreManager: scores,
                                                       playerIndex: player, playerCount: state.playerCount)
            return self.makePreDealBlindBid(playerIndex: player, dealerIndex: state.currentDealer,
                cardsInRound: state.currentCardsPerPlayer, allowedBlindBids: allowed, canChooseBlind: true,
                totalScores: scores.totalScoresIncludingCurrentBlock, matchContext: context)
        }
        guard let search = self.blindSearch, let seed = self.blindSearchSeed, state.gameMode == .freeForAll,
              state.playerCount == 4, bids.count == 4, blind.count == 4, !allowed.isEmpty,
              scores.currentBlockRoundResults.allSatisfy({ $0.count == state.currentRoundInBlock }) else {
            return stock()
        }
        let options = search.estimates(seat: player, dealer: state.currentDealer, round: state.currentRoundInBlock,
            allowed: allowed, bids: bids, blind: blind, scores: scores, seed: seed)
        if let record { record(stock(), options) }
        return BotBlindBidSearch.choice(options)
    }

    /// Решение бота о ставке «в тёмную» до раздачи.
    ///
    /// - Returns: значение blind-ставки или `nil`, если бот выбирает открытую ставку.
    func makePreDealBlindBid(
        playerIndex: Int,
        dealerIndex: Int,
        cardsInRound: Int,
        allowedBlindBids: [Int],
        canChooseBlind: Bool,
        totalScores: [Int],
        matchContext: BotMatchContext? = nil
    ) -> Int? {
        guard totalScores.count == 4 else { return nil }
        return self.blindBidPolicy.makePreDealBlindBid(
            playerIndex: playerIndex,
            dealerIndex: dealerIndex,
            cardsInRound: cardsInRound,
            allowedBlindBids: allowedBlindBids,
            canChooseBlind: canChooseBlind,
            totalScores: totalScores,
            matchContext: matchContext
        )
    }
}
