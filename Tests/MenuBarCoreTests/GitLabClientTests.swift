import XCTest
@testable import MenuBarCore

final class GitLabClientTests: XCTestCase {
    override func tearDown() { StubURLProtocol.handler = nil; super.tearDown() }

    func testFetchOpenMRCountReadsXTotalHeader() async throws {
        StubURLProtocol.handler = { req in
            XCTAssertEqual(req.url!.path, "/api/v4/merge_requests")
            XCTAssertTrue(req.url!.query!.contains("scope=created_by_me"))
            XCTAssertEqual(req.value(forHTTPHeaderField: "PRIVATE-TOKEN"), "tok")
            return .init(statusCode: 200, headers: ["X-Total": "8"], body: Data("[]".utf8))
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let count = try await client.fetchOpenMRCount()
        XCTAssertEqual(count, 8)
    }

    private static func mrJSON(iid: Int, notes: Int = 0, authorID: Int = 7) -> String {
        #"{"id":\#(iid + 1000),"project_id":1,"iid":\#(iid),"title":"MR \#(iid)","web_url":"https://gl.example/krs/app/-/merge_requests/\#(iid)","references":{"full":"krs/app!\#(iid)"},"author":{"id":\#(authorID)},"user_notes_count":\#(notes)}"#
    }

    private static func approvals(_ count: Int) -> Data {
        Data(#"{"approved_by":[\#(Array(repeating: #"{"user":{"id":99}}"#, count: count).joined(separator: ","))]}"#.utf8)
    }

    func testOpenMergeRequestsMarkReadyFromApprovals() async throws {
        StubURLProtocol.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/merge_requests/10/approvals") { return .init(statusCode: 200, body: Self.approvals(2)) }
            if path.hasSuffix("/merge_requests/11/approvals") { return .init(statusCode: 200, body: Self.approvals(1)) }
            if path == "/api/v4/merge_requests" {
                return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 10)),\(Self.mrJSON(iid: 11))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.map(\.iid), [10, 11])
        XCTAssertEqual(mrs.map(\.isReady), [true, false])
        XCTAssertEqual(mrs[0].title, "MR 10")
        XCTAssertEqual(mrs[0].webURL, URL(string: "https://gl.example/krs/app/-/merge_requests/10"))
        XCTAssertEqual(mrs[0].reference, "krs/app!10")
        XCTAssertEqual(mrs[0].key, "1!10")
    }

