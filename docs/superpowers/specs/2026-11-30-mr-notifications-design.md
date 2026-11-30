# GitLab MR Notifications — Design

Date: 2026-11-30
Status: Approved

## Goal

Tell the user, via a macOS system notification, as soon as the next refresh (every 5 min) sees:

1. **Ready to merge** — one of their own open GitLab MRs crosses from < 2 to ≥ 2 approvals.
2. **Review remarks** — someone else left comments (code review) on one of their own open MRs.

Clicking a notification opens the MR (ready) or the first new remark (`<web_url>#note_<id>`).

Non-goals: GitHub PRs, replies to the user's remarks in other people's MRs, a notification history UI.
Anti-goals: a flood of stale notifications on first launch, bot noise, notifications breaking the counters.

## Approaches

- **Poll notes in the existing 5-minute refresh (chosen).** Re-uses the per-MR loop that already
  fetches approvals; no server needed.
- Webhooks — need a reachable server; a menu bar app is not one. Rejected.
- GitLab To-Do API — only creates todos for @mentions, not for every comment on my MR. Rejected.

## Behaviour

- **Ready:** notify once per transition into "ready". If a push resets approvals and the MR becomes
  ready again, notify again. Title `Gotowe do mergu · <project> !<iid>`, body = MR title.
- **Remarks:** one notification per MR per refresh, grouped by the first author:
  `<Name>: N nowych uwag · <project> !<iid>` (without the name when several authors), body = start of
  the first new remark.
- **Ignored notes:** `system` notes, notes by the MR author (me), bots — `author.bot == true`,
  username `gitlab-runner`, or a GitLab project/group bot account (`project_<id>_bot…`, `group_<id>_bot…`).
  `gitlab-runner` posts PR-Agent output as ordinary, non-system notes.
- **Baseline:** the very first observation (no stored state, or remarks freshly enabled) is stored
  silently. State persists in `UserDefaults`, keyed by GitLab host plus a SHA-256 fingerprint of the
  token (one state per account), so events that happened while the app was closed are delivered after
  launch. An MR missing from the list keeps its ready flag and last-seen note for 7 days, so it is not
  announced twice (after that it is forgotten, keeping the state bounded); an MR first seen after the baseline reports remarks it already has.
- **Fail-soft:** a failing notes request for one MR does not fail the GitLab source; that MR keeps its
  previous "last seen note" and is retried next refresh. Notes are only fetched when the MR has
  `user_notes_count > 0` and remark notifications are enabled.
- State is only advanced after a refresh that was not cancelled and did not fail.

## Settings

New "Powiadomienia" group with two toggles (both default on):
`Gotowe do mergu`, `Nowe uwagi z code review`.

## Builder notes

- Detection lives in `MenuBarCore` (unit-tested, Foundation only); `UserNotifications` only in the
  app target.
- `UNUserNotificationCenter` crashes without a bundle id (`swift run`); delivery is a no-op there.
- Ready count in the menu is derived from the same per-MR fetch — no duplicate `/approvals` calls.
