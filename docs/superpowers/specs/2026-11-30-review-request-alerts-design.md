# Review-Request Alerts — Design

Date: 2026-11-30
Status: Approved

## Goal

A macOS notification when a new GitLab MR appears that waits for my review: open, not a draft,
not authored by me, not yet approved or commented on by me, and either
(a) I am one of its reviewers, or (b) it is in one of the repositories I listed.

## Approaches

- **C, chosen:** both sources, each configurable in Settings.
- A (reviewer only): misses MRs where the team is pinged with an @group mention instead of a reviewer.
- B (repositories only): needs the list maintained, misses review requests in other repos.

## Behaviour

- One alert per MR, the first time it is seen as open and non-draft (an MR created as a draft
  alerts when it leaves draft; one seen earlier and toggled to draft and back within 7 days does not).
- My approval / my notes are checked only for MRs seen for the first time, so a refresh costs
  one `/user` call, one list call per source and two calls per *new* MR.
- If that check fails, alert anyway (a spurious alert beats a missed review).
- Silent baselines: per source (the reviewer list and each repository), so a source that is added in
  Settings or loads for the first time records its MRs without alerting; and after 7+ days without a
  run (e.g. holidays) the whole state restarts silently. State lives in `UserDefaults` per account
  (host + token fingerprint), and MRs absent from the lists are forgotten after 7 days.
- A repository that fails to load (typo, 404, 403) is skipped and logged; the others still work.
- Notification: title `Do review · <project> !<iid>`, body `<MR title> — <author name>`, click opens the MR.

## Settings

In "Powiadomienia": toggle `Nowe MR-y, gdzie jestem reviewerem` (default on) and a multi-line field
`Nowe MR-y w repozytoriach` (one project path per line, default empty: the app is public).

## Non-goals

A "to review" counter in the menu (would need every MR checked on every refresh).
