//
//  BotSelfPlayEvolutionEngine+SimulationBlindBidding.swift
//  Jocker
//
//  Created by Codex on 06.03.2026.
//

import Foundation

extension BotSelfPlayEvolutionEngine {
    struct BiddingRoundOutcome {
        let bids: [Int]
        let maxAllowedBids: [Int]
    }

    static func resolvePreDealBlindContext(
        dealer: Int,
        cardsInRound: Int,
        playerCount: Int,
        biddingServices: [BotBiddingService],
        totalScoresIncludingCurrentBlock: [Int],
        match: SimulationMatch? = nil,
        coverage: DecisionCoverage? = nil
    ) -> PreDealBlindContext {
        var lockedBids = Array(repeating: 0, count: playerCount)
        var blindSelections = Array(repeating: false, count: playerCount)
        var eligibleWhenBehind = Array(repeating: false, count: playerCount)
        var chosenWhenBehind = Array(repeating: false, count: playerCount)
        var eligibleWhenLeading = Array(repeating: false, count: playerCount)
        var chosenWhenLeading = Array(repeating: false, count: playerCount)
        let maxScore = totalScoresIncludingCurrentBlock.max() ?? 0

        for playerIndex in biddingOrder(dealer: dealer, playerCount: playerCount) {
            guard canChooseBlindBid(
                forPlayer: playerIndex,
                dealer: dealer,
                blindSelections: blindSelections
            ) else {
                continue
            }

            let allowedBlindBids = allowedBids(
                forPlayer: playerIndex,
                dealer: dealer,
                cardsInRound: cardsInRound,
                bids: lockedBids,
                playerCount: playerCount
            )
            guard !allowedBlindBids.isEmpty else { continue }

            let playerScore = totalScoresIncludingCurrentBlock.indices.contains(playerIndex)
                ? totalScoresIncludingCurrentBlock[playerIndex]
                : 0
            let isLeading = playerScore == maxScore
            let isBehind = playerScore < maxScore
            if isLeading {
                eligibleWhenLeading[playerIndex] = true
            } else if isBehind {
                eligibleWhenBehind[playerIndex] = true
            }

            let context = match?.context(for: playerIndex)
            func decision(using service: BotBiddingService) -> Int? {
                if let match {
                    let trace = match.blindTrace
                    return service.preDealDecision(for: playerIndex, state: match.state, scores: match.scores,
                        bids: lockedBids, blind: blindSelections, record: trace?.seat == playerIndex ? { stock, options in
                            trace?.record(match, lockedBids, blindSelections, stock, options)
                        } : nil)
                }
                return service.makePreDealBlindBid(
                    playerIndex: playerIndex,
                    dealerIndex: dealer,
                    cardsInRound: cardsInRound,
                    allowedBlindBids: allowedBlindBids,
                    canChooseBlind: true,
                    totalScores: totalScoresIncludingCurrentBlock,
                    matchContext: context
                )
            }
            let blindBid = decision(using: biddingServices[playerIndex])
            coverage?.compare(player: playerIndex, action: "blind", groups: ["blindBid", "openBid", "phaseBlind", "phase"]) {
                decision(using: $0.bid) != blindBid
            }

            guard let blindBid else { continue }
            let resolvedBlindBid = allowedBlindBids.contains(blindBid)
                ? blindBid
                : (allowedBlindBids.first ?? 0)
            blindSelections[playerIndex] = true
            lockedBids[playerIndex] = resolvedBlindBid
            if isLeading {
                chosenWhenLeading[playerIndex] = true
            } else if isBehind {
                chosenWhenBehind[playerIndex] = true
            }
        }

        return PreDealBlindContext(
            lockedBids: lockedBids,
            blindSelections: blindSelections,
            eligibleWhenBehind: eligibleWhenBehind,
            chosenWhenBehind: chosenWhenBehind,
            eligibleWhenLeading: eligibleWhenLeading,
            chosenWhenLeading: chosenWhenLeading
        )
    }

