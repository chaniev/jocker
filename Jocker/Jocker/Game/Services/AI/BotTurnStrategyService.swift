//
//  BotTurnStrategyService.swift
//  Jocker
//
//  Created by Codex on 15.02.2026.
//

import Foundation

/// Сервис выбора карты и режима розыгрыша джокера для хода бота.
final class BotTurnStrategyService {
    struct BotTurnDecisionContext {
        let handCards: [Card]
        let trick: BotTurnCardHeuristicsService.TrickSnapshot
        let trump: Suit?
        let bid: Int?
        let tricksTaken: Int?
        let cardsInRound: Int?
        let playerCount: Int?
        let isBlind: Bool
        let matchContext: BotMatchContext?
        let roundState: BotMatchContext.RoundSnapshot?
        let actingPlayerIndex: Int?
        let completedTricksInRound: [[PlayedTrickCard]]

        let blockHistory: [[RoundResult]]

        init(
            handCards: [Card],
            trick: BotTurnCardHeuristicsService.TrickSnapshot,
            trump: Suit?,
            bid: Int?,
            tricksTaken: Int?,
            cardsInRound: Int?,
            playerCount: Int?,
            isBlind: Bool = false,
            matchContext: BotMatchContext? = nil,
            roundState: BotMatchContext.RoundSnapshot? = nil,
            actingPlayerIndex: Int? = nil,
            completedTricksInRound: [[PlayedTrickCard]] = [],
            blockHistory: [[RoundResult]] = []
        ) {
            self.blockHistory = blockHistory
            self.handCards = handCards
            self.trick = trick
            self.trump = trump
            self.bid = bid
            self.tricksTaken = tricksTaken
            self.cardsInRound = cardsInRound
            self.playerCount = playerCount
            self.isBlind = isBlind
            self.matchContext = matchContext
            self.roundState = roundState
            self.actingPlayerIndex = actingPlayerIndex
            self.completedTricksInRound = completedTricksInRound
        }
    }

    private struct ResolvedDecisionContext {
        let request: BotTurnDecisionContext
        let trick: BotTurnCardHeuristicsService.TrickSnapshot
        let legalCards: [Card]
        let resolvedCardsInRound: Int
        let currentTricks: Int
        let targetBid: Int

        var shouldChaseTrick: Bool {
            return currentTricks < targetBid
        }
    }

    private let endgameSearch: BotEndgameSearch?
    private let tuning: BotTuning
    private let cardHeuristics: BotTurnCardHeuristicsService
    private let roundProjection: BotTurnRoundProjectionService
    private let candidateRanking: BotTurnCandidateRankingService
    private let candidateEvaluator: BotTurnCandidateEvaluatorService

    init(tuning: BotTuning = BotTuning(difficulty: .hard)) {
        let cardHeuristics = BotTurnCardHeuristicsService(tuning: tuning)
        let roundProjection = BotTurnRoundProjectionService(tuning: tuning)
        let candidateRanking = BotTurnCandidateRankingService(tuning: tuning)
        self.endgameSearch = tuning.endgameSearchSeed != nil && tuning.difficulty == .hard ? .init(tuning: tuning) : nil
        self.tuning = tuning
        self.cardHeuristics = cardHeuristics
        self.roundProjection = roundProjection
        self.candidateRanking = candidateRanking
        self.candidateEvaluator = BotTurnCandidateEvaluatorService(
            runtimePolicy: tuning.runtimePolicy,
            cardHeuristics: cardHeuristics,
            roundProjection: roundProjection,
            candidateRanking: candidateRanking
        )
    }

    func makeTurnDecision(
        handCards: [Card],
        trickNode: TrickNode,
        trump: Suit?,
        bid: Int?,
        tricksTaken: Int?,
        cardsInRound: Int? = nil,
        playerCount: Int? = nil,
        isBlind: Bool = false,
        matchContext: BotMatchContext? = nil,
        roundState: BotMatchContext.RoundSnapshot? = nil,
        actingPlayerIndex: Int? = nil,
        completedTricksInRound: [[PlayedTrickCard]] = []
    ) -> (card: Card, jokerDecision: JokerPlayDecision)? {
        return makeTurnDecision(
            context: .init(
                handCards: handCards,
                trick: .init(trickNode: trickNode),
                trump: trump,
                bid: bid,
                tricksTaken: tricksTaken,
                cardsInRound: cardsInRound,
                playerCount: playerCount,
                isBlind: isBlind,
                matchContext: matchContext,
                roundState: roundState,
                actingPlayerIndex: actingPlayerIndex,
                completedTricksInRound: completedTricksInRound
            )
        )
    }

