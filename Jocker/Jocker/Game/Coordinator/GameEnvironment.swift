//
//  GameEnvironment.swift
//  Jocker
//
//  Created by Codex on 04.03.2026.
//

import Foundation

/// Dependency container for `GameScene` infrastructure and service factories.
struct GameEnvironment {
    let makeCoordinator: () -> GameSceneCoordinator
    let makeGameStatisticsStore: () -> GameStatisticsStore
    let makeDealHistoryStore: () -> DealHistoryStore
    let makeDealHistoryExportService: () -> DealHistoryExportService
    let makeBotTuning: (BotDifficulty) -> BotTuning
    let makeBotBiddingService: (BotTuning) -> BotBiddingService
    let makeBotTrumpSelectionService: (BotTuning) -> BotTrumpSelectionService
    let makeBotTurnService: (BotTuning) -> GameTurnService

    var sessionStore: GameSessionStore? = nil

    static let live = GameEnvironment(
        makeCoordinator: { GameSceneCoordinator() },
        makeGameStatisticsStore: { GamePersistenceRepository.shared.statistics },
        makeDealHistoryStore: { DealHistoryStore() },
        makeDealHistoryExportService: { DealHistoryExportService() },
        makeBotTuning: { difficulty in
            var tuning = BotTuning(difficulty: difficulty)
            if difficulty == .hard { tuning.openBidModel = .ridgeV1 }
            return tuning
        },
        makeBotBiddingService: { BotBiddingService(tuning: $0) },
        makeBotTrumpSelectionService: { BotTrumpSelectionService(tuning: $0) },
        makeBotTurnService: { GameTurnService(tuning: $0) },
        sessionStore: GamePersistenceRepository.shared.sessions
    )
}

