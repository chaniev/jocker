//
//  BotTrumpSelectionServiceTests.swift
//  JockerTests
//
//  Created by Codex on 15.02.2026.
//

import XCTest
@testable import Jocker

final class BotTrumpSelectionServiceTests: XCTestCase {
    /// Тестирует, что бот предпочитает сильную single suit для trump.
    /// Проверяет:
    /// - Рука с 3 diamonds + joker выбирает diamonds
    func testSelectTrump_prefersStrongSingleSuit() {
        let service = BotTrumpSelectionService()
        let hand: [Card] = [
            .regular(suit: .diamonds, rank: .ace),
            .regular(suit: .diamonds, rank: .king),
            .regular(suit: .diamonds, rank: .ten),
            .joker
        ]

        let trump = service.selectTrump(from: hand)

        XCTAssertEqual(trump, .diamonds)
    }

    /// Тестирует, что бот возвращает nil для слабой scattered руки.
    /// Проверяет:
    /// - Рука с разбросанными мелкими картами не выбирает trump
    func testSelectTrump_returnsNilForWeakScatteredHand() {
        let service = BotTrumpSelectionService()
        let hand: [Card] = [
            .regular(suit: .diamonds, rank: .seven),
            .regular(suit: .hearts, rank: .eight),
            .regular(suit: .clubs, rank: .seven),
            .joker
        ]

        let trump = service.selectTrump(from: hand)

        XCTAssertNil(trump)
    }

    /// Тестирует, что бот возвращает nil когда нет regular карт.
    /// Проверяет:
    /// - Рука только с джокерами не выбирает trump
    func testSelectTrump_returnsNilWhenNoRegularCards() {
        let service = BotTrumpSelectionService()
        let hand: [Card] = [.joker, .joker]

        let trump = service.selectTrump(from: hand)

        XCTAssertNil(trump)
    }

    /// Тестирует, что на этапе player choice stage бот предпочитает 2 из 3 same suit.
    /// Проверяет:
    /// - Рука с 2 hearts + 1 club выбирает hearts (с бонусом player choice)
    func testSelectTrump_playerChoiceStageBonus_prefersTwoOfThreeSameSuit() {
        let service = BotTrumpSelectionService()
        let hand: [Card] = [
            .regular(suit: .hearts, rank: .seven),
            .regular(suit: .hearts, rank: .eight),
            .regular(suit: .clubs, rank: .seven)
        ]

        let trump = service.selectTrump(
            from: hand,
            isPlayerChosenTrumpStage: true
        )

        XCTAssertEqual(trump, .hearts)
    }

    /// Тестирует, что без player choice stage bonus та же рука возвращает nil.
    /// Проверяет:
    /// - Рука с 2 hearts + 1 club не выбирает trump (без бонуса)
    func testSelectTrump_withoutPlayerChoiceStageBonus_sameHandReturnsNil() {
        let service = BotTrumpSelectionService()
        let hand: [Card] = [
            .regular(suit: .hearts, rank: .seven),
            .regular(suit: .hearts, rank: .eight),
            .regular(suit: .clubs, rank: .seven)
        ]

        let trump = service.selectTrump(
            from: hand,
            isPlayerChosenTrumpStage: false
        )

        XCTAssertNil(trump)
    }

    /// Тестирует multi-factor sequence и joker synergy для выбора trump.
    /// Проверяет:
    /// - Рука с AKQ spades + joker выбирает spades (control suit)
    func testSelectTrump_multifactorSequenceAndJokerSynergy_prefersControlSuit() {
        let service = BotTrumpSelectionService(tuning: BotTuning(difficulty: .hard))
        let hand: [Card] = [
            .joker,
            .regular(suit: .spades, rank: .ace),
            .regular(suit: .spades, rank: .king),
            .regular(suit: .spades, rank: .queen),
            .regular(suit: .hearts, rank: .ace),
            .regular(suit: .hearts, rank: .seven)
        ]

        let trump = service.selectTrump(from: hand)

        XCTAssertEqual(trump, .spades)
    }

    func testEveryTrumpIncludingNoTrumpUsesOnlyVisibleCards() {
        var tuning = BotTuning.live(difficulty: .hard)
        tuning.trumpSearchSeed = 21
        let service = BotTrumpSelectionService(tuning: tuning)
        let visible: [Card] = [.joker, .regular(suit: .clubs, rank: .ace), .regular(suit: .clubs, rank: .king)]
        let state = GameState(playerCount: 4)
        state.startGame(initialDealerIndex: 3)
        state.restore(players: state.players, block: .fourth, round: 0, dealer: 3, currentPlayer: 0, phase: .bidding)
        let scores = ScoreManager(playerCount: 4)
        var observations: [[BotTrumpSearch.Alternative]] = []
        for hand in [visible, Array(visible.reversed())] {
            _ = service.selectTrump(from: hand, player: 0, state: state, scores: scores,
                bids: [0, 0, 1, 0], blind: [true, false, true, false]) { _, _, options in
                    observations.append(options)
                }
        }
        XCTAssertEqual(observations.count, 2)
        XCTAssertEqual(observations.first?.map(\.suit), [nil] + Suit.allCases.map(Optional.some))
        XCTAssertEqual(observations.first, observations.last)
    }

    func testScopedSearchFallsBackToStockOutsideManualHardFourSeatDecision() {
        let hand: [Card] = [.joker, .regular(suit: .clubs, rank: .ace), .regular(suit: .hearts, rank: .ten)]
        for (difficulty, mode, count, block, seat) in [
            (BotDifficulty.easy, GameMode.freeForAll, 4, GameBlock.second, 0),
            (.normal, .freeForAll, 4, .fourth, 0), (.hard, .pairs, 4, .second, 0),
            (.hard, .freeForAll, 3, .second, 0), (.hard, .freeForAll, 4, .first, 0),
            (.hard, .freeForAll, 4, .third, 0), (.hard, .freeForAll, 4, .second, 1)
        ] {
            let state = GameState(playerCount: count, gameMode: mode)
            state.startGame(initialDealerIndex: count - 1)
            state.restore(players: state.players, block: block, round: 0, dealer: count - 1, currentPlayer: 0, phase: .bidding)
            var tuning = BotTuning.live(difficulty: difficulty)
            tuning.trumpSearchSeed = 21
            let service = BotTrumpSelectionService(tuning: tuning)
            let choice = service.selectTrump(from: hand, player: seat, state: state,
                scores: ScoreManager(playerCount: count, gameMode: mode), bids: Array(repeating: 0, count: count),
                blind: Array(repeating: false, count: count)) { _, _, _ in XCTFail("Unexpected trump search") }
            XCTAssertEqual(choice, service.selectTrump(from: hand, isPlayerChosenTrumpStage: true))
        }
    }
}
