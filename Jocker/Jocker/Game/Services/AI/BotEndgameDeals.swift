import Foundation

/// Samples only deals consistent with the public trick history. Each physical joker occupies
/// its own place in the deck. Unassigned cards remain in the stock.
struct BotEndgameDeals {
    private let cards: [Card]
    private let seats: [Int]
    private let ownHand: [Card]
    private let ownSeat: Int
    private let initialState: Int
    private let strides = [1, 4, 16, 64]
    private let allowed: [[Bool]]
    private let ways: [[UInt64]]

    init?(hand: [Card], seat: Int, history: [[PlayedTrickCard]], trick: [PlayedTrickCard],
          trump: Suit?, automaticTrump: Bool) {
        guard (1...3).contains(hand.count), (0..<4).contains(seat), trick.count < 4 else { return nil }
        self.ownSeat = seat
        self.ownHand = hand.sorted()
        let seats = (0..<4).filter { $0 != seat } + [4] // Last bucket is the public trump indicator.
        self.seats = seats
        let observations = history + [trick]
        let belief = BotBeliefState.infer(playerCount: 4, completedTricks: history, currentTrick: trick, trump: trump)
        var pool = Deck().cards
        for card in hand + observations.flatMap({ $0.map(\.card) }) {
            guard let index = pool.firstIndex(of: card) else { return nil }
            pool.remove(at: index)
        }
        var excluded = Array(repeating: Set<Card>(), count: 4)
        for past in observations {
            guard case .above(let suit) = past.first?.jokerLeadDeclaration else { continue }
            for play in past.dropFirst() where play.card.suit == suit {
                guard excluded.indices.contains(play.playerIndex), let rank = play.card.rank else { return nil }
                for higher in Rank.allCases where higher > rank {
                    excluded[play.playerIndex].insert(.regular(suit: suit, rank: higher))
                }
            }
        }
        let allowed = pool.map { card in seats.map { owner in
            if owner == 4 { return card.suit == trump }
            return !excluded[owner].contains(card) && !(card.suit.map { belief.isVoid($0, for: owner) } ?? false)
        } }
        let counts = seats.map { owner in
            if owner == 4 { return automaticTrump ? 1 : 0 }
            return hand.count - (trick.contains { $0.playerIndex == owner } ? 1 : 0)
        }
        let strides = self.strides
        let state = zip(counts, strides).map(*).reduce(0, +)
        // Base-four digits are remaining hand sizes. Weight each allocation by the number
        // of feasible completions, so an early seat cannot exhaust cards needed by a later one.
        var ways = Array(repeating: Array(repeating: UInt64(0), count: state + 1), count: pool.count + 1)
        ways[pool.count][0] = 1
        for i in pool.indices.reversed() {
            for key in 0...state {
                var total = ways[i + 1][key]
                for j in seats.indices where allowed[i][j] && key / strides[j] % 4 > 0 {
                    total += ways[i + 1][key - strides[j]]
                }
                ways[i][key] = total
            }
        }
        guard ways[0][state] > 0 else { return nil }
        self.cards = pool
        self.initialState = state
        self.allowed = allowed
        self.ways = ways
    }

    func sample<R: RandomNumberGenerator>(using rng: inout R) -> [[Card]] {
        var hands = Array(repeating: [Card](), count: 4)
        hands[self.ownSeat] = self.ownHand
        var key = self.initialState
        for i in self.cards.indices {
            if key == 0 { break }
            var draw = UInt64.random(in: 0..<self.ways[i][key], using: &rng)
            for j in self.seats.indices where self.allowed[i][j] && key / self.strides[j] % 4 > 0 {
                let next = key - self.strides[j]
                let count = self.ways[i + 1][next]
                if draw < count {
                    if self.seats[j] < 4 { hands[self.seats[j]].append(self.cards[i]) }
                    key = next
                    break
                }
                draw -= count
            }
        }
        return hands.map { $0.sorted() }
    }
}
