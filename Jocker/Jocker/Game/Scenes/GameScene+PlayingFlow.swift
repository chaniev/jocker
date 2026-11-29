//
//  GameScene+PlayingFlow.swift
//  Jocker
//
//  Created by Codex on 15.02.2026.
//

import SpriteKit

extension GameScene {
    // MARK: - Playing Flow

    func registerTrickWin(for playerIndex: Int, delayBeforeCollection: TimeInterval = 0) {
        guard playerIndex >= 0, playerIndex < playerCount else { return }
        let playedCards = trickNode.playedCards
        let blockIndex = max(0, gameState.currentBlock.rawValue - 1)
        let roundIndex = gameState.currentRoundInBlock
        dealHistoryStore.appendTrick(
            blockIndex: blockIndex,
            roundIndex: roundIndex,
            playedCards: playedCards,
            winnerPlayerIndex: playerIndex
        )

        clearJokerLeadInfo()
        gameState.completeTrick(winner: playerIndex)
        players[playerIndex].incrementTricks()
        coordinator.completeRoundIfNeeded(
            gameState: gameState,
            scoreManager: scoreManager,
            playerCount: playerCount
        )
        resetTrumpStateIfRoundFinished()
        self.flow.stage = self.gameState.phase == .roundEnd ? .roundEnd : .playing
        self.trickNode.clearTrick(
            toPosition: self.players[playerIndex].position,
            delayBeforeCollection: delayBeforeCollection
        ) { [weak self] in
            guard let self else { return }
            self.updateGameInfoLabel()
            self.updateTurnUI(animated: true)
            _ = self.tryPresentBlockResultsIfNeeded()
            if self.persistence == nil || self.terminalCommitted {
                _ = self.tryPresentGameResultsIfNeeded()
            }
            self.runBotTurnIfNeeded()
        }
        if self.scoreManager.completedBlocks.count < GameConstants.totalBlocks {
            self.checkpoint()
        } else if self.persistence != nil {
            self.commitTerminalSession()
        }
    }

    func resetTrumpStateIfRoundFinished(animated: Bool = true) {
        guard gameState.phase == .roundEnd || gameState.phase == .gameEnd else { return }
        currentTrump = nil
        trumpIndicator.resetDisplay(animated: animated)
    }

    func handleSelectedCardTap(playerIndex: Int, cardNode: CardNode) -> Bool {
        guard players.indices.contains(playerIndex) else { return false }
        guard isHumanPlayer(playerIndex) else { return false }

        let player = players[playerIndex]

        guard gameState.phase == .playing else { return false }
        guard playerIndex == gameState.currentPlayer else { return false }

        let selectedCard = cardNode.card
        guard trickNode.canPlayCard(selectedCard, fromHand: player.hand.cards, trump: currentTrump) else {
            return false
        }

        if selectedCard.isJoker {
            requestJokerDecisionAndPlay(
                cardNode: cardNode,
                playerIndex: playerIndex
            )
            return true
        }

        guard let card = player.hand.removeCardNode(cardNode, animated: true) else { return false }
        playCardOnTable(card, by: playerIndex)
        return true
    }

    private func playAutomaticCard(for playerIndex: Int) {
        guard players.indices.contains(playerIndex) else { return }
        guard isBotPlayer(playerIndex) else { return }

        guard !players[playerIndex].hand.cards.isEmpty else {
            assertionFailure("Bot turn requested with empty hand at player index \(playerIndex)")
            updateGameInfoLabel()
            updateTurnUI(animated: true)
            return
        }

        let request = self.turnObservation(for: playerIndex)
        guard let turnDecision = self.botTurnService(for: playerIndex).automaticTurnDecision(context: request) else { return }

        let card = turnDecision.card
        _ = players[playerIndex].hand.removeCard(card, animated: true)
        playCardOnTable(
            card,
            by: playerIndex,
            jokerPlayStyle: turnDecision.jokerDecision.style,
            jokerLeadDeclaration: turnDecision.jokerDecision.leadDeclaration
        )
    }

    func turnObservation(for playerIndex: Int) -> BotTurnStrategyService.BotTurnDecisionContext {
        let bid = gameState.players.indices.contains(playerIndex)
            ? gameState.players[playerIndex].currentBid
            : nil
        let tricksTaken = gameState.players.indices.contains(playerIndex)
            ? gameState.players[playerIndex].tricksTaken
            : nil
        let isBlindRound = gameState.players.indices.contains(playerIndex)
            ? gameState.players[playerIndex].isBlindBid
            : players[playerIndex].isBlindBid
        let matchContext = botMatchContext(for: playerIndex)
        let roundState = matchContext?.round
        let completedTricksInRound = completedTricksInCurrentRound()

        return .init(
            handCards: players[playerIndex].hand.cards,
            trick: .init(trickNode: trickNode),
            trump: currentTrump,
            bid: bid,
            tricksTaken: tricksTaken,
            cardsInRound: gameState.currentCardsPerPlayer,
            playerCount: playerCount,
            isBlind: isBlindRound,
            matchContext: matchContext,
            roundState: roundState,
            actingPlayerIndex: playerIndex,
            completedTricksInRound: completedTricksInRound,
            blockHistory: self.scoreManager.currentBlockRoundResults
        )
    }

