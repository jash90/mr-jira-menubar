import XCTest
@testable import MenuBarCore

@MainActor
final class MRNotificationTrackerTests: XCTestCase {
    private func freshDefaults(_ name: String) -> UserDefaults {
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private func mr(_ iid: Int = 1, ready: Bool = false, notes: ReviewNotes = .loaded([])) -> MergeRequestActivity {
        MergeRequestActivity(
            projectID: 9, iid: iid, title: "MR \(iid)", webURL: URL(string: "https://gl.example/mr/\(iid)")!,
            reference: "g/app!\(iid)", isReady: ready, reviewNotes: notes)
    }

    private func notes(_ ids: Int...) -> ReviewNotes {
        .loaded(ids.map { ReviewNote(id: $0, authorName: "Adam", body: "note \($0)") })
    }

    func testFirstRunIsSilentBaseline() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        XCTAssertEqual(tracker.events(for: [mr(ready: true, notes: notes(10))]), [])
    }

    func testNewlyReadyMREmitsOnce() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(ready: false)])
        XCTAssertEqual(tracker.events(for: [mr(ready: true)]), [.readyToMerge(mr(ready: true))])
        XCTAssertEqual(tracker.events(for: [mr(ready: true)]), [])
    }

    func testReadyAgainAfterApprovalReset() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(ready: true)])
        XCTAssertEqual(tracker.events(for: [mr(ready: false)]), [])
        XCTAssertEqual(tracker.events(for: [mr(ready: true)]), [.readyToMerge(mr(ready: true))])
    }

    func testNewNotesEmittedAscendingOnlyAboveWatermark() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(notes: notes(10))])
        let current = mr(notes: notes(12, 11, 10))
        let expected = [ReviewNote(id: 11, authorName: "Adam", body: "note 11"), ReviewNote(id: 12, authorName: "Adam", body: "note 12")]
        XCTAssertEqual(tracker.events(for: [current]), [.reviewNotes(current, expected)])
        XCTAssertEqual(tracker.events(for: [current]), [])
    }

    func testUnavailableKeepsWatermark() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(notes: notes(10))])
        XCTAssertEqual(tracker.events(for: [mr(notes: .unavailable)]), [])
        let current = mr(notes: notes(11, 10))
        XCTAssertEqual(tracker.events(for: [current]), [.reviewNotes(current, [ReviewNote(id: 11, authorName: "Adam", body: "note 11")])])
    }

    func testDisabledDropsWatermarkSoReenableIsSilent() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(notes: notes(10))])
        XCTAssertEqual(tracker.events(for: [mr(notes: .disabled)]), [])
        XCTAssertEqual(tracker.events(for: [mr(notes: notes(11, 10))]), [])
        let current = mr(notes: notes(12, 11, 10))
        XCTAssertEqual(tracker.events(for: [current]), [.reviewNotes(current, [ReviewNote(id: 12, authorName: "Adam", body: "note 12")])])
    }

    func testMRWithoutCommentsAtBaselineReportsFirstRemark() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(notes: .loaded([]))])
        let current = mr(notes: notes(5))
        XCTAssertEqual(tracker.events(for: [current]), [.reviewNotes(current, [ReviewNote(id: 5, authorName: "Adam", body: "note 5")])])
    }

    func testNewMRAfterBaselineReportsReadyAndRemarksLeftBeforeFirstSeen() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(1)])
        let newcomer = mr(2, ready: true, notes: notes(30))
        XCTAssertEqual(
            tracker.events(for: [mr(1), newcomer]),
            [.readyToMerge(newcomer), .reviewNotes(newcomer, [ReviewNote(id: 30, authorName: "Adam", body: "note 30")])])
    }

    func testStatePersistsAcrossInstancesAndIsPerAccount() {
        let defaults = freshDefaults(#function)
        _ = MRNotificationTracker(account: "gl", defaults: defaults).events(for: [mr(ready: false)])
        XCTAssertEqual(
            MRNotificationTracker(account: "gl", defaults: defaults).events(for: [mr(ready: true)]),
            [.readyToMerge(mr(ready: true))])
        XCTAssertEqual(MRNotificationTracker(account: "other", defaults: defaults).events(for: [mr(ready: true)]), [])
    }

    func testMRMissingFromOneRefreshResumesFromItsWatermark() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(1, notes: notes(10))])
        _ = tracker.events(for: [])
        let current = mr(1, notes: notes(11, 10))
        XCTAssertEqual(tracker.events(for: [current]), [.reviewNotes(current, [ReviewNote(id: 11, authorName: "Adam", body: "note 11")])])
    }

    func testReadyMRMissingFromOneRefreshIsNotAnnouncedAgain() {
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function))
        _ = tracker.events(for: [mr(1, ready: true)])
        _ = tracker.events(for: [])
        XCTAssertEqual(tracker.events(for: [mr(1, ready: true)]), [])
    }

    func testAccountIDSeparatesTokensWithoutRevealingThem() {
        let first = MRNotificationTracker.accountID(host: "gl.example", token: "glpat-first")
        XCTAssertEqual(first, MRNotificationTracker.accountID(host: "gl.example", token: "glpat-first"))
        XCTAssertNotEqual(first, MRNotificationTracker.accountID(host: "gl.example", token: "glpat-second"))
        XCTAssertTrue(first.hasPrefix("gl.example#"))
        XCTAssertFalse(first.contains("glpat"))
    }

    func testStateForgetsMRsAbsentLongerThanRetention() {
        var now = Date(timeIntervalSince1970: 1_000_000)
        let tracker = MRNotificationTracker(account: "gl", defaults: freshDefaults(#function), now: { now })
        _ = tracker.events(for: [mr(1, ready: true, notes: notes(10))])
        now += 8 * 24 * 60 * 60
        _ = tracker.events(for: [mr(2)])
        let reopened = mr(1, ready: true, notes: notes(10))
        XCTAssertEqual(
            tracker.events(for: [mr(2), reopened]),
            [.readyToMerge(reopened), .reviewNotes(reopened, [ReviewNote(id: 10, authorName: "Adam", body: "note 10")])])
    }
}
