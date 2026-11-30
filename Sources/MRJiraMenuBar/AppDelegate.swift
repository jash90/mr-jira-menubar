import AppKit
import MenuBarCore

enum AppInfo {
    /// Bundle version when running as a packaged .app; a dev fallback matching
    /// scripts/build-app.sh's VERSION when launched via `swift run` (no Info.plist).
    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.6.0"
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let updateCheckInterval: TimeInterval = 6 * 60 * 60

    private let settings = SettingsStore(secrets: KeychainSecretStore())
    private let controller = StatusItemController()
    private let settingsWindow = SettingsWindowController()
    private var store: StatusStore!
    private var updateChecker: UpdateChecker!
    private var updateTimer: Timer?
    private let notifier = MRNotifier()
    private var notificationTracker: MRNotificationTracker?
    private var reviewWatcher: ReviewRequestWatcher?
    private var isCheckingReviewRequests = false

    private var visibility: SourceVisibility {
        let c = settings.config
        return SourceVisibility(gitlab: c.gitlabActive, github: c.githubActive, jira: c.jiraActive)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = StatusStore()
        store.onUpdate = { [weak self] in self?.renderStatus() }
        store.onGitLabActivity = { [weak self] in self?.notify(about: $0) }
        notifier?.requestAuthorization()

        updateChecker = UpdateChecker(client: GitHubReleaseClient(), currentVersion: AppInfo.version)
        updateChecker.onUpdate = { [weak self] in self?.renderStatus() }

        controller.onRefresh = { [weak self] in self?.store.refreshNow() }
        controller.onOpenSettings = { [weak self] in self?.openSettings() }
        controller.onDownloadUpdate = { [weak self] in self?.downloadAndOpenUpdate($0) }
        settingsWindow.onSave = { [weak self] newConfig in
            guard let self else { return }

            try self.settings.save(newConfig)
            self.applyConfig()
        }
        settingsWindow.onSetLaunchAtLogin = { [weak self] enabled in
            self?.setLaunchAtLogin(enabled)
        }

        applyConfig()
        scheduleUpdateChecks()
    }

    private func renderStatus() {
        controller.update(
            gitlab: store.gitlab,
            github: store.github,
            jira: store.jira,
            lastRefresh: store.lastRefresh,
            visibility: visibility,
            enabledCounters: settings.config.enabledCounters,
            update: updateChecker.availableUpdate
        )
    }

    private func notify(about mergeRequests: [MergeRequestActivity]) {
        checkReviewRequests()

        guard let tracker = notificationTracker else { return }

        let config = settings.config
        let wanted = tracker.events(for: mergeRequests).filter { event in
            switch event {
            case .readyToMerge: return config.notifyReadyToMerge
            case .reviewNotes: return config.notifyReviewNotes
            case .reviewRequested: return true
            }
        }
        notifier?.deliver(wanted)
    }

    private func checkReviewRequests() {
        guard let watcher = reviewWatcher, !isCheckingReviewRequests else { return }

        isCheckingReviewRequests = true
        Task {
            defer { isCheckingReviewRequests = false }

            do {
                let requests = try await watcher.newRequests()
                let isSameAccount = reviewWatcher?.account == watcher.account

                if isSameAccount { notifier?.deliver(requests.map(MRNotificationEvent.reviewRequested)) }
            } catch {
                NSLog("%@", "Review requests check failed: \(error)")
            }
        }
    }

    private func makeReviewWatcher(_ config: AppConfig, account: String) -> ReviewRequestWatcher? {
        let wantsReviewRequests = config.notifyReviewRequests || !config.reviewRepositories.isEmpty

        guard config.gitlabActive, wantsReviewRequests else { return nil }

        return ReviewRequestWatcher(
            client: GitLabClient(host: config.gitlabHost, token: config.gitlabToken),
            account: account,
            asReviewer: config.notifyReviewRequests,
            repositories: config.reviewRepositories)
    }

    private func scheduleUpdateChecks() {
        Task { await updateChecker.check() }
        updateTimer = Timer.scheduledTimer(withTimeInterval: Self.updateCheckInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.updateChecker.check() }
        }
    }

    private func applyConfig() {
        let config = settings.config
        controller.gitlabHost = config.gitlabHost
        controller.jiraHost = config.jiraHost
        let githubAPIHost = GitHubClient.normalizeHost(config.githubHost)
        controller.githubWebHost = githubAPIHost == "api.github.com" ? "github.com" : githubAPIHost
        let gitlabAccount = MRNotificationTracker.accountID(host: normalizedHost(config.gitlabHost), token: config.gitlabToken)
        notificationTracker = config.gitlabActive ? MRNotificationTracker(account: gitlabAccount) : nil
        reviewWatcher = makeReviewWatcher(config, account: gitlabAccount)

        guard config.hasAnySource else {
            store.stop()
            store.setClients(gitlabClient: nil, jiraClient: nil, githubClient: nil)
            controller.showNeedsConfig()
            openSettings()
            return
        }

        store.setClients(
            gitlabClient: ClientFactory.makeGitLab(config),
            jiraClient: ClientFactory.makeJira(config),
            githubClient: ClientFactory.makeGitHub(config)
        )
        controller.markConfigured()
        store.scheduleTimer()
        store.restartRefresh()
    }

    private func downloadAndOpenUpdate(_ release: ReleaseInfo) {
        guard let source = release.dmgURL else {
            if let page = release.htmlURL { NSWorkspace.shared.open(page) }
            return
        }

        Task {
            do {
                let (tempURL, _) = try await URLSession.shared.download(from: source)
                let downloads = try FileManager.default.url(
                    for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                let destination = downloads.appendingPathComponent(source.lastPathComponent)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: tempURL, to: destination)
                NSWorkspace.shared.open(destination)
            } catch {
                self.presentDownloadError(error, fallback: release.htmlURL)
            }
        }
    }

    private func presentDownloadError(_ error: Error, fallback: URL?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Nie udało się pobrać aktualizacji"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Otwórz stronę release")
        alert.addButton(withTitle: "OK")

        if alert.runModal() == .alertFirstButtonReturn, let fallback {
            NSWorkspace.shared.open(fallback)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.setEnabled(enabled)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Nie udało się zmienić autostartu"
            alert.informativeText = """
            \(error.localizedDescription)

            Autostart działa tylko dla zainstalowanej, podpisanej aplikacji (z DMG w /Applications), \
            nie podczas uruchamiania przez „swift run".
            """
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    private func openSettings() {
        settingsWindow.show(config: settings.config, launchAtLogin: LaunchAtLogin.isEnabled)
    }
}
