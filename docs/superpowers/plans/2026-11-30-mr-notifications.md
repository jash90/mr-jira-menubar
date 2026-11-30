# GitLab MR Notifications Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** macOS notifications when one of my GitLab MRs becomes ready to merge (≥2 approvals) or receives new code-review remarks from someone else.

**Architecture:** The existing per-MR approvals loop in `GitLabClient` now returns per-MR activity (ready flag + review notes). `StatusStore` hands it to the app after a successful, non-cancelled refresh. A Foundation-only `MRNotificationTracker` diffs it against state persisted in `UserDefaults` and emits events. `MRNotificationContent` formats them, and `MRNotifier` (app target, `UserNotifications`) delivers them and opens the URL on click.

**Tech Stack:** Swift 5.9, SwiftPM, AppKit/SwiftUI, UserNotifications, XCTest with `StubURLProtocol`.

**Spec:** `docs/superpowers/specs/2026-11-30-mr-notifications-design.md`

## Global Constraints

- macOS 13+, no new dependencies.
- UI copy is Polish; code, comments and commits are English.
- Blank line before and after every `if` / `guard` block (repo style); comments only for genuine gotchas.
- Ready threshold stays `approvalThreshold` (default 2).
- Ignored note authors: `system == true`, author id == MR author id, `author.bot == true`, username `gitlab-runner`, username containing `_bot`.

## Review Focus

1. First launch with already-ready MRs and existing comments → no notifications (baseline). Tested in Task 2.
2. Notes request for one MR fails → counters fine, that MR's notes are delivered on the next successful refresh, not lost. Tested in Tasks 1 and 2.
3. Remark notifications turned off, then back on → no flood of old remarks. Tested in Task 2 (`.disabled` drops the watermark).
4. A push resets approvals, then the MR becomes ready again → notified again. Tested in Task 2.
5. `restartRefresh()` cancels an in-flight refresh → the activity callback does not fire. Tested in Task 1.

---

### Task 1: Per-MR activity from GitLab

**Files:**
- Create: `Sources/MenuBarCore/MergeRequestActivity.swift`
- Modify: `Sources/MenuBarCore/GitLabClient.swift`, `Sources/MenuBarCore/StatusStore.swift`
- Test: `Tests/MenuBarCoreTests/GitLabClientTests.swift`, `Tests/MenuBarCoreTests/StatusStoreTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct ReviewNote: Equatable, Sendable { public let id: Int; public let authorName: String; public let body: String }
  public enum ReviewNotes: Equatable, Sendable { case disabled, unavailable, loaded([ReviewNote]) }
  public struct MergeRequestActivity: Equatable, Sendable {
      public let projectID: Int, iid: Int, title: String, webURL: URL
      public let reference: String          // references.full, e.g. "krs/krs-fo-mobile-app!846"
      public let isReady: Bool
      public let reviewNotes: ReviewNotes
      public var key: String                // "\(projectID)!\(iid)"
      public var shortReference: String     // "krs-fo-mobile-app !846"
  }
  // GitLabFetching: fetchReadyToMergeCount() is REPLACED by
  func fetchMyOpenMergeRequests() async throws -> [MergeRequestActivity]
  // GitLabClient.init gains `includeReviewNotes: Bool = false`
  // StatusStore gains: public var onGitLabActivity: (@MainActor ([MergeRequestActivity]) -> Void)?
  ```

- [ ] **Step 1: Write failing tests** in `GitLabClientTests`:
  - `testOpenMergeRequestsMarkReadyFromApprovals`: rewrite the two existing ready-count tests against `fetchMyOpenMergeRequests()`. The list stub returns full MR JSON (`id, project_id, iid, title, web_url, references.full, author.id, user_notes_count: 0`). Assert `isReady == [true, false]`, and pagination still yields 2 MRs.
  - `testReviewNotesFilterSystemSelfAndBots`: `includeReviewNotes: true`, MR author id 7, `user_notes_count: 6`. The notes stub returns one note each from: system, author 7, `gitlab-runner`, `project_12_bot_abc`, `bot: true` (username `renovate`), and a human (`id: 50`, name `Adam N`). Assert `.loaded([ReviewNote(id: 50, authorName: "Adam N", body: …)])`. Assert the notes request path is `/api/v4/projects/1/merge_requests/10/notes` with `sort=desc`.
  - `testReviewNotesUnavailableWhenNotesRequestFails`: the notes stub returns 500. The call does not throw, and that MR has `.unavailable`.
  - `testReviewNotesSkippedWhenNoComments`: `user_notes_count: 0` → `.loaded([])` and no notes request is made.
  - `testReviewNotesDisabledByDefault` → `.disabled` and no notes request.
  - `testShortReference`: `"krs/krs-fo-mobile-app!846"` → `"krs-fo-mobile-app !846"`.

  In `StatusStoreTests`, replace `fetchReadyToMergeCount` in `MutableGitLab` / `GatedGitLab` with `fetchMyOpenMergeRequests` returning N activities, `ready` of them ready. Add:
  - `testGitLabActivityCallbackFiresOnSuccessOnly`: fires once with the list. It does not fire when `open` fails.
  - `testGitLabActivityCallbackSkippedWhenRefreshCancelled`: gated client, `restartRefresh()` cancels the first refresh. The callback fires exactly once, for the second refresh.

