import XCTest
@testable import MenuBarCore

final class MRNotificationContentTests: XCTestCase {
    private let readyMR = MergeRequestActivity(
        projectID: 574, iid: 846, title: "Build the iOS app with Xcode 27",
        webURL: URL(string: "https://gl.example/krs/krs-fo-mobile-app/-/merge_requests/846")!,
        reference: "krs/krs-fo-mobile-app!846", isReady: true, reviewNotes: .disabled)

    private let reviewedMR = MergeRequestActivity(
        projectID: 921, iid: 1514, title: "Fix pause",
        webURL: URL(string: "https://gl.example/kan/kan-fo-mobile/-/merge_requests/1514")!,
        reference: "kan/kan-fo-mobile!1514", isReady: false, reviewNotes: .disabled)

    private func notes(_ count: Int, author: (Int) -> String = { _ in "Adam N" }) -> [ReviewNote] {
        (0..<count).map { ReviewNote(id: 100 + $0, authorName: author($0), body: "Uwaga \($0)") }
    }

    func testReadyToMerge() {
        let content = MRNotificationContent(.readyToMerge(readyMR))
        XCTAssertEqual(content.identifier, "ready-574!846")
        XCTAssertEqual(content.title, "Gotowe do mergu · krs-fo-mobile-app !846")
        XCTAssertEqual(content.body, "Build the iOS app with Xcode 27")
        XCTAssertEqual(content.url, readyMR.webURL)
    }

    func testSingleAuthorTitleUsesPolishPlural() {
        let expectations = [
            1: "1 nowa uwaga", 3: "3 nowe uwagi", 11: "11 nowych uwag",
            12: "12 nowych uwag", 22: "22 nowe uwagi", 5: "5 nowych uwag",
        ]
        for (count, phrase) in expectations {
            let content = MRNotificationContent(.reviewNotes(reviewedMR, notes(count)))
            XCTAssertEqual(content.title, "Adam N: \(phrase) · kan-fo-mobile !1514")
        }
    }

    func testSeveralAuthorsOmitName() {
        let content = MRNotificationContent(.reviewNotes(reviewedMR, notes(2) { $0 == 0 ? "Adam N" : "Ewa K" }))
        XCTAssertEqual(content.title, "2 nowe uwagi · kan-fo-mobile !1514")
    }

    func testReviewNotesLinkToFirstNewNote() {
        let content = MRNotificationContent(.reviewNotes(reviewedMR, notes(3)))
        XCTAssertEqual(content.identifier, "notes-921!1514-100")
        XCTAssertEqual(content.url.absoluteString, "https://gl.example/kan/kan-fo-mobile/-/merge_requests/1514#note_100")
        XCTAssertEqual(content.body, "Uwaga 0")
    }

    func testBodyCollapsesWhitespaceAndTruncates() {
        let long = "Gdy  w pauzie\n\nkliknę " + String(repeating: "x", count: 200)
        let content = MRNotificationContent(.reviewNotes(reviewedMR, [ReviewNote(id: 1, authorName: "A", body: long)]))
        XCTAssertTrue(content.body.hasPrefix("Gdy w pauzie kliknę x"))
        XCTAssertEqual(content.body.count, 141)
        XCTAssertTrue(content.body.hasSuffix("…"))
    }

    func testReviewRequested() {
        let candidate = ReviewCandidate(
            projectID: 921, iid: 1520, title: "Fix search loader",
            webURL: URL(string: "https://gl.example/kan/kan-fo-mobile/-/merge_requests/1520")!,
            reference: "kan/kan-fo-mobile!1520", authorID: 8, authorName: "Adam N")
        let content = MRNotificationContent(.reviewRequested(candidate))
        XCTAssertEqual(content.identifier, "review-921!1520")
        XCTAssertEqual(content.title, "Do review · kan-fo-mobile !1520")
        XCTAssertEqual(content.body, "Fix search loader — Adam N")
        XCTAssertEqual(content.url, candidate.webURL)
    }
}
