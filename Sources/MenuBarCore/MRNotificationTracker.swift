import CryptoKit
import Foundation

public enum MRNotificationEvent: Equatable, Sendable {
    case readyToMerge(MergeRequestActivity)
    case reviewNotes(MergeRequestActivity, [ReviewNote])
    case reviewRequested(ReviewCandidate)
}

@MainActor
public final class MRNotificationTracker {
    static let absentMRRetention: TimeInterval = 7 * 24 * 60 * 60

    private struct State: Codable {
        var seenAt: [String: Date] = [:]
        var ready: Set<String> = []
        var lastNoteIDs: [String: Int] = [:]
    }

    private let defaults: UserDefaults
    private let stateKey: String
    private let now: () -> Date

    public init(account: String, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
        self.stateKey = "mrNotifications.\(account)"
    }

    public static func accountID(host: String, token: String) -> String {
        let digest = SHA256.hash(data: Data(token.utf8))
        let fingerprint = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(host)#\(fingerprint)"
    }

    public func events(for mergeRequests: [MergeRequestActivity]) -> [MRNotificationEvent] {
        let previous = loadState()
        let refreshedAt = now()
        let currentKeys = Set(mergeRequests.map(\.key))
        let retained = previous?.seenAt.filter { refreshedAt.timeIntervalSince($0.value) < Self.absentMRRetention } ?? [:]
        let brieflyAbsent = Set(retained.keys).subtracting(currentKeys)
        var next = State()
        next.seenAt = retained
        currentKeys.forEach { next.seenAt[$0] = refreshedAt }
        next.ready = previous?.ready.intersection(brieflyAbsent) ?? []
        next.lastNoteIDs = previous?.lastNoteIDs.filter { brieflyAbsent.contains($0.key) } ?? [:]
        var events: [MRNotificationEvent] = []

        for mr in mergeRequests {
            if mr.isReady {
                next.ready.insert(mr.key)

                if let previous, !previous.ready.contains(mr.key) { events.append(.readyToMerge(mr)) }
            }

            let isNewSinceLastRefresh = previous != nil && retained[mr.key] == nil
            let lastSeen = previous?.lastNoteIDs[mr.key] ?? (isNewSinceLastRefresh ? 0 : nil)
            switch mr.reviewNotes {
            case .disabled:
                break
            case .unavailable:
                next.lastNoteIDs[mr.key] = lastSeen
            case .loaded(let notes):
                next.lastNoteIDs[mr.key] = max(lastSeen ?? 0, notes.map(\.id).max() ?? 0)

                guard let lastSeen else { continue }

                let fresh = notes.filter { $0.id > lastSeen }.sorted { $0.id < $1.id }

                if !fresh.isEmpty { events.append(.reviewNotes(mr, fresh)) }
            }
        }

        saveState(next)
        return events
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