- [ ] **Step 2: Run** `swift test --filter 'GitLabClientTests|StatusStoreTests'` → compile failure / FAIL.

- [ ] **Step 3: Implement.**
  - `GitLabClient`: extend the private `MRRef` decodable with the new fields. `fetchMyOpenMergeRequests` reuses `fetchMyOpenMRs()` plus a task group. Per MR: `isReady` via the existing `isReady(_:)` (still throws), and notes via `try? await fetchReviewNotes(...)` → `.unavailable` on nil. Notes request: `/projects/:id/merge_requests/:iid/notes`, `sort=desc`, `order_by=created_at`, `per_page=100`. Filter rule = Global Constraints. Keep the result order equal to the list order.
  - `StatusStore.refreshGitLab`: `async let open = fetchOpenMRCount()`, `async let mrs = fetchMyOpenMergeRequests()`, `ready = mrs.filter(\.isReady).count`. After the `Task.isCancelled` guard, on success only, call `onGitLabActivity?(mrs)` before `onUpdate?()`.

- [ ] **Step 4: Run** `swift test` → all PASS.

- [ ] **Step 5: Commit** `feat: fetch per-MR readiness and review notes from GitLab`

### Task 2: Notification tracker

**Files:**
- Create: `Sources/MenuBarCore/MRNotificationTracker.swift`
- Test: `Tests/MenuBarCoreTests/MRNotificationTrackerTests.swift`

**Interfaces:**
- Consumes: `MergeRequestActivity`, `ReviewNotes`, `ReviewNote` (Task 1).
- Produces:
  ```swift
  public enum MRNotificationEvent: Equatable, Sendable {
      case readyToMerge(MergeRequestActivity)
      case reviewNotes(MergeRequestActivity, [ReviewNote])   // new notes, ascending id
  }
  @MainActor public final class MRNotificationTracker {
      public init(host: String, defaults: UserDefaults = .standard)
      public func events(for mrs: [MergeRequestActivity]) -> [MRNotificationEvent]
  }
  ```

State lives in `UserDefaults` under `"mrNotifications.\(host)"`, as a dictionary `{ "ready": [String], "lastNoteIDs": [String: Int] }`. The key being absent means a first run.

- [ ] **Step 1: Write failing tests** (fresh `UserDefaults(suiteName: #function)` each):
  - `testFirstRunIsSilentBaseline`: ready MR + loaded notes → `[]`.
  - `testNewlyReadyMREmitsOnce`: run 1 not ready, run 2 ready → `[.readyToMerge]`, run 3 still ready → `[]`.
  - `testReadyAgainAfterApprovalReset`: ready → not ready → ready emits on the third run.
  - `testNewNotesEmittedAscendingOnlyAboveWatermark`: baseline notes [10], then [12, 11, 10] → `.reviewNotes(mr, [11, 12])`.
  - `testUnavailableKeepsWatermark`: baseline [10] → `.unavailable` → [11, 10] emits [11].
  - `testDisabledDropsWatermarkSoReenableIsSilent`: baseline [10] → `.disabled` → [11, 10] → `[]`. Then [12, 11, 10] → [12].
  - `testMRWithoutCommentsAtBaselineReportsFirstRemark`: baseline `.loaded([])` → [5] emits [5].
  - `testStatePersistsAcrossInstancesAndIsPerHost`: a new tracker with the same defaults and host continues. A different host starts at baseline.
  - `testClosedMRsArePrunedFromState`: an MR missing from the list is dropped. If it reappears, it baselines silently.

