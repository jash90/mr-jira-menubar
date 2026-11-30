import Foundation

public struct ReviewCandidate: Equatable, Sendable {
    public let projectID: Int
    public let iid: Int
    public let title: String
    public let webURL: URL
    public let reference: String
    public let authorID: Int
    public let authorName: String

    public init(
        projectID: Int, iid: Int, title: String, webURL: URL,
        reference: String, authorID: Int, authorName: String
    ) {
        self.projectID = projectID
        self.iid = iid
        self.title = title
        self.webURL = webURL
        self.reference = reference
        self.authorID = authorID
        self.authorName = authorName
    }

    public var key: String { "\(projectID)!\(iid)" }

    public var shortReference: String { MergeRequestActivity.shortReference(reference, iid: iid) }
}

public protocol ReviewRequestFetching: Sendable {
    func currentUserID() async throws -> Int
    func reviewCandidates(reviewerID: Int?, repositories: [String]) async throws -> [ReviewCandidate]
    func hasReview(by userID: Int, on candidate: ReviewCandidate) async throws -> Bool
}
