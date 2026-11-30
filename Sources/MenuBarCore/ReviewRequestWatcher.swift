import Foundation

@MainActor
public final class ReviewRequestWatcher {
    private struct State: Codable {
        var seenAt: [String: Date] = [:]
    }

    private let client: any ReviewRequestFetching
    private let asReviewer: Bool
    private let repositories: [String]
    private let defaults: UserDefaults
    private let stateKey: String
    private let now: () -> Date

    public init(
        client: any ReviewRequestFetching,
        account: String,
        asReviewer: Bool,
        repositories: [String],
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init
    ) {
        self.client = client
        self.asReviewer = asReviewer
        self.repositories = repositories
        self.defaults = defaults
        self.stateKey = "reviewRequests.\(account)"
        self.now = now
    }

    public func newRequests() async throws -> [ReviewCandidate] {
        let me = try await client.currentUserID()
        let candidates = try await client.reviewCandidates(reviewerID: asReviewer ? me : nil, repositories: repositories)
        let previous = loadState()
        let refreshedAt = now()
        var next = State()
        next.seenAt = previous?.seenAt.filter {
            refreshedAt.timeIntervalSince($0.value) < MRNotificationTracker.absentMRRetention
        } ?? [:]
        let unseen = candidates.filter { next.seenAt[$0.key] == nil && $0.authorID != me }
        candidates.forEach { next.seenAt[$0.key] = refreshedAt }
        saveState(next)

        guard previous != nil else { return [] }

        var requests: [ReviewCandidate] = []
        for candidate in unseen where await !hasMyReview(candidate, me: me) {
            requests.append(candidate)
        }
        return requests
    }

    private func hasMyReview(_ candidate: ReviewCandidate, me: Int) async -> Bool {
        (try? await client.hasReview(by: me, on: candidate)) ?? false
    }

    private func loadState() -> State? {
        guard let data = defaults.data(forKey: stateKey) else { return nil }

        return try? JSONDecoder().decode(State.self, from: data)
    }

    private func saveState(_ state: State) {
        guard let data = try? JSONEncoder().encode(state) else { return }

        defaults.set(data, forKey: stateKey)
    }
}
