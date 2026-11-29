import Foundation

/// Public information at the instant an open bid is requested.
struct BotOpenBidObservation: Equatable {
    enum Declaration: Equatable {
        case pending
        case open(Int)
        case blind(Int)

        var value: Int? {
            switch self {
            case .pending: return nil
            case .open(let bid), .blind(let bid): return bid
            }
        }
    }

    let hand: [Card]
    let trump: Suit?
    let context: BotMatchContext
    let declarations: [Declaration]
    let allowed: [Int]
    let forbidden: Int?
    let hasCompletePublicInput: Bool

    init(hand: [Card], trump: Suit?, context: BotMatchContext, bids: [Int],
         blind: [Bool], answered: [Bool]) {
        self.hasCompletePublicInput = bids.count == context.playerCount && blind.count == context.playerCount
            && answered.count == context.playerCount && context.totalScores.count == context.playerCount
            && context.premium != nil && bids.indices.contains(context.playerIndex)
            && bids.indices.contains(context.dealerIndex)
        self.hand = hand.sorted()
        self.trump = trump
        self.context = context.beforeOpenBid()
        self.declarations = (0..<context.playerCount).map { seat in
            guard bids.indices.contains(seat) else { return .pending }
            if blind.indices.contains(seat), blind[seat] { return .blind(bids[seat]) }
            if answered.indices.contains(seat), answered[seat] { return .open(bids[seat]) }
            return .pending
        }
        let publicBids = self.declarations.map { $0.value ?? 0 }
        self.allowed = BiddingRules.allowedBids(forPlayer: context.playerIndex, dealer: context.dealerIndex,
            cardsInRound: hand.count, bids: publicBids, playerCount: context.playerCount)
        self.forbidden = BiddingRules.dealerForbiddenBid(forPlayer: context.playerIndex, dealer: context.dealerIndex,
            cardsInRound: hand.count, bids: publicBids, playerCount: context.playerCount)
    }
}