    func makeTurnDecision(
        context: BotTurnDecisionContext,
        recordSearch: ((BotEndgameSearch.Estimate, BotTurnCandidateRankingService.Move) -> Void)? = nil,
        recordStockSearch: (([BotTurnCandidateRankingService.Move]) -> Void)? = nil
    ) -> (card: Card, jokerDecision: JokerPlayDecision)? {
        guard let resolvedContext = resolveDecisionContext(context) else { return nil }

        if let playerCount = context.playerCount ?? context.matchContext?.playerCount, playerCount != 4 {
            return self.firstLegalMove(in: resolvedContext)
        }

        let search = (context.handCards.count <= 3 && context.matchContext?.gameMode == .freeForAll
                      && context.matchContext?.playerCount == 4) ? self.endgameSearch : nil
        let moves = search?.actions(hand: context.handCards, trick: context.trick.playedCards, trump: context.trump) ?? []
        if moves.count == 1 { return (moves[0].card, moves[0].decision) }

        if let bestMove = candidateEvaluator.bestMove(
            context: .init(
                legalCards: resolvedContext.legalCards,
                handCards: resolvedContext.request.handCards,
                trick: resolvedContext.trick,
                trump: resolvedContext.request.trump,
                targetBid: resolvedContext.targetBid,
                currentTricks: resolvedContext.currentTricks,
                cardsInRound: resolvedContext.resolvedCardsInRound,
                playerCount: resolvedContext.request.playerCount,
                isBlind: resolvedContext.request.isBlind,
                matchContext: resolvedContext.request.matchContext,
                roundState: resolvedContext.request.roundState,
                actingPlayerIndex: resolvedContext.request.actingPlayerIndex,
                completedTricksInRound: resolvedContext.request.completedTricksInRound
            ), recordSearch: recordStockSearch
        ) {
            let stock = BotTurnCandidateRankingService.Move(card: bestMove.card, decision: bestMove.jokerDecision)
            if let search, let seed = self.tuning.endgameSearchSeed,
               let estimate = search.estimate(context, moves: moves, baseline: stock, seed: seed) {
                recordSearch?(estimate, stock)
                let best = moves[estimate.chosen]
                return (best.card, best.decision)
            }
            return bestMove
        }

        return self.firstLegalMove(in: resolvedContext)
    }

    private func firstLegalMove(in resolvedContext: ResolvedDecisionContext) -> (card: Card, jokerDecision: JokerPlayDecision) {
        let fallbackCard = resolvedContext.legalCards[0]
        let fallbackDecision = fallbackCard.isJoker
            ? cardHeuristics.candidateDecisions(
                for: fallbackCard,
                trick: resolvedContext.trick,
                shouldChaseTrick: resolvedContext.shouldChaseTrick
            ).first ?? .defaultNonLead
            : .defaultNonLead
        return (fallbackCard, fallbackDecision)
    }

    private func resolveDecisionContext(
        _ context: BotTurnDecisionContext
    ) -> ResolvedDecisionContext? {
        guard !context.handCards.isEmpty else { return nil }

        let legalCards = context.handCards.filter { candidate in
            context.trick.canPlayCard(
                candidate,
                fromHand: context.handCards,
                trump: context.trump
            )
        }
        guard !legalCards.isEmpty else { return nil }

        let resolvedCardsInRound = max(
            context.handCards.count,
            context.cardsInRound ?? context.handCards.count
        )
        let currentTricks = max(0, context.tricksTaken ?? 0)
        let targetBid = roundProjection.normalizedBid(
            bid: context.bid,
            handCards: context.handCards,
            cardsInRound: resolvedCardsInRound,
            trump: context.trump
        )

        return ResolvedDecisionContext(
            request: context,
            trick: context.trick,
            legalCards: legalCards,
            resolvedCardsInRound: resolvedCardsInRound,
            currentTricks: currentTricks,
            targetBid: targetBid
        )
    }
}
