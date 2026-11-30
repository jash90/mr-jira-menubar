import XCTest
@testable import MenuBarCore

private final class FakeReviewSource: ReviewRequestFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var _candidates: [ReviewCandidate] = []
    private var _reviewed: Set<String> = []
    private var _failingChecks: Set<String> = []
    private var _lastReviewerID: Int??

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

    func currentUserID() async throws -> Int { 5 }

    func reviewCandidates(reviewerID: Int?, repositories: [String]) async throws -> [ReviewCandidate] {
        lock.withLock { _lastReviewerID = .some(reviewerID) }
        return candidates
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
        asReviewer: Bool = true, now: @escaping () -> Date = Date.init
    ) -> ReviewRequestWatcher {
        ReviewRequestWatcher(
            client: source, account: account, asReviewer: asReviewer,
            repositories: ["kan/kan-fo-mobile"], defaults: defaults, now: now)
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
        now += 8 * 24 * 60 * 60
        _ = try await w.newRequests()
        source.candidates = [candidate(9)]
        let afterRetention = try await w.newRequests()
        XCTAssertEqual(withinRetention, [])
        XCTAssertEqual(afterRetention, [candidate(9)])
    }
}
