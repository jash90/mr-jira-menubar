import Foundation

@MainActor
public final class ReviewRequestWatcher {
    private struct State: Codable {
        var seenAt: [String: Date] = [:]
        var baselinedSources: Set<ReviewSource> = []
        var lastRunAt: Date
    }

    public let account: String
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
        self.account = account
        self.client = client
        self.asReviewer = asReviewer
        self.repositories = repositories
        self.defaults = defaults
        self.stateKey = "reviewRequests.\(account)"
        self.now = now
    }

    public func newRequests() async throws -> [ReviewCandidate] {
        let me = try await client.currentUserID()
        let batch = try await client.reviewCandidates(reviewerID: asReviewer ? me : nil, repositories: repositories)
        let refreshedAt = now()
        let retention = MRNotificationTracker.absentMRRetention
        let previous = loadState().flatMap { refreshedAt.timeIntervalSince($0.lastRunAt) < retention ? $0 : nil }
        let baselined = (previous?.baselinedSources ?? []).intersection(configuredSources)
        var next = State(lastRunAt: refreshedAt)
        next.seenAt = previous?.seenAt.filter { refreshedAt.timeIntervalSince($0.value) < retention } ?? [:]
        next.baselinedSources = baselined.union(batch.loadedSources)
        let unseen = batch.candidates.filter { candidate in
            let isFromBaselinedSource = !(batch.sources[candidate.key] ?? []).isDisjoint(with: baselined)
            return next.seenAt[candidate.key] == nil && candidate.authorID != me && isFromBaselinedSource
        }
        batch.candidates.forEach { next.seenAt[$0.key] = refreshedAt }
        saveState(next)

        var requests: [ReviewCandidate] = []
        for candidate in unseen where await !hasMyReview(candidate, me: me) {
            requests.append(candidate)
        }
        return requests
    }

    private var configuredSources: Set<ReviewSource> {
        var sources = Set(repositories.map(ReviewSource.repository))

        if asReviewer { sources.insert(.reviewer) }

        return sources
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
