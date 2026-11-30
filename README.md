# MR/Jira Menu Bar

A small macOS menu bar app showing four live counters at a glance:

- **My open MRs** on your configured GitLab host
- **My MRs ready to merge** — open MRs with ≥2 approvals
- **Jira backlog** — issues assigned to me, unresolved, status `To Do` / `Backlog`
- **Jira in progress** — issues assigned to me, unresolved, status `In Progress`

It also posts macOS notifications (each can be turned off in Settings → Powiadomienia) when
one of my GitLab MRs becomes ready to merge, or when someone else leaves code-review comments
on it. Bots (`gitlab-runner`, GitLab project/group bot accounts), system notes and my own replies are ignored.
It can also alert about new MRs waiting for my review: open, non-draft MRs by others that I have
not approved or commented on yet, where I am a reviewer or that live in repositories listed in
Settings (one `group/project` per line).
The first refresh only records the current state, so nothing old is announced. Notifications
need the packaged `.app` (`scripts/build-app.sh`); under `swift run` they are silently off.

Hover the menu bar item for a one-line summary; click it for a breakdown with links
that open the GitLab MR dashboard and the matching Jira filters in your browser.

## Requirements

- macOS 13+
- Swift 5.9+ toolchain (Xcode)
- Hosts and tokens are entered in Settings and stored in the macOS Keychain.

## Build & run

```sh
swift build -c release
./.build/release/MRJiraMenuBar
```

Or for development:

```sh
swift run MRJiraMenuBar
```

The app is an agent app (no Dock icon). Quit via the menu's **Zakończ** (⌘Q).
It refreshes every 5 minutes; **Odśwież teraz** (⌘R) forces a refresh.

## Test

```sh
swift test
```

## Layout

- `Sources/MenuBarCore/` — Foundation-only, fully unit-tested logic
  (`GitLabClient`, `JiraClient`, `StatusStore`, `StatusFormatter`).
- `Sources/MRJiraMenuBar/` — AppKit executable (`NSStatusItem` UI wiring).
- `docs/superpowers/` — design spec and implementation plan.

## Notes

- Under the default Swift 5 language mode the build is warning-free. Opting into
  `-strict-concurrency=complete` surfaces a few MainActor-isolation warnings inside the
  AppKit executable target only; these are not errors and do not affect v1.