    func playCardOnTable(
        _ card: Card,
        by playerIndex: Int,
        jokerPlayStyle: JokerPlayStyle = .faceUp,
        jokerLeadDeclaration: JokerLeadDeclaration? = nil
    ) {
        captureTrainingSampleBeforeCardPlay(
            card: card,
            playerIndex: playerIndex,
            jokerPlayStyle: jokerPlayStyle,
            jokerLeadDeclaration: jokerLeadDeclaration
        )

        let isLeadCard = trickNode.playedCards.isEmpty
        if isLeadCard {
            clearJokerLeadInfo()
            if card.isJoker {
                showBotJokerLeadInfo(
                    for: playerIndex,
                    declaration: jokerLeadDeclaration
                )
            }
        }

        let targetPosition = trickTargetPosition(for: playerIndex)
        _ = trickNode.playCard(
            card,
            fromPlayer: playerIndex + 1,
            jokerPlayStyle: jokerPlayStyle,
            jokerLeadDeclaration: jokerLeadDeclaration,
            to: targetPosition,
            animated: true
        )

        gameState.playCard(byPlayer: playerIndex)
        self.flow.stage = .playing
        self.checkpoint()

        if resolveTrickIfNeeded(resolutionDelay: timing(for: playerIndex).trickResolutionDelay) {
            return
        }

        updateGameInfoLabel()
        updateTurnUI(animated: true)
        runBotTurnIfNeeded()
    }

    private func captureTrainingSampleBeforeCardPlay(
        card: Card,
        playerIndex: Int,
        jokerPlayStyle: JokerPlayStyle,
        jokerLeadDeclaration: JokerLeadDeclaration?
    ) {
        guard playerIndex >= 0, playerIndex < playerCount else { return }
        guard gameState.currentCardsPerPlayer > 0 else { return }

        // К моменту вызова playCardOnTable карта уже удалена из руки, поэтому
        // восстанавливаем состояние "до хода", добавляя сыгранную карту обратно.
        var handBeforeMove = players[playerIndex].hand.cards
        handBeforeMove.append(card)
        handBeforeMove.sort()

        let playedCardsBeforeMove = trickNode.playedCards
        let legalCards = handBeforeMove.filter { candidate in
            trickNode.canPlayCard(candidate, fromHand: handBeforeMove, trump: currentTrump)
        }

        let trickIndex = max(0, gameState.currentCardsPerPlayer - handBeforeMove.count)
        let moveIndexInTrick = playedCardsBeforeMove.count
        let playerBid = gameState.players.indices.contains(playerIndex)
            ? gameState.players[playerIndex].currentBid
            : nil
        let playerTricksTaken = gameState.players.indices.contains(playerIndex)
            ? gameState.players[playerIndex].tricksTaken
            : nil
        let blockIndex = max(0, gameState.currentBlock.rawValue - 1)
        let roundIndex = gameState.currentRoundInBlock

        dealHistoryStore.appendMoveSample(
            blockIndex: blockIndex,
            roundIndex: roundIndex,
            trickIndex: trickIndex,
            moveIndexInTrick: moveIndexInTrick,
            playerIndex: playerIndex,
            playerCount: playerCount,
            cardsInRound: gameState.currentCardsPerPlayer,
            trump: currentTrump,
            playerBid: playerBid,
            playerTricksTakenBeforeMove: playerTricksTaken,
            handBeforeMove: handBeforeMove,
            legalCards: legalCards,
            playedCardsInTrickBeforeMove: playedCardsBeforeMove,
            selectedCard: card,
            selectedJokerPlayStyle: jokerPlayStyle,
            selectedJokerLeadDeclaration: jokerLeadDeclaration
        )
    }

    @discardableResult
    private func resolveTrickIfNeeded(resolutionDelay: TimeInterval) -> Bool {
        guard self.trickNode.playedCards.count == self.playerCount,
              let winner = TrickTakingResolver.winnerPlayerIndex(playedCards: self.trickNode.playedCards, trump: self.currentTrump) else { return false }
        self.registerTrickWin(for: winner, delayBeforeCollection: resolutionDelay)
        return true
    }

