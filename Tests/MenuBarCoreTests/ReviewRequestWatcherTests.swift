import XCTest
@testable import MenuBarCore

private final class FakeReviewSource: ReviewRequestFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var _candidates: [ReviewCandidate] = []
    private var _reviewed: Set<String> = []
    private var _failingChecks: Set<String> = []
    private var _lastReviewerID: Int??
    private var _failingSources: Set<ReviewSource> = []

    var candidates: [ReviewCandidate] {
        get { lock.withLock { _candidates } }
        set { lock.withLock { _candidates = newValue } }
    }
    var reviewed: Set<String> {
        get { lock.withLock { _reviewed } }
        set { lock.withLock { _reviewed = newValue } }
    }
    var failingChecks: Set<String> {
        get { lock.withLock { _failingChecks } }
        set { lock.withLock { _failingChecks = newValue } }
    }
    var lastReviewerID: Int?? { lock.withLock { _lastReviewerID } }
    var failingSources: Set<ReviewSource> {
        get { lock.withLock { _failingSources } }
        set { lock.withLock { _failingSources = newValue } }
    }
    var sourcesByKey: [String: Set<ReviewSource>] = [:]

    func currentUserID() async throws -> Int { 5 }

    func reviewCandidates(reviewerID: Int?, repositories: [String]) async throws -> ReviewCandidateBatch {
        lock.withLock { _lastReviewerID = .some(reviewerID) }
        var requested = Set(repositories.map(ReviewSource.repository))

        if reviewerID != nil { requested.insert(.reviewer) }

        let loaded = requested.subtracting(failingSources)
        var batch = ReviewCandidateBatch(loadedSources: loaded)
        for candidate in candidates {
            let sources = (sourcesByKey[candidate.key] ?? [.repository("kan/kan-fo-mobile")]).intersection(loaded)

            if !sources.isEmpty { batch.add(candidate, from: sources) }
        }
        return batch
    }

    func hasReview(by userID: Int, on candidate: ReviewCandidate) async throws -> Bool {
        if failingChecks.contains(candidate.key) { throw URLError(.timedOut) }

        return reviewed.contains(candidate.key)
    }
}

