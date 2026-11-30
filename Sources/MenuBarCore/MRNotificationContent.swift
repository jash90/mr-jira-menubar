import Foundation

public struct MRNotificationContent: Equatable, Sendable {
    static let bodyLimit = 140

    public let identifier: String
    public let title: String
    public let body: String
    public let url: URL

    public init(_ event: MRNotificationEvent) {
        switch event {
        case .readyToMerge(let mr):
            identifier = "ready-\(mr.key)"
            title = "Gotowe do mergu · \(mr.shortReference)"
            body = mr.title
            url = mr.webURL
        case .reviewNotes(let mr, let notes):
            let first = notes.first
            let authors = Set(notes.map(\.authorName))
            let summary = Self.remarkCount(notes.count)
            let byline = authors.count == 1 ? "\(first?.authorName ?? ""): " : ""
            identifier = "notes-\(mr.key)-\(first?.id ?? 0)"
            title = "\(byline)\(summary) · \(mr.shortReference)"
            body = Self.excerpt(first?.body ?? "")
            url = first.flatMap { URL(string: "\(mr.webURL.absoluteString)#note_\($0.id)") } ?? mr.webURL
        case .reviewRequested(let candidate):
            identifier = "review-\(candidate.key)"
            title = "Do review · \(candidate.shortReference)"
            body = "\(candidate.title) — \(candidate.authorName)"
            url = candidate.webURL
        }
    }

    static func remarkCount(_ count: Int) -> String {
        let lastDigit = count % 10
        let lastTwoDigits = count % 100
        let isPaucal = (2...4).contains(lastDigit) && !(12...14).contains(lastTwoDigits)

        if count == 1 { return "1 nowa uwaga" }

        return isPaucal ? "\(count) nowe uwagi" : "\(count) nowych uwag"
    }

    static func excerpt(_ text: String) -> String {
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")

        guard collapsed.count > bodyLimit else { return collapsed }

        return collapsed.prefix(bodyLimit) + "…"
    }
}
