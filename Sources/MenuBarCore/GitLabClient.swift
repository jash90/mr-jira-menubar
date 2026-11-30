import Foundation

public protocol GitLabFetching: Sendable {
    func fetchOpenMRCount() async throws -> Int
    func fetchMyOpenMergeRequests() async throws -> [MergeRequestActivity]
}

public enum GitLabError: Error, Equatable, CustomStringConvertible {
    case badResponse
    case missingTotal
    case status(Int)

    public var description: String {
        switch self {
        case .badResponse: return "GitLab: nieprawidłowa odpowiedź serwera"
        case .missingTotal: return "GitLab: brak nagłówka X-Total"
        case .status(let code):
            return code == 401
                ? "GitLab 401 — token wygasł lub został zmieniony"
                : "GitLab HTTP \(code)"
        }
    }
}

public protocol MergeRequestLookup: Sendable {
    func hasMyMergeRequest(referencing key: String, createdBefore: Date) async throws -> Bool
}

public struct GitLabClient: GitLabFetching, MergeRequestLookup, Sendable {
    public let host: String
    let token: String
    let session: URLSession
    let approvalThreshold: Int
    let includeReviewNotes: Bool

    public init(
        host: String,
        token: String,
        session: URLSession = .shared,
        approvalThreshold: Int = 2,
        includeReviewNotes: Bool = false
    ) {
        self.host = normalizedHost(host)
        self.token = token
        self.session = session
        self.approvalThreshold = approvalThreshold
        self.includeReviewNotes = includeReviewNotes
    }

    func request(_ path: String, query: [URLQueryItem]) -> URLRequest {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = host
        comps.percentEncodedPath = "/api/v4" + path
        comps.queryItems = query.isEmpty ? nil : query
        var req = URLRequest(url: comps.url!)
        req.setValue(token, forHTTPHeaderField: "PRIVATE-TOKEN")
        return req
    }

    public func fetchOpenMRCount() async throws -> Int {
        let req = request("/merge_requests", query: [
            .init(name: "scope", value: "created_by_me"),
            .init(name: "state", value: "opened"),
            .init(name: "per_page", value: "1"),
        ])
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitLabError.badResponse }
        guard http.statusCode == 200 else { throw GitLabError.status(http.statusCode) }
        guard let total = http.value(forHTTPHeaderField: "X-Total"), let n = Int(total) else {
            throw GitLabError.missingTotal
        }
        return n
    }

    static let createdBeforeFormatter = ISO8601DateFormatter()

    public func hasMyMergeRequest(referencing key: String, createdBefore: Date) async throws -> Bool {
        let req = request("/merge_requests", query: [
            .init(name: "scope", value: "created_by_me"),
            .init(name: "state", value: "all"),
            .init(name: "search", value: key),
            .init(name: "created_before", value: Self.createdBeforeFormatter.string(from: createdBefore)),
            .init(name: "per_page", value: "1"),
        ])
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitLabError.badResponse }
        guard http.statusCode == 200 else { throw GitLabError.status(http.statusCode) }
        guard let total = http.value(forHTTPHeaderField: "X-Total"), let n = Int(total) else {
            throw GitLabError.missingTotal
        }
        return n > 0
    }

    struct MRRef: Decodable {
        struct References: Decodable { let full: String }
        struct Author: Decodable {
            let id: Int
            let name: String?
        }

        let project_id: Int
        let iid: Int
        let title: String
        let web_url: URL
        let references: References
        let author: Author
        let user_notes_count: Int
    }
    struct Approvals: Decodable { let approved_by: [ApprovedBy] }
    struct ApprovedBy: Decodable {
        struct User: Decodable { let id: Int }

        let user: User?
    }
    struct Note: Decodable {
        struct Author: Decodable {
            let id: Int
            let name: String
            let username: String
            let bot: Bool?
        }

        let id: Int
        let body: String
        let system: Bool
        let author: Author
    }

    static let botUsernames: Set<String> = ["gitlab-runner"]
    static let botAccountPattern = #/^(project|group)_\d+_bot\d*(_.*)?$/#

    public func fetchMyOpenMergeRequests() async throws -> [MergeRequestActivity] {
        let mrs = try await fetchMyOpenMRs()
        let activities = try await withThrowingTaskGroup(of: (Int, MergeRequestActivity).self) { group in
            for (index, mr) in mrs.enumerated() {
                group.addTask { (index, try await self.activity(for: mr)) }
            }
            var result: [(Int, MergeRequestActivity)] = []
            for try await item in group { result.append(item) }
            return result
        }
        return activities.sorted { $0.0 < $1.0 }.map(\.1)
    }

    func activity(for mr: MRRef) async throws -> MergeRequestActivity {
        async let ready = isReady(mr)
        async let notes = reviewNotes(for: mr)
        return MergeRequestActivity(
            projectID: mr.project_id,
            iid: mr.iid,
            title: mr.title,
            webURL: mr.web_url,
            reference: mr.references.full,
            isReady: try await ready,
            reviewNotes: await notes)
    }

    func reviewNotes(for mr: MRRef) async -> ReviewNotes {
        guard includeReviewNotes else { return .disabled }

        guard mr.user_notes_count > 0 else { return .loaded([]) }

        do {
            let review = try await fetchNotes(for: mr)
                .filter { Self.isReviewNote($0, mrAuthorID: mr.author.id) }
                .map { ReviewNote(id: $0.id, authorName: $0.author.name, body: $0.body) }
            return .loaded(review)
        } catch {
            NSLog("%@", "GitLabClient: notes for \(mr.references.full) unavailable: \(error)")
            return .unavailable
        }
    }

    static func isReviewNote(_ note: Note, mrAuthorID: Int) -> Bool {
        let author = note.author
        let isBot = author.bot == true
            || botUsernames.contains(author.username)
            || author.username.wholeMatch(of: botAccountPattern) != nil
        return !note.system && author.id != mrAuthorID && !isBot
    }

    func fetchNotes(for mr: MRRef) async throws -> [Note] {
        try await fetchNotes(projectID: mr.project_id, iid: mr.iid)
    }

    func fetchNotes(projectID: Int, iid: Int) async throws -> [Note] {
        let req = request("/projects/\(projectID)/merge_requests/\(iid)/notes", query: [
            .init(name: "sort", value: "desc"),
            .init(name: "order_by", value: "created_at"),
            .init(name: "per_page", value: "100"),
        ])
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitLabError.badResponse }
        guard http.statusCode == 200 else { throw GitLabError.status(http.statusCode) }
        return try JSONDecoder().decode([Note].self, from: data)
    }

    func fetchMyOpenMRs() async throws -> [MRRef] {
        try await fetchAllPages("/merge_requests", query: [
            .init(name: "scope", value: "created_by_me"),
            .init(name: "state", value: "opened"),
        ])
    }

    func fetchAllPages(_ path: String, query: [URLQueryItem]) async throws -> [MRRef] {
        var page = 1
        var result: [MRRef] = []
        while true {
            let req = request(path, query: query + [
                .init(name: "per_page", value: "100"),
                .init(name: "page", value: String(page)),
            ])
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { throw GitLabError.badResponse }
            guard http.statusCode == 200 else { throw GitLabError.status(http.statusCode) }
            result.append(contentsOf: try JSONDecoder().decode([MRRef].self, from: data))
            guard let next = http.value(forHTTPHeaderField: "X-Next-Page"),
                  !next.isEmpty, let np = Int(next) else { break }
            page = np
        }
        return result
    }

    func isReady(_ mr: MRRef) async throws -> Bool {
        try await approvals(projectID: mr.project_id, iid: mr.iid).count >= approvalThreshold
    }

    func approvals(projectID: Int, iid: Int) async throws -> [ApprovedBy] {
        let req = request("/projects/\(projectID)/merge_requests/\(iid)/approvals", query: [])
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw GitLabError.badResponse }
        guard http.statusCode == 200 else { throw GitLabError.status(http.statusCode) }
        return try JSONDecoder().decode(Approvals.self, from: data).approved_by
    }
}