@MainActor
final class ReviewRequestWatcherTests: XCTestCase {
    private func freshDefaults(_ name: String) -> UserDefaults {
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func candidate(_ iid: Int, authorID: Int = 8) -> ReviewCandidate {
        ReviewCandidate(
            projectID: 1, iid: iid, title: "MR \(iid)", webURL: URL(string: "https://gl.example/mr/\(iid)")!,
            reference: "kan/kan-fo-mobile!\(iid)", authorID: authorID, authorName: "Adam")
    }

    private func watcher(
        _ source: FakeReviewSource, _ defaults: UserDefaults, account: String = "gl",
        asReviewer: Bool = true, repositories: [String] = ["kan/kan-fo-mobile"],
        now: @escaping () -> Date = Date.init
    ) -> ReviewRequestWatcher {
        ReviewRequestWatcher(
            client: source, account: account, asReviewer: asReviewer,
            repositories: repositories, defaults: defaults, now: now)
    }

    func testFirstRunIsSilentBaseline() async throws {
        let source = FakeReviewSource()
        source.candidates = [candidate(1), candidate(2)]
        let result = try await watcher(source, freshDefaults(#function)).newRequests()
        XCTAssertEqual(result, [])
    }

    func testNewUnreviewedMRAlertedOnce() async throws {
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function))
        source.candidates = [candidate(1)]
        _ = try await w.newRequests()
        source.candidates = [candidate(1), candidate(2)]
        let first = try await w.newRequests()
        let second = try await w.newRequests()
        XCTAssertEqual(first, [candidate(2)])
        XCTAssertEqual(second, [])
    }

    func testOwnMRExcluded() async throws {
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function))
        _ = try await w.newRequests()
        source.candidates = [candidate(3, authorID: 5)]
        let result = try await w.newRequests()
        XCTAssertEqual(result, [])
    }

    func testAlreadyReviewedNewMRExcluded() async throws {
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function))
        _ = try await w.newRequests()
        source.candidates = [candidate(4)]
        source.reviewed = [candidate(4).key]
        let result = try await w.newRequests()
        XCTAssertEqual(result, [])
    }

    func testFailingReviewCheckStillAlerts() async throws {
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function))
        _ = try await w.newRequests()
        source.candidates = [candidate(6)]
        source.failingChecks = [candidate(6).key]
        let result = try await w.newRequests()
        XCTAssertEqual(result, [candidate(6)])
    }

    func testReviewerSourceOffPassesNilReviewer() async throws {
        let source = FakeReviewSource()
        _ = try await watcher(source, freshDefaults(#function), asReviewer: false).newRequests()
        XCTAssertEqual(source.lastReviewerID, .some(nil))
    }

    func testStateIsPerAccount() async throws {
        let defaults = freshDefaults(#function)
        let source = FakeReviewSource()
        _ = try await watcher(source, defaults, account: "a").newRequests()
        source.candidates = [candidate(7)]
        let otherAccount = try await watcher(source, defaults, account: "b").newRequests()
        let sameAccount = try await watcher(source, defaults, account: "a").newRequests()
        XCTAssertEqual(otherAccount, [])
        XCTAssertEqual(sameAccount, [candidate(7)])
    }

    func testMRAbsentLongerThanRetentionIsForgotten() async throws {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function), now: { now })
        source.candidates = [candidate(9)]
        _ = try await w.newRequests()
        source.candidates = []
        now += 3 * 24 * 60 * 60
        _ = try await w.newRequests()
        source.candidates = [candidate(9)]
        let withinRetention = try await w.newRequests()
        source.candidates = []
        now += 4 * 24 * 60 * 60
        _ = try await w.newRequests()
        now += 4 * 24 * 60 * 60
        _ = try await w.newRequests()
        source.candidates = [candidate(9)]
        let afterRetention = try await w.newRequests()
        XCTAssertEqual(withinRetention, [])
        XCTAssertEqual(afterRetention, [candidate(9)])
    }

    func testRepositoryAddedLaterIsBaselinedSilently() async throws {
        let defaults = freshDefaults(#function)
        let source = FakeReviewSource()
        source.candidates = [candidate(1)]
        _ = try await watcher(source, defaults).newRequests()
        source.candidates = [candidate(1), candidate(40)]
        source.sourcesByKey = [candidate(40).key: [.repository("krs/krs-fo-appletv")]]
        let later = watcher(source, defaults, repositories: ["kan/kan-fo-mobile", "krs/krs-fo-appletv"])
        let afterAdding = try await later.newRequests()
        source.candidates = [candidate(1), candidate(40), candidate(41)]
        source.sourcesByKey[candidate(41).key] = [.repository("krs/krs-fo-appletv")]
        let nextRefresh = try await later.newRequests()
        XCTAssertEqual(afterAdding, [])
        XCTAssertEqual(nextRefresh, [candidate(41)])
    }

    func testReviewerSourceEnabledLaterIsBaselinedSilently() async throws {
        let defaults = freshDefaults(#function)
        let source = FakeReviewSource()
        _ = try await watcher(source, defaults, asReviewer: false).newRequests()
        source.candidates = [candidate(50)]
        source.sourcesByKey = [candidate(50).key: [.reviewer]]
        let result = try await watcher(source, defaults, asReviewer: true).newRequests()
        XCTAssertEqual(result, [])
    }

    func testRepositoryFailingOnFirstRunIsBaselinedWhenItLoads() async throws {
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function))
        source.failingSources = [.repository("kan/kan-fo-mobile")]
        source.candidates = [candidate(60)]
        _ = try await w.newRequests()
        source.failingSources = []
        let whenItLoads = try await w.newRequests()
        source.candidates = [candidate(60), candidate(61)]
        let nextRefresh = try await w.newRequests()
        XCTAssertEqual(whenItLoads, [])
        XCTAssertEqual(nextRefresh, [candidate(61)])
    }

    func testLongGapBetweenRunsIsSilent() async throws {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let source = FakeReviewSource()
        let w = watcher(source, freshDefaults(#function), now: { now })
        source.candidates = [candidate(70)]
        _ = try await w.newRequests()
        now += 10 * 24 * 60 * 60
        source.candidates = [candidate(70), candidate(71), candidate(72)]
        let afterHoliday = try await w.newRequests()
        XCTAssertEqual(afterHoliday, [])
    }

    func testWatcherExposesItsAccount() {
        XCTAssertEqual(watcher(FakeReviewSource(), freshDefaults(#function), account: "gl#abc").account, "gl#abc")
    }
}
