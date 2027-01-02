import Foundation
import Observation
@testable import PWUsagePresentation
import Testing

@MainActor
struct SmartShiftPageLifecycleTests {
    private let page = SmartShiftPageLifecycle<EvTripEditor>()

    @Test func selectionAndEditsStayWithTheirJob() {
        page.select(.now, for: "a")
        page.recordEdit(job: "a", forecast: "old")
        page.changedJob()
        #expect(page.choice(for: "b") == nil)
        #expect(page.choice(for: "a") == .now)
        #expect(page.forecastsBeforeEdit["a"] == "old")
        page.recordEdit(job: "a", forecast: nil)
        #expect(page.forecastsBeforeEdit.isEmpty)
    }

    @Test func completionOnlyMarksTheOriginalEdit() async {
        let ready = TimelineExample.busy.ready
        page.beginEdit(ready, answer: .init(headline: "First"))
        let first = page.finishEdit {}
        page.beginEdit(ready, answer: .init(headline: "Replacement"))
        await first.value
        #expect(page.history.edit?.refreshed == false)
        await page.finishEdit {}.value
        #expect(page.history.edit?.refreshed == true)
        page.changedJob()
        #expect(page.history.edit == nil)
    }

    @Test func cancelledEditDoesNotFinish() async {
        page.beginEdit(TimelineExample.busy.ready, answer: .init(headline: "Pending"))
        let task = page.finishEdit { withUnsafeCurrentTask { $0?.cancel() } }
        await task.value
        #expect(page.history.edit?.refreshed == false)
        page.clearEdit()
        #expect(page.history.edit == nil)
    }

    @Test func cancelledRestorationCanRetry() async {
        let check = SmartShiftTimelineModel<EvTripEditor>.ChargePlanTask(active: true, request: nil, issued: nil)
        await Task { @MainActor in
            await page.resume(check) { withUnsafeCurrentTask { $0?.cancel() } }
        }.value
        #expect(page.history.checked == nil)
        await page.resume(check) {}
        #expect(page.history.checked == check)
    }

    @Test func restoredOnceUntilLeavingTheTab() async {
        let check = SmartShiftTimelineModel<EvTripEditor>.ChargePlanTask(active: true, request: nil, issued: nil)
        var calls = 0
        await page.resume(check) { calls += 1 }
        await page.resume(check) { calls += 1 }
        #expect(calls == 1)
        page.leftTab()
        await page.resume(check) { calls += 1 }
        #expect(calls == 2)
    }

    @Test func redrawWaitsPastTheBoundaryAndRearms() async {
        let now = Date()
        let due = now.addingTimeInterval(15)
        let key = page.refreshKey(due)
        await confirmation("A redraw invalidates the screen even without a pending page timer") { changed in
            _ = withObservationTracking { page.refreshKey(nil) } onChange: { changed() }
            await page.redraw(at: nil, now: now) { _ in Issue.record("No timer") }
            #expect(page.refreshKey(due) == key)
            await page.redraw(at: due, now: now) { delay in #expect(delay == .seconds(16)) }
        }
        #expect(page.refreshKey(due) != key)
        let second = page.refreshKey(due)
        await page.redraw(at: due, now: now) { _ in throw CancellationError() }
        #expect(page.refreshKey(due) == second)
        await page.redraw(at: now, now: due) { delay in #expect(delay == .seconds(1)) }
    }

    @Test func expiryWaitsOnlyForFuturePlans() async throws {
        let fixture = SmartShiftExpiryWatchTests()
        let now = EvPlanFixtures.date("2026-12-10T09:59:59Z")
        var calls = 0
        let initial = page.refreshKey(nil)
        let future = fixture.watch(at: "2026-12-10T09:59:59Z")
        await page.watch(future, now: now, pause: { delay in #expect(delay == .seconds(2)) }, refresh: { calls += 1 })
        try await eventually { calls == 1 }
        let updated = page.refreshKey(nil)
        #expect(updated != initial)
        let expired = fixture.watch(at: "2026-12-10T10:00:01Z")
        await page.watch(expired, now: now, pause: { _ in Issue.record("Already expired") }, refresh: { calls += 1 })
        try await eventually { calls == 2 }
        await page.watch(future, now: now, pause: { _ in throw CancellationError() }, refresh: { calls += 1 })
        let hidden = fixture.watch(selected: false, at: "2026-12-10T11:00:00Z")
        await page.watch(hidden, now: now, pause: { _ in Issue.record("Hidden") }, refresh: { calls += 1 })
        try await staysTrue { calls == 2 }
        #expect(page.refreshKey(nil) == updated)
    }
}
