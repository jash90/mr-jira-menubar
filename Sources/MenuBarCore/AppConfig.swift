import Foundation

/// Strips scheme, path and surrounding whitespace from user-entered host input so it is
/// safe to feed into `URLComponents.host` (which yields a nil `url` otherwise → force-unwrap trap).
public func normalizedHost(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let withoutScheme = trimmed
        .replacingOccurrences(of: "https://", with: "")
        .replacingOccurrences(of: "http://", with: "")
    let authority = withoutScheme.split(separator: "/").first.map(String.init) ?? ""
    return authority.split(separator: "@").last.map(String.init) ?? authority
}

public struct AppConfig: Equatable, Sendable {
    public var gitlabHost: String
    public var gitlabToken: String
    public var jiraHost: String
    public var jiraToken: String
    public var githubHost: String
    public var githubToken: String
    public var gitlabEnabled: Bool
    public var githubEnabled: Bool
    public var enabledCounters: Set<StatusCounter>
    public var notifyReadyToMerge: Bool
    public var notifyReviewNotes: Bool
    public var notifyReviewRequests: Bool
    public var reviewRepositories: [String]

    public static let defaultGitLabHost = ""
    public static let defaultJiraHost = ""
    public static let defaultGitHubHost = "api.github.com"

    public init(
        gitlabHost: String = defaultGitLabHost,
        gitlabToken: String = "",
        jiraHost: String = defaultJiraHost,
        jiraToken: String = "",
        githubHost: String = defaultGitHubHost,
        githubToken: String = "",
        gitlabEnabled: Bool = true,
        githubEnabled: Bool = true,
        enabledCounters: Set<StatusCounter> = Set(StatusCounter.allCases),
        notifyReadyToMerge: Bool = true,
        notifyReviewNotes: Bool = true,
        notifyReviewRequests: Bool = true,
        reviewRepositories: [String] = []
    ) {
        self.gitlabHost = gitlabHost
        self.gitlabToken = gitlabToken
        self.jiraHost = jiraHost
        self.jiraToken = jiraToken
        self.githubHost = githubHost
        self.githubToken = githubToken
        self.gitlabEnabled = gitlabEnabled
        self.githubEnabled = githubEnabled
        self.enabledCounters = enabledCounters
        self.notifyReadyToMerge = notifyReadyToMerge
        self.notifyReviewNotes = notifyReviewNotes
        self.notifyReviewRequests = notifyReviewRequests
        self.reviewRepositories = reviewRepositories
    }

    public static func repositories(fromLines text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    public var gitlabActive: Bool { gitlabEnabled && !gitlabHost.isEmpty && !gitlabToken.isEmpty }
    public var jiraActive: Bool { !jiraHost.isEmpty && !jiraToken.isEmpty }
    public var githubActive: Bool { githubEnabled && !githubHost.isEmpty && !githubToken.isEmpty }
    public var hasAnySource: Bool { gitlabActive || jiraActive || githubActive }

    public var isComplete: Bool {
        !gitlabHost.isEmpty && !gitlabToken.isEmpty && !jiraHost.isEmpty && !jiraToken.isEmpty
    }
}