extension GitLabClient: ReviewRequestFetching {
    struct CurrentUser: Decodable { let id: Int }

    static let openNonDraft: [URLQueryItem] = [
        .init(name: "state", value: "opened"),
        .init(name: "wip", value: "no"),
    ]

    public func currentUserID() async throws -> Int {
        let (data, response) = try await session.data(for: request("/user", query: []))
        guard let http = response as? HTTPURLResponse else { throw GitLabError.badResponse }
        guard http.statusCode == 200 else { throw GitLabError.status(http.statusCode) }
        return try JSONDecoder().decode(CurrentUser.self, from: data).id
    }

    public func reviewCandidates(reviewerID: Int?, repositories: [String]) async throws -> ReviewCandidateBatch {
        var batch = ReviewCandidateBatch()

        if let reviewerID {
            let refs = try await fetchAllPages("/merge_requests", query: Self.openNonDraft + [
                .init(name: "scope", value: "all"),
                .init(name: "reviewer_id", value: String(reviewerID)),
            ])
            Self.add(refs, from: .reviewer, to: &batch)
        }

        for repository in repositories {
            do {
                let path = "/projects/\(Self.encodedProjectPath(repository))/merge_requests"
                Self.add(try await fetchAllPages(path, query: Self.openNonDraft), from: .repository(repository), to: &batch)
            } catch {
                NSLog("%@", "GitLabClient: repository \(repository) skipped: \(error)")
            }
        }

        return batch
    }

    static func add(_ refs: [MRRef], from source: ReviewSource, to batch: inout ReviewCandidateBatch) {
        batch.loadedSources.insert(source)
        for ref in refs {
            let candidate = ReviewCandidate(
                projectID: ref.project_id, iid: ref.iid, title: ref.title, webURL: ref.web_url,
                reference: ref.references.full, authorID: ref.author.id, authorName: ref.author.name ?? "")
            batch.add(candidate, from: [source])
        }
    }

    public func hasReview(by userID: Int, on candidate: ReviewCandidate) async throws -> Bool {
        async let approvedBy = try? approvals(projectID: candidate.projectID, iid: candidate.iid)
        async let notes = try? fetchNotes(projectID: candidate.projectID, iid: candidate.iid)
        let hasApproved = await approvedBy?.contains { $0.user?.id == userID }
        let hasCommented = await notes?.contains { !$0.system && $0.author.id == userID }

        if hasApproved == true || hasCommented == true { return true }

        guard hasApproved != nil, hasCommented != nil else { throw GitLabError.badResponse }

        return false
    }

    static func encodedProjectPath(_ path: String) -> String {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.addingPercentEncoding(withAllowedCharacters: unreserved) ?? trimmed
    }
}
