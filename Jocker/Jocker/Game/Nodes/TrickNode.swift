//
//  TrickNode.swift
//  Jocker
//
//  Created by Чаниев Мурад on 25.01.2026.
//

import SpriteKit

/// Нода для отображения текущей взятки (карт на столе)
class TrickNode: SKNode {

    // MARK: - Properties

    private let rendersCards: Bool
    private(set) var playedCards: [PlayedTrickCard] = []
    private var playedCardNodes: [CardNode] = []
    private(set) var isCollectingTrick = false
    var centerPosition: CGPoint = .zero
    var cardRadius: CGFloat = 100  // Радиус размещения карт вокруг центра
    private static let simulationPlaceholderCardNode = CardNode(card: .joker, faceUp: false)

    // MARK: - Initialization

    init(rendersCards: Bool = true) {
        self.rendersCards = rendersCards
        super.init()
    }

    required init?(coder aDecoder: NSCoder) {
        rendersCards = true
        super.init(coder: aDecoder)
    }

    // MARK: - Public Methods

    /// Добавить карту в текущую взятку
    func playCard(
        _ card: Card,
        fromPlayer playerNumber: Int,
        jokerPlayStyle: JokerPlayStyle = .faceUp,
        jokerLeadDeclaration: JokerLeadDeclaration? = nil,
        to targetPosition: CGPoint? = nil,
        animated: Bool = true
    ) -> CardNode {
        let playerIndex = max(0, playerNumber - 1)
        let resolvedJokerStyle: JokerPlayStyle = card.isJoker ? jokerPlayStyle : .faceUp
        let declaration = (card.isJoker && playedCards.isEmpty) ? jokerLeadDeclaration : nil
        let playedCard = PlayedTrickCard(
            playerIndex: playerIndex,
            card: card,
            jokerPlayStyle: resolvedJokerStyle,
            jokerLeadDeclaration: declaration
        )

        playedCards.append(playedCard)
        guard rendersCards else {
            return TrickNode.simulationPlaceholderCardNode
        }

        let shouldShowFaceUp = !card.isJoker || resolvedJokerStyle == .faceUp
        let cardNode = CardNode(card: card, faceUp: shouldShowFaceUp)
        cardNode.zPosition = CGFloat(playedCardNodes.count)

        // Вычисляем позицию для карты
        let resolvedTargetPosition: CGPoint
        if let targetPosition {
            resolvedTargetPosition = targetPosition
        } else {
            let angle = CGFloat(playedCardNodes.count) * (.pi / 2)  // 90 градусов между картами
            let x = centerPosition.x + cardRadius * cos(angle)
            let y = centerPosition.y + cardRadius * sin(angle)
            resolvedTargetPosition = CGPoint(x: x, y: y)
        }

        playedCardNodes.append(cardNode)
        addChild(cardNode)

        if animated {
            // Карта на кону всегда полностью непрозрачна.
            cardNode.position = centerPosition
            cardNode.setScale(0.5)

            let scale = SKAction.scale(to: 1.0, duration: 0.3)
            let move = SKAction.move(to: resolvedTargetPosition, duration: 0.3)
            let rotate = SKAction.rotate(byAngle: .pi * 0.1, duration: 0.3)

            let group = SKAction.group([scale, move, rotate])
            group.timingMode = .easeOut
            cardNode.run(group)
        } else {
            cardNode.position = resolvedTargetPosition
        }

        return cardNode
    }

    /// Очистить взятку (забрать карты)
    func clearTrick(
        toPosition position: CGPoint,
        animated: Bool = true,
        delayBeforeCollection: TimeInterval = 0,
        completion: (() -> Void)? = nil
    ) {
        self.playedCards.removeAll()
        guard animated, !self.playedCardNodes.isEmpty else {
            self.playedCardNodes.forEach { card in
                card.removeAllActions()
                card.removeFromParent()
            }
            self.playedCardNodes.removeAll()
            self.isCollectingTrick = false
            completion?()
            return
        }

        self.isCollectingTrick = true
        var remainingCards = self.playedCardNodes.count
        let collect = SKAction.group([
            .move(to: position, duration: 0.4),
            .fadeOut(withDuration: 0.3),
            .scale(to: 0.5, duration: 0.4)
        ])
        let sequence = SKAction.sequence([.wait(forDuration: delayBeforeCollection), collect])
        for card in self.playedCardNodes {
            card.run(sequence) { [weak self, weak card] in
                card?.removeFromParent()
                remainingCards -= 1
                if remainingCards == 0 {
                    self?.playedCardNodes.removeAll()
                    self?.isCollectingTrick = false
                    completion?()
                }
            }
        }
    }

