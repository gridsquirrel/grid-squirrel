import Foundation
import Observation
import PWUsageCore

/// State retained across page redraws. SwiftUI owns presentation and cancels the waiting tasks.
@Observable @MainActor
final class SmartShiftPageLifecycle<Editor: EvTripEditor> {
    typealias Timeline = SmartShiftTimelineModel<Editor>
    typealias Pause = @MainActor (Duration) async throws -> Void

    struct RefreshKey: Equatable {
        let dueAt: Date?
        let count: Int
    }

    private var checked: Timeline.ChargePlanTask?
    private var edit: Timeline.TimelineSnapshot?
    private var previous: Timeline.TimelineSnapshot?
    private var picked: (job: String, choice: SmartShiftChoiceID)?
    private var refreshCount = 0
    private(set) var timelineRetry = 0
    private(set) var forecastsBeforeEdit: [String: String] = [:]

    var history: Timeline.PageHistory { .init(checked: checked, edit: edit, previous: previous) }

    func select(_ choice: SmartShiftChoiceID, for job: String) { picked = (job, choice) }
    func choice(for job: String) -> SmartShiftChoiceID? { picked?.job == job ? picked?.choice : nil }
    func retryTimeline() { timelineRetry &+= 1 }
    func leftTab() { checked = nil }
    func changedJob() {
        edit = nil
        previous = nil
    }

    func recordEdit(job: String, forecast: String?) { forecastsBeforeEdit[job] = forecast }

    func beginEdit(_ ready: Timeline.Ready, answer: SmartShiftAnswer) {
        edit = .init(baseline: ready, answer: answer)
    }

    @discardableResult
    func finishEdit(after refresh: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = edit?.id
        return Task {
            await refresh()
            if !Task.isCancelled, edit?.id == id { edit?.refreshed = true }
        }
    }

    func resume(_ check: Timeline.ChargePlanTask, action: () async -> Void) async {
        guard !Task.isCancelled, checked != check else { return }
        await action()
        if !Task.isCancelled { checked = check }
    }

    func settled(_ page: Timeline.Page) {
        if page.settledCheck != nil, let ready = page.ready, let answer = page.answer {
            previous = .init(baseline: ready, answer: answer)
        }
    }

    func expirePlaceholder() { previous = nil }
    func clearEdit() { edit = nil }

    func refreshKey(_ dueAt: Date?) -> RefreshKey { .init(dueAt: dueAt, count: refreshCount) }

    /// Wait until one second past the boundary so the next evaluation sees it as passed.
    @discardableResult
    func redraw(at due: Date?, now: Date, pause: Pause = { try await Task.sleep(for: $0) }) async -> Bool {
        guard let due else { return false }
        do { try await pause(.seconds(max(0, due.timeIntervalSince(now)) + 1)) } catch { return false }
        guard !Task.isCancelled else { return false }
        refreshCount &+= 1
        return true
    }

    /// The fetch must outlive the page's transition to loading. Only the wait belongs to the view.
    func watch(_ expiry: SmartShiftExpiryWatch, now: Date,
               pause: Pause = { try await Task.sleep(for: $0) },
               refresh: @escaping @MainActor () async -> Void) async {
        if expiry.expired == nil {
            guard await redraw(at: expiry.next, now: now, pause: pause) else { return }
        }
        guard !Task.isCancelled else { return }
        Task { await refresh() }
    }
}
