import SpriteKit
import XCTest
@testable import Jocker

final class GameSceneTrumpChoiceTests: XCTestCase {
    // First JCR-021 pilot match at the hard table, seat zero, in both manual blocks.
    private let searchSeed: UInt64 = 2_461_495_842_393_402_967 ^ 0xBC21

    private func snapshot(block: GameBlock, reversed: Bool = false) throws -> GameSessionSnapshot {
        var snapshot = GameSessionTestFixture.snapshot()
        snapshot.controls[0] = "bot"
        snapshot.state.block = block.rawValue
        snapshot.state.dealer = 3
        snapshot.state.currentPlayer = 0
        snapshot.flow.stage = .trump
        snapshot.flow.chooser = 0
        snapshot.flow.bids = block == .second ? [0, 0, 0, 0] : [3, 1, 0, 0]
        snapshot.flow.blindSelections = block == .second ? Array(repeating: false, count: 4) : [true, true, false, false]
        snapshot.flow.answered = snapshot.flow.blindSelections
        snapshot.roundService.hasDealt = true
        let visible: [Card] = block == .second
            ? [.regular(suit: .diamonds, rank: .six), .regular(suit: .diamonds, rank: .eight), .regular(suit: .clubs, rank: .eight)]
            : [.regular(suit: .spades, rank: .ace), .regular(suit: .diamonds, rank: .ten), .regular(suit: .clubs, rank: .queen)]
        var pool = Deck().cards
        for card in visible { pool.remove(at: try XCTUnwrap(pool.firstIndex(of: card))) }
        if reversed { pool.reverse() }
        var hands: [[Card]] = [visible, [], [], []]
        for seat in hands.indices {
            let count = 9 - hands[seat].count
            hands[seat].append(contentsOf: pool.prefix(count))
            pool.removeFirst(count)
        }
        snapshot.hands = hands.map { $0.prefix(3).map(CardSnapshot.init) }
        snapshot.flow.remainingHands = hands.map { $0.dropFirst(3).map(CardSnapshot.init) }
        snapshot.deck = []
        let history = DealHistoryStore()
        history.startDeal(blockIndex: block.rawValue - 1, roundIndex: 0)
        history.setInitialHands(hands, blockIndex: block.rawValue - 1, roundIndex: 0)
        snapshot.history = history.snapshot()
        let scores = ScoreManager(playerCount: 4)
        let totals = block == .second ? [190, 360, 570, 440] : [1150, 980, 1340, 920]
        scores.recordRoundResults(totals.map {
            RoundResult(cardsInRound: 9, bid: 0, tricksTaken: 1, isBlind: false, scoreAdjustment: $0 - 10)
        })
        scores.finalizeBlock(blockNumber: block.rawValue - 1)
        snapshot.scores = ScoreManagerSnapshot(scores)
        return snapshot
    }

    private func scene(snapshot: GameSessionSnapshot, search: Bool) throws -> GameScene {
        let live = GameEnvironment.live
        let environment = GameEnvironment(makeCoordinator: live.makeCoordinator,
            makeGameStatisticsStore: live.makeGameStatisticsStore, makeDealHistoryStore: live.makeDealHistoryStore,
            makeDealHistoryExportService: live.makeDealHistoryExportService, makeBotTuning: live.makeBotTuning,
            makeBotBiddingService: live.makeBotBiddingService, makeBotTrumpSelectionService: { tuning in
                var tuned = tuning
                tuned.trumpSearchSeed = search ? self.searchSeed : nil
                return BotTrumpSelectionService(tuning: tuned)
            }, makeBotTurnService: live.makeBotTurnService)
        let scene = GameSessionTestFixture.scene(configuration: snapshot.configuration, environment: environment)
        try scene.restoreSession(GameSessionCodec().decode(GameSessionCodec().encode(snapshot)))
        return scene
    }

    func testHiddenDealsAndRestoredDeclarationsMatchCLIPilot() throws {
        for block in [GameBlock.second, .fourth] {
            let expectedMargins = block == .second ? [-4300, -4580, -4970, -4030, -3410] : [1720, 1300, 2300, 3230, 870]
            for reversed in [false, true] {
                let saved = try self.snapshot(block: block, reversed: reversed)
                let scene = try self.scene(snapshot: saved, search: true)
                var margins: [Int] = []
                let choice = scene.botTrumpSelectionService(for: 0).selectTrump(from: scene.players[0].hand.cards,
                    player: 0, state: scene.gameState, scores: scene.scoreManager,
                    bids: scene.flow.bids, blind: scene.flow.blindSelections) { _, _, options in margins = options.map(\.margin) }
                XCTAssertEqual(margins, expectedMargins)
                XCTAssertEqual(choice, block == .second ? .clubs : .spades)
                scene.continueTrumpFlow()
                XCTAssertEqual(scene.currentTrump, choice)
                let resumed = try self.scene(snapshot: scene.makeSessionSnapshot(revision: 2), search: false)
                XCTAssertEqual(resumed.flow.stage, .bidding)
                XCTAssertEqual(resumed.currentTrump, choice)
                XCTAssertEqual(resumed.flow.blindSelections, saved.flow.blindSelections)
                XCTAssertEqual(resumed.flow.bids, saved.flow.bids)
                for seat in resumed.players.indices {
                    let cards = try (saved.hands[seat] + saved.flow.remainingHands[seat]).map { try $0.restore() }
                    XCTAssertEqual(resumed.players[seat].hand.cards.sorted(), cards.sorted())
                }
            }
        }
    }