    static func makeBids(
        hands: [[Card]],
        dealer: Int,
        cardsInRound: Int,
        trump: Suit?,
        biddingServices: [BotBiddingService],
        preLockedBids: [Int]? = nil,
        blindSelections: [Bool]? = nil,
        knownOpenBids: [Int?]? = nil,
        match: SimulationMatch? = nil,
        coverage: DecisionCoverage? = nil
    ) -> BiddingRoundOutcome {
        let playerCount = hands.count
        let firstBidder = normalizedPlayerIndex(dealer + 1, playerCount: playerCount)

        let resolvedLockedBids: [Int]
        if let preLockedBids, preLockedBids.count == playerCount {
            resolvedLockedBids = preLockedBids
        } else {
            resolvedLockedBids = Array(repeating: 0, count: playerCount)
        }

        let resolvedBlindSelections: [Bool]
        if let blindSelections, blindSelections.count == playerCount {
            resolvedBlindSelections = blindSelections
        } else {
            resolvedBlindSelections = Array(repeating: false, count: playerCount)
        }

        var answered = resolvedBlindSelections
        var bids = resolvedLockedBids
        var maxAllowedBids = Array(repeating: 0, count: playerCount)

        for step in 0..<playerCount {
            let player = normalizedPlayerIndex(firstBidder + step, playerCount: playerCount)
            let allowed = allowedBids(
                forPlayer: player,
                dealer: dealer,
                cardsInRound: cardsInRound,
                bids: bids,
                playerCount: playerCount
            )
            maxAllowedBids[player] = allowed.max() ?? 0

            if resolvedBlindSelections[player] {
                continue
            }

            if let known = knownOpenBids?[player] {
                precondition(allowed.contains(known))
                bids[player] = known
                answered[player] = true
                continue
            }
            let fallbackBid = allowed.first ?? 0
            let forbiddenBid = dealerForbiddenBid(
                forPlayer: player,
                dealer: dealer,
                cardsInRound: cardsInRound,
                bids: bids,
                playerCount: playerCount
            )

            let start = match?.timedBidSeat == player ? DispatchTime.now().uptimeNanoseconds : nil
            let observation = match?.context(for: player).map {
                BotOpenBidObservation(hand: hands[player], trump: trump, context: $0, bids: bids,
                                      blind: resolvedBlindSelections, answered: answered)
            }
            func decision(using service: BotBiddingService) -> Int {
                if let observation { return service.makeBid(observation: observation) }
                return service.makeBid(hand: hands[player], cardsInRound: cardsInRound, trump: trump,
                                       forbiddenBid: forbiddenBid)
            }
            let baseline = decision(using: biddingServices[player])
            let candidateBid: Int
            if let match, let observation, let choose = match.openBidDecision {
                candidateBid = choose(observation, baseline, match)
            } else {
                candidateBid = baseline
            }
            if let start {
                match?.recordBidTime?(cardsInRound, DispatchTime.now().uptimeNanoseconds - start)
            }
            answered[player] = true
            coverage?.compare(player: player, action: "bid", groups: ["openBid"]) {
                decision(using: $0.bid) != candidateBid
            }

            bids[player] = allowed.contains(candidateBid)
                ? candidateBid
                : fallbackBid
        }

        return BiddingRoundOutcome(
            bids: bids,
            maxAllowedBids: maxAllowedBids
        )
    }

    static func allowedBids(
        forPlayer playerIndex: Int,
        dealer: Int,
        cardsInRound: Int,
        bids: [Int],
        playerCount: Int
    ) -> [Int] {
        return BiddingRules.allowedBids(
            forPlayer: playerIndex,
            dealer: dealer,
            cardsInRound: cardsInRound,
            bids: bids,
            playerCount: playerCount
        )
    }

    static func dealerForbiddenBid(
        forPlayer playerIndex: Int,
        dealer: Int,
        cardsInRound: Int,
        bids: [Int],
        playerCount: Int
    ) -> Int? {
        return BiddingRules.dealerForbiddenBid(
            forPlayer: playerIndex,
            dealer: dealer,
            cardsInRound: cardsInRound,
            bids: bids,
            playerCount: playerCount
        )
    }

    static func canChooseBlindBid(
        forPlayer playerIndex: Int,
        dealer: Int,
        blindSelections: [Bool]
    ) -> Bool {
        return BiddingRules.canChooseBlindBid(
            forPlayer: playerIndex,
            dealer: dealer,
            blindSelections: blindSelections,
            playerCount: blindSelections.count
        )
    }

    static func biddingOrder(dealer: Int, playerCount: Int) -> [Int] {
        return BiddingRules.biddingOrder(
            dealer: dealer,
            playerCount: playerCount
        )
    }

    static func normalizedPlayerIndex(
        _ rawIndex: Int,
        playerCount: Int
    ) -> Int {
        guard playerCount > 0 else { return 0 }
        let remainder = rawIndex % playerCount
        return remainder >= 0 ? remainder : remainder + playerCount
    }
}
