# Review-Request Alerts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:executing-plans. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Alert about new MRs waiting for my review (I am reviewer, or MR is in a listed repo).
**Architecture:** `GitLabClient` gains a `ReviewRequestFetching` conformance (current user, candidate lists, "has my review" check). A `@MainActor ReviewRequestWatcher` in Core diffs candidates against persisted state and returns new unreviewed ones. `AppDelegate` runs it after each successful GitLab refresh and delivers via the existing `MRNotifier`.
**Tech Stack:** Swift 5.9, XCTest + `StubURLProtocol`.
**Spec:** `docs/superpowers/specs/2026-11-30-review-request-alerts-design.md`

## Global Constraints
- Candidate = `state=opened`, `wip=no`, author id != my id. Dedupe by `project_id!iid`.
- Repo paths are URL-encoded (`kan%2Fkan-fo-mobile`) in `/projects/:id/merge_requests`.
- Retention of absent MRs: 7 days (reuse `MRNotificationTracker.absentMRRetention`).
- UI copy Polish; code English; blank lines around `if`/`guard`.

## Review Focus
1. First run with many open MRs → silent. (Task 2)
2. One listed repo 404 → others still produce candidates. (Task 1)
3. MR I already approved/commented on before it was first seen → no alert. (Task 2)
4. "Has my review" check fails → alert anyway. (Task 2)
5. Watcher run still in flight when the next refresh fires → no double alerts. (Task 4: skip if running)

### Task 1: GitLab candidates and review check
- Files: `Sources/MenuBarCore/ReviewRequest.swift` (new), `GitLabClient.swift`; tests in `GitLabClientTests.swift`.
- Produces:
  ```swift
  public struct ReviewCandidate: Equatable, Sendable { projectID, iid, title, webURL, reference, authorID: Int, authorName: String; key; shortReference }
  public protocol ReviewRequestFetching: Sendable {
      func currentUserID() async throws -> Int
      func reviewCandidates(reviewerID: Int?, repositories: [String]) async throws -> [ReviewCandidate]
      func hasReview(by userID: Int, on candidate: ReviewCandidate) async throws -> Bool
  }
  ```
- Tests: `testCurrentUserIDReadsUserEndpoint`, `testReviewCandidatesMergeReviewerAndRepositorySourcesDeduplicated` (asserts `reviewer_id=5`, `wip=no`, encoded path `/api/v4/projects/kan%2Fkan-fo-mobile/merge_requests`), `testReviewCandidatesSkipFailingRepository`, `testHasReviewTrueWhenApprovedByMe`, `testHasReviewTrueWhenMyNoteExists`, `testHasReviewFalseOtherwise`.
- Refactor: generic `fetchAllPages<T>` replaces the loop in `fetchMyOpenMRs`; `request()` uses `percentEncodedPath`. `ApprovedBy` decodes `user.id`.
- Commit: `feat: GitLab review-request candidates and my-review check`

### Task 2: Watcher
- Files: `Sources/MenuBarCore/ReviewRequestWatcher.swift`; tests `ReviewRequestWatcherTests.swift`.
- Produces: `@MainActor public final class ReviewRequestWatcher { init(client: ReviewRequestFetching, account: String, asReviewer: Bool, repositories: [String], defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init); func newRequests() async throws -> [ReviewCandidate] }`
- Tests: first run silent; new MR alerted once; own MR excluded; already-reviewed new MR excluded; failing check → alerted; `asReviewer: false` passes `reviewerID: nil`; state per account; absent > 7 days forgotten.
- Commit: `feat: review-request watcher with persisted state`

### Task 3: Copy + settings
- `MRNotificationEvent.reviewRequested(ReviewCandidate)`; content id `review-<key>`, title `Do review · <shortRef>`, body `<title> — <author>`.
- `AppConfig.notifyReviewRequests = true`, `AppConfig.reviewRepositories: [String] = []`; SettingsStore persists both; `SettingsView` toggle + `TextEditor` (lines trimmed, empty dropped).
- Tests in `MRNotificationContentTests`, `SettingsStoreTests`.
- Commit: `feat: settings and copy for review-request alerts`

### Task 4: Wiring
- `AppDelegate`: build watcher in `applyConfig` when GitLab active and (toggle on or repos non-empty); after `onGitLabActivity`, run it in a `Task` unless one is running; deliver `.reviewRequested` events.
- Verify: `swift build`, `swift test`, build `.app`, run against real GitLab: first launch silent, state key present; remove one key from state, relaunch → one alert.
- Commit: `feat: deliver review-request alerts`
