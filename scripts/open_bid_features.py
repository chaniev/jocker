"""Version 1 public features for a legal open bid, in order used by the frozen model."""


VERSION = 1
SUITS = ("♦", "♥", "♠", "♣")
RANKS = ("6", "7", "8", "9", "10", "J", "Q", "K", "A")
STATE_NAMES = ("one", "handSize", "singleCard", "nineCards", "stockBid", "noTrump",
               "jokers", "trumps", "highTrumps", "sideAces", "sideKings", "sideQueens",
               "voidSuits", "longestSuit", "topSequence", "lowCards", "dealer",
               "knownSeats", "knownBidSumPerCard", "blindDeclarations",
               "ownScoreMargin", "premiumEligible", "blockProgress", "premiumProgress")
ACTION_NAMES = ("bid", "zero", "exactMass", "belowMass")
EXTRA_NAMES = ("allCards", "allCardsBySize", "allCardsByJokers", "bidByExactMass", "expectedShortfall",
               "stockDistance", "stockMinusTwo", "stockMinusOne", "stockEqual", "stockPlusOne", "stockPlusTwo")
FEATURE_NAMES = [f"{action}*{state}" for action in ACTION_NAMES for state in STATE_NAMES] + list(EXTRA_NAMES)
PUBLIC_FIELDS = ("hand", "trump", "dealer", "declarations", "blind", "scores", "premiumEligible", "block", "round")


def public_view(sample, seat):
    view = {key: sample.get(key) for key in PUBLIC_FIELDS}
    view["seat"] = seat
    return view


def suit_symbol(raw):
    if raw is None:
        return None
    suit = raw.replace("\ufe0e", "").replace("\ufe0f", "")
    if suit not in SUITS:
        raise ValueError(f"Unknown suit: {raw}")
    return suit


def decode_hand(view):
    ranks = {suit: [] for suit in SUITS}
    jokers = 0
    for card in view["hand"]:
        symbol, rank = card.split()
        if card == "🃏 Джокер":
            jokers += 1
        else:
            ranks[suit_symbol(symbol)].append(RANKS.index(rank))
    return ranks, jokers


def card_count_mass(ranks, jokers, trump):
    # Fixed rank basis, not fitted probabilities. These are input functions for ridge.
    # q=(ordinal+1)/10. Use q for trumps, q^3 for side cards, 0.9 for a joker.
    chances = [0.9] * jokers
    for suit in SUITS:
        for rank in sorted(ranks[suit]):
            q = (rank + 1) / 10
            chances.append(q if suit == trump else q ** 3)
    mass = [1.0]
    for chance in chances:
        updated = [0.0] * (len(mass) + 1)
        for i, value in enumerate(mass):
            updated[i] += (1 - chance) * value
            updated[i + 1] += chance * value
        mass = updated
    return mass


def action_rows(view, baseline, allowed):
    """Return phi(s,b)-phi(s,baseline). Only explicit public fields enter the rows."""
    ranks, jokers = decode_hand(view)
    trump = suit_symbol(view["trump"])
    mass = card_count_mass(ranks, jokers, trump)
    n = len(view["hand"])
    trumps = ranks.get(trump, [])
    sides = [rank for suit in SUITS if suit != trump for rank in ranks[suit]]
    top_sequence = 0
    for suit in SUITS:
        for rank in reversed(range(len(RANKS))):
            if rank not in ranks[suit]:
                break
            top_sequence += 1
    known = [value for value in view["declarations"] if value is not None]
    scores = view["scores"]
    margin = (4 * scores[view["seat"]] - sum(scores)) / 3
    last_round = {1: 7, 2: 3, 3: 7, 4: 3}[view["block"]]
    progress = view["round"] / last_round
    state = (1, n, n == 1, n == 9, baseline, trump is None, jokers, len(trumps),
             sum(rank >= 6 for rank in trumps), sides.count(8), sides.count(7), sides.count(6),
             sum(not group for group in ranks.values()), max(map(len, ranks.values())), top_sequence,
             sum(rank <= 3 for group in ranks.values() for rank in group), view["seat"] == view["dealer"],
             len(known), sum(known) / n, sum(view["blind"]), max(-3, min(3, margin / 1000)),
             view["premiumEligible"], progress, progress * view["premiumEligible"])

    def raw(bid):
        exact = mass[bid]
        below = sum(mass[:bid])
        shortfall = sum((bid - k) * mass[k] for k in range(bid))
        distance = bid - baseline
        all_cards = bid == n
        row = [a * s for a in (bid, bid == 0, exact, below) for s in state]
        row.extend([all_cards, all_cards * n, all_cards * jokers, bid * exact, shortfall,
                    abs(distance), *(distance == d for d in (-2, -1, 0, 1, 2))])
        return row

    if not 1 <= n <= 9 or baseline not in allowed or any(not 0 <= bid <= n for bid in allowed):
        raise ValueError("Invalid legal open bid")
    reference = raw(baseline)
    return {bid: [a - b for a, b in zip(raw(bid), reference)] for bid in sorted(allowed)}


def best(scores, baseline):
    maximum = max(scores.values())
    tied = [bid for bid, value in scores.items() if abs(value - maximum) < 1e-9]
    return baseline if baseline in tied else min(tied)


def predict(rows, baseline, weights):
    scores = {bid: sum(x * weight for x, weight in zip(row, weights)) for bid, row in rows.items()}
    return best(scores, baseline), scores
