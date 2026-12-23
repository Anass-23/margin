import AppKit
import Foundation
import Observation
import OSLog
import Sparkle

/// Pure configuration & readiness helpers for Sparkle updates (independently unit-testable).
enum UpdateConfiguration: Sendable {
    static let placeholderPublicKey = "REPLACE_WITH_SPARKLE_PUBLIC_ED25519_KEY"

    static func isConfigured(feedURLString: String?, publicEDKey: String?) -> Bool {
        guard let feed = feedURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: feed),
              url.scheme == "https",
              url.host != nil else {
            return false
        }
        guard let key = publicEDKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty,
              key != placeholderPublicKey else {
            return false
        }
        return true
    }

    static func isConfigured(bundle: Bundle = .main) -> Bool {
        isConfigured(
            feedURLString: bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
            publicEDKey: bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        )
    }

    /// Returns whether an update restart is safe to proceed right now given recording state.
    static func canRestartNow(isRecording: Bool, isBusyTransitioning: Bool) -> Bool {
        !isRecording && !isBusyTransitioning
    }
}

/// App-lifetime Sparkle 2 updater wrapper that drives Margin's toolbar **Restart to Update →**
/// pill and **Check for Updates…** menu commands while coordinating safely with active recordings.
@Observable
@MainActor
final class UpdateManager: NSObject {
    var canCheckForUpdates = false
    var availableVersion: String?
    var isUpdateReadyToInstall = false
    let isConfigured: Bool

    private var updaterController: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    private var pendingInstallBlock: (() -> Void)?
    private var pendingPostponedRelaunchBlock: (() -> Void)?
    private let canRestartHandler: () -> Bool
    private let prepareForRestartHandler: () -> Void

    init(
        canRestart: @escaping () -> Bool = { true },
        prepareForRestart: @escaping () -> Void = {}
    ) {
        self.canRestartHandler = canRestart
        self.prepareForRestartHandler = prepareForRestart
        self.isConfigured = UpdateConfiguration.isConfigured(bundle: .main)
        super.init()

        guard isConfigured else {
            AppLog.lifecycle.info("Sparkle updater skipped (SUPublicEDKey or SUFeedURL not configured yet)")
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        self.updaterController = controller
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.canCheckObservation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let canCheck = change.newValue ?? false
            Task { @MainActor [weak self] in
                self?.canCheckForUpdates = canCheck
            }
        }
    }

    /// Shows the toolbar button whenever Sparkle has either staged an update ready for instant
    /// restart or discovered a newer version the user can review and install.
    var shouldShowToolbarButton: Bool {
        isUpdateReadyToInstall || availableVersion != nil
    }

    var toolbarButtonTitle: String {
        if let version = availableVersion, !version.isEmpty {
            return isUpdateReadyToInstall ? "Restart to Update" : "Update \(version)"
        }
        return "Restart to Update"
    }

    func checkForUpdates() {
        guard let updaterController else { return }
        updaterController.checkForUpdates(nil)
    }

    /// Invoked when the user clicks the **Restart to Update →** toolbar button.
    func triggerUpdateOrRestart() {
        guard canRestartHandler() else {
            AppLog.lifecycle.info("Deferred update restart because a meeting recording is currently active")
            return
        }

        prepareForRestartHandler()
        NotificationCenter.default.post(name: .marginFlushPendingEdits, object: nil)

        if let relaunch = pendingPostponedRelaunchBlock {
            pendingPostponedRelaunchBlock = nil
            relaunch()
            return
        }

        if let installNow = pendingInstallBlock {
            pendingInstallBlock = nil
            installNow()
            return
        }

        checkForUpdates()
    }
}

extension UpdateManager: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor [weak self] in
            self?.availableVersion = version
            AppLog.lifecycle.info("Sparkle found available update: \(version, privacy: .public)")
        }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor [weak self] in
            self?.availableVersion = nil
            self?.isUpdateReadyToInstall = false
            self?.pendingInstallBlock = nil
        }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        nonisolated(unsafe) let handler = immediateInstallHandler
        Task { @MainActor [weak self] in
            self?.availableVersion = version
            self?.isUpdateReadyToInstall = true
            self?.pendingInstallBlock = handler
            AppLog.lifecycle.info("Sparkle staged update \(version, privacy: .public) ready to install on restart")
        }
        return true
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        nonisolated(unsafe) let handler = installHandler
        let canRestart = MainActor.assumeIsolated {
            self.canRestartHandler()
        }
        if !canRestart {
            MainActor.assumeIsolated {
                self.availableVersion = item.displayVersionString
                self.isUpdateReadyToInstall = true
                self.pendingPostponedRelaunchBlock = handler
            }
            AppLog.lifecycle.notice("Postponed Sparkle relaunch while recording is active")
            return true
        }
        MainActor.assumeIsolated {
            self.prepareForRestartHandler()
            NotificationCenter.default.post(name: .marginFlushPendingEdits, object: nil)
        }
        return false
    }
}