    @MainActor
    func testHumanTrumpChoiceLeadsToBidWithAllNineCards() throws {
        try self.checkHumanTrumpChoice(block: .second, suit: .hearts)
        try self.checkHumanTrumpChoice(block: .fourth, suit: nil)
    }

    @MainActor
    func testHumanBlindBidderChoosesTrumpAndSkipsOpenBid() throws {
        try self.checkHumanTrumpChoice(block: .fourth, suit: .clubs, blindBid: 2)
    }

    @MainActor
    private func checkHumanTrumpChoice(block: GameBlock, suit: Suit?, blindBid: Int? = nil) throws {
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        let presenter = UIViewController()
        let table = SKView(frame: window.bounds)
        presenter.view = table
        window.rootViewController = presenter
        window.isHidden = false
        defer { window.isHidden = true }

        var environment = GameEnvironment.live
        environment.sessionStore = nil
        var snapshot = try self.snapshot(block: block)
        snapshot.controls = ["human", "bot", "bot", "bot"]
        snapshot.flow.bids[0] = blindBid ?? 0
        snapshot.flow.blindSelections[0] = blindBid != nil
        snapshot.flow.answered = snapshot.flow.blindSelections
        let scene = GameScene(size: table.bounds.size, inputConfiguration: snapshot.configuration, environment: environment)
        scene.resumeSnapshot = snapshot
        table.presentScene(scene)
        scene.resumeSessionFlow()
        let trump = try XCTUnwrap(presenter.presentedViewController as? TrumpSelectionViewController)
        let visible = self.expectation(for: NSPredicate { _, _ in
            trump.view.window === window && !trump.isBeingPresented
        }, evaluatedWith: nil)
        self.wait(for: [visible], timeout: 4)
        XCTAssertEqual(scene.players.map { $0.hand.cards.count }, [3, 3, 3, 3])
        let title = suit.map { "\($0.rawValue) \($0.name)" } ?? "Без козыря"
        let button = try XCTUnwrap(self.button(titled: title, in: trump.view))
        scene.isPaused = true
        button.sendActions(for: .touchUpInside)
        let dealt = self.expectation(for: NSPredicate { _, _ in
            presenter.presentedViewController == nil && scene.flow.stage == .bidding
        }, evaluatedWith: nil)
        self.wait(for: [dealt], timeout: 4)
        let saved = scene.makeSessionSnapshot(revision: 2)
        try saved.validate()
        XCTAssertEqual(saved.hands.map(\.count), [9, 9, 9, 9])
        XCTAssertEqual(scene.currentTrump, suit)
        XCTAssertTrue(scene.players.allSatisfy { player in player.hand.cardNodes.contains(where: \.isHidden) })
        scene.isPaused = false

        if let blindBid {
            let playing = self.expectation(for: NSPredicate { _, _ in scene.flow.stage == .playing }, evaluatedWith: nil)
            self.wait(for: [playing], timeout: 8)
            XCTAssertNil(presenter.presentedViewController)
            XCTAssertEqual(scene.gameState.players[0].currentBid, blindBid)
            XCTAssertTrue(scene.gameState.players[0].isBidLockedBeforeDeal)
            return
        }

        let bidding = self.expectation(for: NSPredicate { _, _ in
            guard let bid = presenter.presentedViewController as? BidSelectionViewController else { return false }
            return bid.view.window === window && !bid.isBeingPresented
        }, evaluatedWith: nil)
        self.wait(for: [bidding], timeout: 4)
        XCTAssertTrue(scene.players.allSatisfy { player in
            player.hand.cardNodes.filter { !$0.isHidden }.count == 9
        })
        XCTAssertEqual(scene.flow.order.first, 0)
        let bid = try XCTUnwrap(presenter.presentedViewController as? BidSelectionViewController)
        let nine = try XCTUnwrap(self.button(titled: "9", in: bid.view))
        nine.sendActions(for: .touchUpInside)
        XCTAssertEqual(scene.flow.bids[0], 9)
        let closed = self.expectation(for: NSPredicate { _, _ in
            presenter.presentedViewController == nil
        }, evaluatedWith: nil)
        self.wait(for: [closed], timeout: 4)
    }

    @MainActor
    private func button(titled title: String, in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.currentTitle == title { return button }
        for child in view.subviews {
            if let button = self.button(titled: title, in: child) { return button }
        }
        return nil
    }

    func testTrumpReleaseTiming() throws {
        #if DEBUG
        throw XCTSkip("Measure the manual declaration in Release on iPhone")
        #else
        for block in [GameBlock.second, .fourth] {
            let saved = try self.snapshot(block: block)
            let scenes = try [false, true].map { try self.scene(snapshot: saved, search: $0) }
            var times = [[UInt64](), [UInt64]()]
            for repetition in 0..<34 {
                for offset in 0..<2 {
                    let arm = (offset + repetition) % 2
                    let scene = scenes[arm]
                    let start = DispatchTime.now().uptimeNanoseconds
                    var answered = false
                    scene.requestTrumpChoice(forPlayer: 0, handCards: scene.players[0].hand.cards) { _ in answered = true }
                    let duration = DispatchTime.now().uptimeNanoseconds - start
                    XCTAssertTrue(answered)
                    if repetition >= 2 { times[arm].append(duration) }
                }
            }
            for (arm, samples) in times.enumerated() {
                let sorted = samples.sorted()
                print("TRUMP_TIME block=\(block.rawValue) arm=\(arm) n=32 p50ns=\(sorted[15]) p95ns=\(sorted[30])")
            }
        }
        #endif
    }
}
