import Foundation

public struct ReviewNote: Equatable, Sendable {
    public let id: Int
    public let authorName: String
    public let body: String

    public init(id: Int, authorName: String, body: String) {
        self.id = id
        self.authorName = authorName
        self.body = body
    }
}

public enum ReviewNotes: Equatable, Sendable {
    case disabled
    case unavailable
    case loaded([ReviewNote])
}

public struct MergeRequestActivity: Equatable, Sendable {
    public let projectID: Int
    public let iid: Int
    public let title: String
    public let webURL: URL
    public let reference: String
    public let isReady: Bool
    public let reviewNotes: ReviewNotes

    public init(
        projectID: Int, iid: Int, title: String, webURL: URL,
        reference: String, isReady: Bool, reviewNotes: ReviewNotes
    ) {
        self.projectID = projectID
        self.iid = iid
        self.title = title
        self.webURL = webURL
        self.reference = reference
        self.isReady = isReady
        self.reviewNotes = reviewNotes
    }

    public var key: String { "\(projectID)!\(iid)" }

    public var shortReference: String { Self.shortReference(reference, iid: iid) }

    static func shortReference(_ reference: String, iid: Int) -> String {
        let projectPath = reference.split(separator: "!").first ?? ""
        let projectName = projectPath.split(separator: "/").last.map(String.init) ?? ""
        return "\(projectName) !\(iid)"
    }
}
