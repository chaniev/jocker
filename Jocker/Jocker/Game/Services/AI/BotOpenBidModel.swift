import Foundation

/// Frozen open-bid student. The model identifier persists in candidate tunings.
enum BotOpenBidModel: String, Codable, Hashable {
    case ridgeV1 = "ridge-v1"

    static let featureVersion = 1
    static let modelSHA256 = "0102270e86bdb3b9c892db42a2a844ed7dce47ffe201b862219953a936744562"
    static let weightsSHA256 = "e60d3614ad395922b5f88f9024ff0bb72ad48ce827393f80dd3d8bb1525469ff"
    // Coefficient / training RMS for each column of scripts/open_bid_features.py.
    static let weights: [Double] = [
        -24.86670205331829, 3.967763201759753, 5.3528385093567525, 2.065815497761293,
        -3.221581684816245, -8.512011305360371, -2.8161156213928376, -4.582736911877918,
        4.009785496218017, 7.631485224905696, 1.6129624405660279, 0.06370095445174448,
        -1.440955506003113, -0.9296221175104116, -1.132745632005994, -0.12920272030121815,
        -0.8374277290937645, -0.41907701409474707, 7.260371983432904, -4.557684883306243,
        0.7464336405863107, -2.319318693348719, 0.2833113054857695, 0.33259742395677794,
        35.24080830332892, -8.306885550834611, -5.352838509273763, 29.29548358770296,
        0.41308559543707396, 25.278268773876732, -21.61555470757406, 0.1659400344441092,
        -8.559152900342504, -1.2524837980468795, -4.803948024110301, -1.6573558232077181,
        5.866063676410564, 4.905532787655163, -1.5174280367116622, -0.6144257502928322,
        -4.175292922701868, 0.16469372941935956, -1.4976703087174694, -12.10168176246259,
        2.412186426681658, 2.3741752910867837, 16.159297008403854, 6.764459509231697,
        50.470653905621305, -20.794348075862114, -3.478485864665864, -14.511824167754847,
        9.338510716300911, 126.49389143408233, 78.7480064102728, 45.31578938852099,
        26.73522345466728, 45.47355380773948, 0.3299448314862808, -8.540063403383156,
        12.059539232050122, -16.82548057630641, -5.771838704059674, 3.9613050198075483,
        11.519964822474542, 6.665918854425514, -12.458776105013984, 30.30915654380113,
        4.201198784734783, -17.57157249968646, -14.947251944749333, 67.86818470376922,
        13.429385801791886, -35.238578161834816, 6.37615762711054, -30.709256795685203,
        15.377306909891894, 168.52639209807685, 37.623469162601786, 68.44383333595029,
        -19.693970812122057, -6.525005638217196, 1.2945121987472712, 0.15527560376576527,
        18.49372710392124, 10.641560609466827, 4.019595732297885, 2.81390338397255,
        15.682831681454129, 4.1864493335764195, -36.90721280573708, 17.370983722883157,
        0.045313541893433174, 8.381161162456772, 15.589292223531565, -48.538806539481634,
        -17.557970809604154, -6.473102952604412, 59.95767778703787, -1.0518661347051474,
        -45.80039272595291, -14.462659247768896, -3.860740244953062, -4.164997303539387,
        -5.47081329204065, -5.627622470359956, -1.1617656003953118
    ]

    func bid(for observation: BotOpenBidObservation, stock: Int) -> Int {
        Self.best(self.scores(for: observation, stock: stock), stock: stock)
    }

    static func best(_ scores: [Int: Double], stock: Int) -> Int {
        guard let maximum = scores.values.max() else { return stock }
        let tied = scores.keys.filter { abs(scores[$0, default: 0] - maximum) < 1e-9 }
        return tied.contains(stock) ? stock : (tied.min() ?? stock)
    }

    func scores(for observation: BotOpenBidObservation, stock: Int) -> [Int: Double] {
        let hand = observation.hand
        let context = observation.context
        let size = hand.count
        guard (1...9).contains(size), observation.allowed.contains(stock),
              context.totalScores.indices.contains(context.playerIndex) else { return [:] }

        let jokers = hand.filter(\.isJoker).count
        var chances = Array(repeating: 0.9, count: jokers)
        var trumps: [Rank] = []
        var sides: [Rank] = []
        var voidSuits = 0
        var longest = 0
        var topSequence = 0
        for suit in [Suit.diamonds, .hearts, .spades, .clubs] {
            // BotOpenBidObservation sorts the hand by suit and ascending rank.
            let ranks = hand.filter { $0.suit == suit }.compactMap(\.rank)
            if ranks.isEmpty { voidSuits += 1 }
            longest = max(longest, ranks.count)
            for rank in Rank.allCases.reversed() {
                guard ranks.contains(rank) else { break }
                topSequence += 1
            }
            if suit == observation.trump { trumps = ranks } else { sides += ranks }
            for rank in ranks {
                let q = Double(rank.rawValue - Rank.six.rawValue + 1) / 10
                chances.append(suit == observation.trump ? q : q * q * q)
            }
        }
        var mass = [1.0]
        for chance in chances {
            var next = Array(repeating: 0.0, count: mass.count + 1)
            for (i, value) in mass.enumerated() {
                next[i] += (1 - chance) * value
                next[i + 1] += chance * value
            }
            mass = next
        }

        let known = observation.declarations.compactMap(\.value)
        let blind = observation.declarations.filter { if case .blind = $0 { return true }; return false }
        let margin = Double(4 * context.totalScores[context.playerIndex] - context.totalScores.reduce(0, +)) / 3000
        let progress = context.blockProgressFraction
        let premium: Double = context.premium?.isPremiumCandidateSoFar == true ? 1 : 0
        let state: [Double] = [
            1, Double(size), size == 1 ? 1 : 0, size == 9 ? 1 : 0, Double(stock), observation.trump == nil ? 1 : 0,
            Double(jokers), Double(trumps.count), Double(trumps.filter { $0 >= .queen }.count),
            Double(sides.filter { $0 == .ace }.count), Double(sides.filter { $0 == .king }.count),
            Double(sides.filter { $0 == .queen }.count), Double(voidSuits), Double(longest), Double(topSequence),
            Double(hand.compactMap(\.rank).filter { $0 <= .nine }.count), context.playerIndex == context.dealerIndex ? 1 : 0,
            Double(known.count), Double(known.reduce(0, +)) / Double(size), Double(blind.count),
            min(3, max(-3, margin)), premium, progress, progress * premium
        ]
        func raw(_ bid: Int) -> [Double] {
            let exact = mass[bid]
            let below = mass.prefix(bid).reduce(0, +)
            let actions: [Double] = [Double(bid), bid == 0 ? 1 : 0, exact, below]
            var row = actions.flatMap { action in state.map { $0 * action } }
            let distance = bid - stock
            let all: Double = bid == size ? 1 : 0
            let shortfall = (0..<bid).reduce(0.0) { $0 + Double(bid - $1) * mass[$1] }
            row += [all, all * Double(size), all * Double(jokers), Double(bid) * exact, shortfall, Double(abs(distance))]
            row += (-2...2).map { distance == $0 ? 1 : 0 }
            return row
        }
        let reference = raw(stock)
        var scores: [Int: Double] = [:]
        for bid in observation.allowed {
            let row = raw(bid)
            scores[bid] = reference.indices.reduce(0.0) { $0 + (row[$1] - reference[$1]) * Self.weights[$1] }
        }
        return scores
    }
}