    func selectedHandCard(at point: CGPoint) -> (playerIndex: Int, cardNode: CardNode)? {
        if let localPlayerIndex = players.firstIndex(where: { $0.isLocalPlayer }),
           players.indices.contains(localPlayerIndex),
           let localCardNode = selectedCard(in: players[localPlayerIndex].hand, at: point) {
            return (localPlayerIndex, localCardNode)
        }

        for node in nodes(at: point) {
            guard let tappedCardNode = cardNode(from: node) else { continue }
            guard let ownerPlayer: PlayerNode = findAncestor(from: tappedCardNode, as: PlayerNode.self, maxDepth: 16),
                  let ownerHand: CardHandNode = findAncestor(from: tappedCardNode, as: CardHandNode.self, maxDepth: 16),
                  ownerPlayer.hand === ownerHand else {
                continue
            }

            return (ownerPlayer.playerNumber - 1, tappedCardNode)
        }

        return nil
    }

    private func selectedCard(in hand: CardHandNode, at point: CGPoint) -> CardNode? {
        let tapPadding: CGFloat = 12
        let cardBounds = CGRect(
            x: -CardNode.cardWidth / 2 - tapPadding,
            y: -CardNode.cardHeight / 2 - tapPadding,
            width: CardNode.cardWidth + tapPadding * 2,
            height: CardNode.cardHeight + tapPadding * 2
        )

        let cardsSortedByTop = hand.cardNodes.sorted { lhs, rhs in
            if lhs.zPosition == rhs.zPosition {
                return lhs.position.x > rhs.position.x
            }
            return lhs.zPosition > rhs.zPosition
        }

        for cardNode in cardsSortedByTop {
            let pointInCard = convert(point, to: cardNode)
            if cardBounds.contains(pointInCard) {
                return cardNode
            }
        }

        return nil
    }

    private func cardNode(from node: SKNode) -> CardNode? {
        return findAncestor(from: node, as: CardNode.self, maxDepth: 12)
    }

    func trickTargetPosition(for playerIndex: Int) -> CGPoint {
        let center = trickNode.centerPosition
        guard players.indices.contains(playerIndex) else { return center }

        let playerPosition = players[playerIndex].position
        let dx = playerPosition.x - center.x
        let dy = playerPosition.y - center.y
        let length = max(1.0, sqrt(dx * dx + dy * dy))

        // Лёгкое смещение к стороне игрока, чтобы карта ложилась в центральный слот "по месту хода".
        let normalizedX = dx / length
        let normalizedY = dy / length
        let horizontalRadius: CGFloat = 118
        let verticalRadius: CGFloat = 70

        return CGPoint(
            x: center.x + normalizedX * horizontalRadius,
            y: center.y + normalizedY * verticalRadius
        )
    }

    private func completedTricksInCurrentRound() -> [[PlayedTrickCard]] {
        let blockIndex = max(0, gameState.currentBlock.rawValue - 1)
        let roundIndex = gameState.currentRoundInBlock
        guard let history = dealHistoryStore.history(blockIndex: blockIndex, roundIndex: roundIndex) else {
            return []
        }

        return history.tricks.map { trick in
            trick.moves.map { move in
                PlayedTrickCard(
                    playerIndex: move.playerIndex,
                    card: move.card,
                    jokerPlayStyle: move.jokerPlayStyle,
                    jokerLeadDeclaration: move.jokerLeadDeclaration
                )
            }
        }
    }

    func runBotTurnIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            self?.scheduleBotTurnIfNeeded()
        }
    }

    private func scheduleBotTurnIfNeeded() {
        guard gameState.phase == .playing else { return }
        guard !isInteractionBlocked else { return }
        guard players.indices.contains(gameState.currentPlayer) else { return }
        guard isBotPlayer(gameState.currentPlayer) else { return }
        guard action(forKey: ActionKey.botTurn) == nil else { return }

        let currentBotIndex = gameState.currentPlayer
        let botTurnDelay = timing(for: currentBotIndex).playingBotTurnDelay

        run(
            .sequence([
                .wait(forDuration: botTurnDelay),
                .run { [weak self] in
                    guard let self = self else { return }
                    guard self.gameState.phase == .playing else { return }

                    if self.isInteractionBlocked {
                        self.runBotTurnIfNeeded()
                        return
                    }

                    let playerIndex = self.gameState.currentPlayer
                    guard self.isBotPlayer(playerIndex) else { return }
                    self.playAutomaticCard(for: playerIndex)
                }
            ]),
            withKey: ActionKey.botTurn
        )
    }
}