- [ ] **Step 2: Run** `swift test --filter MRNotificationTrackerTests` → FAIL.
- [ ] **Step 3: Implement** per the state rules above. Persist on every call.
- [ ] **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat: track ready-to-merge and review-note transitions`

### Task 3: Notification copy

**Files:**
- Create: `Sources/MenuBarCore/MRNotificationContent.swift`
- Test: `Tests/MenuBarCoreTests/MRNotificationContentTests.swift`

**Interfaces:**
- Produces: `public struct MRNotificationContent: Equatable { identifier: String; title: String; body: String; url: URL }` with `public init(_ event: MRNotificationEvent)`.

- [ ] **Step 1: Failing tests**, with exact copy:
  - Ready: id `ready-574!846`, title `Gotowe do mergu · krs-fo-mobile-app !846`, body = MR title, url = `webURL`.
  - One author, 1 note: title `Adam N: 1 nowa uwaga · kan-fo-mobile !1514`. With 3 notes: `3 nowe uwagi`. With 11: `11 nowych uwag`. With 22: `22 nowe uwagi`. With 12: `12 nowych uwag`.
  - Two authors, 2 notes: `2 nowe uwagi · kan-fo-mobile !1514`.
  - Notes: id `notes-921!1514-<firstNoteID>`, url `<webURL>#note_<firstNoteID>`, body = first note body with whitespace runs collapsed to single spaces, truncated to 140 characters with a trailing `…`.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS.
- [ ] **Step 5: Commit** `feat: Polish notification copy for MR events`

### Task 4: Settings

**Files:**
- Modify: `Sources/MenuBarCore/AppConfig.swift`, `Sources/MenuBarCore/SettingsStore.swift`, `Sources/MenuBarCore/ClientFactory.swift`, `Sources/MRJiraMenuBar/SettingsView.swift`
- Test: `Tests/MenuBarCoreTests/SettingsStoreTests.swift`, `Tests/MenuBarCoreTests/ClientFactoryTests.swift`

**Interfaces:**
- Produces: `AppConfig.notifyReadyToMerge: Bool = true`, `AppConfig.notifyReviewNotes: Bool = true`, both stored in `UserDefaults` flags with the same names. `ClientFactory.makeGitLab` passes `includeReviewNotes: config.notifyReviewNotes`.

- [ ] **Step 1: Failing tests:** `testNotificationFlagsDefaultOnAndRoundTrip`, and `testMakeGitLabPassesReviewNotesFlag` (`(makeGitLab(c) as? GitLabClient)?.includeReviewNotes`).
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** In `SettingsView`, add `GroupBox("Powiadomienia")` after "Ogólne", with the toggles `Gotowe do mergu` and `Nowe uwagi z code review`, disabled when `!config.gitlabEnabled`. **Step 4:** `swift test` → PASS.
- [ ] **Step 5: Commit** `feat: settings toggles for MR notifications`

### Task 5: Delivery in the app

**Files:**
- Create: `Sources/MRJiraMenuBar/MRNotifier.swift`
- Modify: `Sources/MRJiraMenuBar/AppDelegate.swift`, `README.md`

**Interfaces:**
- Consumes: `MRNotificationTracker`, `MRNotificationEvent`, `MRNotificationContent`, `StatusStore.onGitLabActivity`, config flags.
- Produces: `final class MRNotifier: NSObject, UNUserNotificationCenterDelegate` with `init?()` (nil when `Bundle.main.bundleIdentifier == nil`), `requestAuthorization()`, and `deliver(_ events: [MRNotificationEvent])`.

- [ ] **Step 1:** Implement `MRNotifier`. It sets itself as the center delegate. `willPresent` → `[.banner, .sound]`. `didReceive` opens `userInfo["url"]` via `NSWorkspace`. Each request uses `MRNotificationContent.identifier`.
- [ ] **Step 2:** In `AppDelegate`, create the notifier in `applicationDidFinishLaunching` and request authorization. In `applyConfig`, recreate `MRNotificationTracker(host: normalizedHost(config.gitlabHost))`. Wire `store.onGitLabActivity`: compute the tracker events, drop `.readyToMerge` unless `notifyReadyToMerge`, drop `.reviewNotes` unless `notifyReviewNotes`, then deliver. The tracker runs even when the notifier is nil.
- [ ] **Step 3:** README: add a "Notifications" bullet.
- [ ] **Step 4: Verify.** `swift build` and `swift test` pass, and `swift run MRJiraMenuBar` starts without crashing. Then run `scripts/build-app.sh` and open the `.app`. Allow notifications. Remove `574!846` from `ready` in `defaults read com.raccoonsoftware.mrjiramenubar mrNotifications.<host>`, then press ⌘R. The banner "Gotowe do mergu · krs-fo-mobile-app !846" appears, and clicking it opens the MR.
- [ ] **Step 5: Commit** `feat: deliver MR notifications via UserNotifications`