    /// Определить победителя взятки
    func determineWinner(trump: Suit?) -> Int? {
        guard let winnerIndex = TrickTakingResolver.winnerPlayerIndex(
            playedCards: playedCards,
            trump: trump
        ) else {
            return nil
        }

        // Возвращаем формат номера игрока (1...N) для совместимости с существующим API.
        return winnerIndex + 1
    }

    /// Получить карты текущей взятки
    func getCards() -> [Card] {
        return playedCards.map(\.card)
    }

    /// Проверить, можно ли сыграть карту
    func canPlayCard(_ card: Card, fromHand hand: [Card], trump: Suit?) -> Bool {
        // Если это первая карта - можно любую
        guard !playedCards.isEmpty else { return true }

        // Джокер можно всегда
        if card.isJoker {
            return true
        }

        guard let cardSuit = card.suit else {
            return true
        }

        // "Хочу" при заходе с джокера: остальные карты можно класть без ограничений.
        if isWishLeadMode {
            return true
        }

        let shouldForceHighestForRequiredSuit = isLeadJokerAboveMode

        guard let leadSuit = effectiveLeadSuit else {
            return true
        }

        // Должны следовать в масть
        if cardSuit == leadSuit {
            if shouldForceHighestForRequiredSuit {
                return isHighestCard(card, of: leadSuit, in: hand)
            }
            return true
        }

        // Проверяем, есть ли карты нужной масти в руке
        let hasLeadSuit = hasSuit(leadSuit, in: hand)

        if hasLeadSuit {
            // Есть карты нужной масти - нельзя играть другую масть
            return false
        }

        // Нет карт масти первого хода:
        // если есть козырь в руке, обязаны сыграть козырь (или джокер, обработан выше).
        if let trump {
            if hasSuit(trump, in: hand) {
                guard cardSuit == trump else { return false }
                return true
            }
        }

        // Нет ни масти первого хода, ни козыря — можно любую карту.
        return true
    }

    private var effectiveLeadSuit: Suit? {
        guard let leadCard = playedCards.first else { return nil }

        if !leadCard.card.isJoker {
            return leadCard.card.suit
        }

        switch leadCard.jokerLeadDeclaration {
        case .above(let suit), .takes(let suit):
            return suit
        case .wish, .none:
            return nil
        }
    }

    private var isWishLeadMode: Bool {
        guard let leadCard = playedCards.first else { return false }
        guard leadCard.card.isJoker else { return false }

        switch leadCard.jokerLeadDeclaration {
        case .wish, .none:
            return true
        case .above, .takes:
            return false
        }
    }

    private var isLeadJokerAboveMode: Bool {
        guard let leadCard = playedCards.first else { return false }
        guard leadCard.card.isJoker else { return false }

        switch leadCard.jokerLeadDeclaration {
        case .above:
            return true
        case .wish, .takes, .none:
            return false
        }
    }

    private func isHighestCard(_ card: Card, of suit: Suit, in hand: [Card]) -> Bool {
        guard case .regular(_, let cardRank) = card else { return false }

        let highestRank = hand
            .compactMap { handCard -> Rank? in
                guard case .regular(let handSuit, let handRank) = handCard, handSuit == suit else {
                    return nil
                }
                return handRank
            }
            .max()

        guard let highestRank else { return false }
        return cardRank == highestRank
    }

    private func hasSuit(_ suit: Suit, in hand: [Card]) -> Bool {
        return hand.contains { $0.suit == suit }
    }
}
