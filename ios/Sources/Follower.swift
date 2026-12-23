import BackgroundTasks
import Foundation
import SkyfallRemote

/// Keeps the app running after it was left, until the request on the Mac ends.
/// iOS shows its progress on the Lock Screen and in the Dynamic Island. It all
/// stays on this network: no push service has a part in it.
@MainActor
final class Follower {
    private static let units: Int64 = 100_000

    /// iOS lets the app go on.
    var isRunning: Bool { task != nil }
    private var task: BGContinuedProcessingTask?
    private var identifier: String?

    /// Only works while the app is in front. `ended`: iOS or the person ended it early.
    func start(title: String, subtitle: String, ended: @escaping @MainActor () -> Void) {
        guard identifier == nil else { return }
        let identifier = "com.domneedham.skyfall.phone.follow.\(UUID().uuidString)"
        self.identifier = identifier
        let isKnown = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] new in
            nonisolated(unsafe) let new = new
            MainActor.assumeIsolated {
                // Over already when iOS came to it.
                guard let self, self.identifier == identifier, let task = new as? BGContinuedProcessingTask else {
                    return new.setTaskCompleted(success: true)
                }
                debugLog("follower: runs")
                task.progress.totalUnitCount = Self.units
                task.expirationHandler = {
                    Task { @MainActor in
                        guard self.identifier == identifier else { return }
                        debugLog("follower: ended early")
                        self.finish(success: false)
                        ended()
                    }
                }
                self.task = task
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Later is no use: then the short background time has to do.
        request.strategy = .fail
        do {
            guard isKnown else { throw CocoaError(.featureUnsupported) }
            try BGTaskScheduler.shared.submit(request)
        } catch {
            debugLog("follower: not started, \(error)")
            self.identifier = nil
        }
    }

    /// Nobody knows how long a request takes. The bar shows the steps that are
    /// done and creeps on between them, as iOS ends a task that stands still.
    func update(title: String, subtitle: String, steps: [RemoteStep]) {
        guard let task else { return }
        let now = task.progress.completedUnitCount
        let done = steps.isEmpty ? 0 : Int64(steps.count { $0.status == .done }) * Self.units * 9 / 10 / Int64(steps.count)
        task.progress.completedUnitCount = max(done, now + max(1, (Self.units * 95 / 100 - now) / 90))
        if task.title != title || task.subtitle != subtitle { task.updateTitle(title, subtitle: subtitle) }
    }

    func finish(success: Bool = true) {
        if let task {
            if success { task.progress.completedUnitCount = Self.units }
            task.setTaskCompleted(success: success)
        } else if let identifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
        task = nil
        identifier = nil
    }
}