    func testOpenMergeRequestsFollowPaginationViaNextPageHeader() async throws {
        StubURLProtocol.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(2)) }
            if path == "/api/v4/merge_requests" {
                if (req.url!.query ?? "").contains("page=2") {
                    return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 11))]".utf8))
                }
                return .init(statusCode: 200, headers: ["X-Next-Page": "2"], body: Data("[\(Self.mrJSON(iid: 10))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.map(\.iid), [10, 11])
        XCTAssertEqual(mrs.filter(\.isReady).count, 2)
    }

    func testReviewNotesFilterSystemSelfAndBots() async throws {
        let notes = """
        [
          {"id":56,"system":true,"body":"approved this merge request","author":{"id":9,"name":"Adam N","username":"adam"}},
          {"id":55,"system":false,"body":"my reply","author":{"id":7,"name":"Me","username":"me"}},
          {"id":54,"system":false,"body":"## PR Reviewer Guide","author":{"id":3,"name":"runner","username":"gitlab-runner"}},
          {"id":53,"system":false,"body":"bot text","author":{"id":4,"name":"Bot","username":"project_12_bot_abc"}},
          {"id":52,"system":false,"body":"deps","author":{"id":5,"name":"Renovate","username":"renovate","bot":true}},
          {"id":50,"system":false,"body":"Please rename this","author":{"id":9,"name":"Adam N","username":"adam"}}
        ]
        """
        var notesQuery: String?
        StubURLProtocol.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(0)) }
            if path == "/api/v4/projects/1/merge_requests/10/notes" {
                notesQuery = req.url!.query
                return .init(statusCode: 200, body: Data(notes.utf8))
            }
            if path == "/api/v4/merge_requests" {
                return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 10, notes: 6))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session(), includeReviewNotes: true)
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.first?.reviewNotes, .loaded([ReviewNote(id: 50, authorName: "Adam N", body: "Please rename this")]))
        XCTAssertTrue(notesQuery?.contains("sort=desc") ?? false)
    }

    func testBotFilterMatchesOnlyGitLabBotAccountsNotSimilarHumanHandles() {
        func note(_ username: String) -> GitLabClient.Note {
            .init(id: 1, body: "x", system: false, author: .init(id: 2, name: username, username: username, bot: nil))
        }
        XCTAssertFalse(GitLabClient.isReviewNote(note("project_12_bot_abc"), mrAuthorID: 7))
        XCTAssertFalse(GitLabClient.isReviewNote(note("group_5_bot_9f3e"), mrAuthorID: 7))
        XCTAssertFalse(GitLabClient.isReviewNote(note("project_12_bot"), mrAuthorID: 7))
        XCTAssertFalse(GitLabClient.isReviewNote(note("project_12_bot2"), mrAuthorID: 7))
        XCTAssertTrue(GitLabClient.isReviewNote(note("anna_botha"), mrAuthorID: 7))
        XCTAssertTrue(GitLabClient.isReviewNote(note("k_bottomley"), mrAuthorID: 7))
    }

    func testReviewNotesUnavailableWhenNotesRequestFails() async throws {
        StubURLProtocol.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(2)) }
            if path.hasSuffix("/notes") { return .init(statusCode: 500) }
            if path == "/api/v4/merge_requests" {
                return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 10, notes: 3))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session(), includeReviewNotes: true)
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.first?.reviewNotes, .unavailable)
        XCTAssertEqual(mrs.first?.isReady, true)
    }

    func testReviewNotesSkippedWhenNoComments() async throws {
        var notesRequested = false
        StubURLProtocol.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(0)) }
            if path.hasSuffix("/notes") { notesRequested = true; return .init(statusCode: 200, body: Data("[]".utf8)) }
            if path == "/api/v4/merge_requests" {
                return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 10, notes: 0))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session(), includeReviewNotes: true)
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.first?.reviewNotes, .loaded([]))
        XCTAssertFalse(notesRequested)
    }

    func testReviewNotesDisabledByDefault() async throws {
        var notesRequested = false
        StubURLProtocol.handler = { req in
            let path = req.url!.path
            if path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(0)) }
            if path.hasSuffix("/notes") { notesRequested = true; return .init(statusCode: 200, body: Data("[]".utf8)) }
            if path == "/api/v4/merge_requests" {
                return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 10, notes: 4))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.first?.reviewNotes, .disabled)
        XCTAssertFalse(notesRequested)
    }

    func testShortReference() {
        let mr = MergeRequestActivity(
            projectID: 574, iid: 846, title: "t", webURL: URL(string: "https://gl.example/x")!,
            reference: "krs/krs-fo-mobile-app!846", isReady: false, reviewNotes: .disabled)
        XCTAssertEqual(mr.shortReference, "krs-fo-mobile-app !846")
    }

    func testFetchOpenMRCountThrowsStatusOn401() async {
        StubURLProtocol.handler = { _ in .init(statusCode: 401) }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        do {
            _ = try await client.fetchOpenMRCount()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? GitLabError, .status(401))
        }
    }

    func testFetchOpenMRCountThrowsMissingTotalWhenHeaderAbsent() async {
        StubURLProtocol.handler = { _ in .init(statusCode: 200, body: Data("[]".utf8)) }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        do {
            _ = try await client.fetchOpenMRCount()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? GitLabError, .missingTotal)
        }
    }

    func testFetchOpenMRCountThrowsMissingTotalWhenHeaderNonNumeric() async {
        StubURLProtocol.handler = { _ in .init(statusCode: 200, headers: ["X-Total": "abc"], body: Data("[]".utf8)) }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        do {
            _ = try await client.fetchOpenMRCount()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? GitLabError, .missingTotal)
        }
    }

    func testStatus401DescriptionMentionsToken() {
        XCTAssertTrue(GitLabError.status(401).description.contains("401"))
        XCTAssertTrue(GitLabError.status(401).description.lowercased().contains("token"))
    }

    func testHasMyMergeRequestSendsSearchQueryAndReadsTotal() async throws {
        StubURLProtocol.handler = { req in
            XCTAssertEqual(req.url!.path, "/api/v4/merge_requests")
            let query = req.url!.query!
            XCTAssertTrue(query.contains("scope=created_by_me"))
            XCTAssertTrue(query.contains("state=all"))
            XCTAssertTrue(query.contains("search=SOFKRS-1234"))
            XCTAssertTrue(query.contains("created_before=2026-01-10"))
            return .init(statusCode: 200, headers: ["X-Total": "1"], body: Data("[]".utf8))
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let cutoff = JiraClient.changelogDateFormatter.date(from: "2026-01-10T10:00:00.000+0000")!
        let found = try await client.hasMyMergeRequest(referencing: "SOFKRS-1234", createdBefore: cutoff)
        XCTAssertTrue(found)
    }

    func testHasMyMergeRequestIsFalseOnZeroTotal() async throws {
        StubURLProtocol.handler = { _ in .init(statusCode: 200, headers: ["X-Total": "0"], body: Data("[]".utf8)) }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let found = try await client.hasMyMergeRequest(referencing: "SOFKRS-1", createdBefore: .distantFuture)
        XCTAssertFalse(found)
    }

    func testHasMyMergeRequestThrowsOnHTTPError() async {
        StubURLProtocol.handler = { _ in .init(statusCode: 500) }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        do {
            _ = try await client.hasMyMergeRequest(referencing: "SOFKRS-1", createdBefore: .distantFuture)
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? GitLabError, .status(500))
        }
    }

    private static func candidateJSON(project: Int = 1, iid: Int, authorID: Int = 8) -> String {
        #"{"id":\#(iid + 5000),"project_id":\#(project),"iid":\#(iid),"title":"Review \#(iid)","web_url":"https://gl.example/kan/kan-fo-mobile/-/merge_requests/\#(iid)","references":{"full":"kan/kan-fo-mobile!\#(iid)"},"author":{"id":\#(authorID),"name":"Adam N"},"user_notes_count":0}"#
    }

    private static let candidate = ReviewCandidate(
        projectID: 1, iid: 20, title: "Review 20", webURL: URL(string: "https://gl.example/mr/20")!,
        reference: "kan/kan-fo-mobile!20", authorID: 8, authorName: "Adam N")

    func testCurrentUserIDReadsUserEndpoint() async throws {
        StubURLProtocol.handler = { req in
            XCTAssertEqual(req.url!.path, "/api/v4/user")
            return .init(statusCode: 200, body: Data(#"{"id":5,"username":"me"}"#.utf8))
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let id = try await client.currentUserID()
        XCTAssertEqual(id, 5)
    }

    func testReviewCandidatesMergeReviewerAndRepositorySourcesDeduplicated() async throws {
        var reviewerQuery: String?
        var repoPath: String?
        StubURLProtocol.handler = { req in
            if req.url!.path == "/api/v4/merge_requests" {
                reviewerQuery = req.url!.query
                return .init(statusCode: 200, body: Data("[\(Self.candidateJSON(iid: 20))]".utf8))
            }
            if req.url!.absoluteString.contains("/api/v4/projects/kan%2Fkan-fo-mobile/merge_requests") {
                repoPath = req.url!.absoluteString
                XCTAssertTrue(req.url!.query!.contains("wip=no"))
                return .init(statusCode: 200, body: Data("[\(Self.candidateJSON(iid: 20)),\(Self.candidateJSON(iid: 21))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let batch = try await client.reviewCandidates(reviewerID: 5, repositories: ["kan/kan-fo-mobile"])
        XCTAssertEqual(batch.candidates.map(\.iid), [20, 21])
        XCTAssertEqual(batch.candidates.last?.authorName, "Adam N")
        XCTAssertEqual(batch.sources["1!20"], [.reviewer, .repository("kan/kan-fo-mobile")])
        XCTAssertEqual(batch.sources["1!21"], [.repository("kan/kan-fo-mobile")])
        XCTAssertEqual(batch.loadedSources, [.reviewer, .repository("kan/kan-fo-mobile")])
        XCTAssertTrue(reviewerQuery?.contains("reviewer_id=5") ?? false)
        XCTAssertTrue(reviewerQuery?.contains("scope=all") ?? false)
        XCTAssertTrue(reviewerQuery?.contains("wip=no") ?? false)
        XCTAssertNotNil(repoPath)
    }

    func testReviewCandidatesSkipFailingRepository() async throws {
        StubURLProtocol.handler = { req in
            let url = req.url!.absoluteString
            if url.contains("projects/kan%2Ftypo/") { return .init(statusCode: 404) }
            if url.contains("projects/kan%2Fkan-fo-mobile/") {
                return .init(statusCode: 200, body: Data("[\(Self.candidateJSON(iid: 30))]".utf8))
            }
            return .init(statusCode: 500)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let batch = try await client.reviewCandidates(reviewerID: nil, repositories: ["kan/typo", "kan/kan-fo-mobile"])
        XCTAssertEqual(batch.candidates.map(\.iid), [30])
        XCTAssertEqual(batch.loadedSources, [.repository("kan/kan-fo-mobile")])
    }

    func testHasReviewTrueWhenApprovedByMe() async throws {
        StubURLProtocol.handler = { req in
            if req.url!.path.hasSuffix("/approvals") {
                return .init(statusCode: 200, body: Data(#"{"approved_by":[{"user":{"id":3}},{"user":{"id":5}}]}"#.utf8))
            }
            return .init(statusCode: 200, body: Data("[]".utf8))
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let reviewed = try await client.hasReview(by: 5, on: Self.candidate)
        XCTAssertTrue(reviewed)
    }

    func testHasReviewTrueWhenMyNoteExists() async throws {
        StubURLProtocol.handler = { req in
            if req.url!.path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(0)) }
            if req.url!.path == "/api/v4/projects/1/merge_requests/20/notes" {
                return .init(statusCode: 200, body: Data(#"[{"id":1,"system":false,"body":"nit","author":{"id":5,"name":"Me","username":"me"}}]"#.utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let reviewed = try await client.hasReview(by: 5, on: Self.candidate)
        XCTAssertTrue(reviewed)
    }

    func testHasReviewReadsNotesWhenApprovalsFail() async throws {
        StubURLProtocol.handler = { req in
            if req.url!.path.hasSuffix("/approvals") { return .init(statusCode: 500) }
            if req.url!.path.hasSuffix("/notes") {
                return .init(statusCode: 200, body: Data(#"[{"id":1,"system":false,"body":"nit","author":{"id":5,"name":"Me","username":"me"}}]"#.utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let reviewed = try await client.hasReview(by: 5, on: Self.candidate)
        XCTAssertTrue(reviewed)
    }

    func testReadyCountToleratesApprovalsWithoutUser() async throws {
        StubURLProtocol.handler = { req in
            if req.url!.path.hasSuffix("/approvals") {
                return .init(statusCode: 200, body: Data(#"{"approved_by":[{},{}]}"#.utf8))
            }
            if req.url!.path == "/api/v4/merge_requests" {
                return .init(statusCode: 200, body: Data("[\(Self.mrJSON(iid: 10))]".utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let mrs = try await client.fetchMyOpenMergeRequests()
        XCTAssertEqual(mrs.map(\.isReady), [true])
    }

    func testHasReviewFalseWhenOnlyOthersAndSystemNotes() async throws {
        StubURLProtocol.handler = { req in
            if req.url!.path.hasSuffix("/approvals") { return .init(statusCode: 200, body: Self.approvals(1)) }
            if req.url!.path.hasSuffix("/notes") {
                return .init(statusCode: 200, body: Data(#"[{"id":1,"system":true,"body":"assigned to @me","author":{"id":5,"name":"Me","username":"me"}},{"id":2,"system":false,"body":"x","author":{"id":8,"name":"Adam","username":"adam"}}]"#.utf8))
            }
            return .init(statusCode: 404)
        }
        let client = GitLabClient(host: "gl.example", token: "tok", session: StubURLProtocol.session())
        let reviewed = try await client.hasReview(by: 5, on: Self.candidate)
        XCTAssertFalse(reviewed)
    }
}
