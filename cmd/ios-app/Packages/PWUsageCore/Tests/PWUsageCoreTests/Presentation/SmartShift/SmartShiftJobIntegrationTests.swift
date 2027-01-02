import Foundation
@testable import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
struct SmartShiftJobIntegrationTests {
    private final class Session: SmartShiftReminderSession {
        var selectedSiteID = "site-1"
        var siteGeneration = 0
        var canRequestAccountData = true
        var focusedEvVehicleJobID: String? = "dryer"
    }

    @Test("Smart Shift opens on the job this phone picked")
    func defaultJobIsThisPhonesPick() async throws {
        let fixture = await JobsStoreFixture(cached: SiteJob.starters(), loaded: false)
        func reopen() -> LoadProfileStore {
            LoadProfileStore(siteID: fixture.store.siteID, transport: fixture.transport,
                             cache: fixture.cache, picks: fixture.picks)
        }
        #expect(SmartShiftJobMenu.shownJobID(store: reopen()) == "car")
        try reopen().selectProfile(id: "dryer")
        #expect(SmartShiftJobMenu.shownJobID(store: reopen()) == "dryer")
    }

    @Test func shownJobFallsBackWhenPickIsDeleted() async throws {
        let fixture = await JobsStoreFixture()
        try fixture.store.selectProfile(id: "washer")
        #expect(SmartShiftJobMenu.shownJobID(store: fixture.store) == "washer")
        _ = try await fixture.transport.send(.delete(id: "washer"), siteID: fixture.store.siteID)
        await fixture.store.refresh()
        #expect(SmartShiftJobMenu.shownJobID(store: fixture.store) == "car")
    }

    @Test func knownJobDoesNotFetchAndUnloadedJobsWait() async {
        let fixture = await JobsStoreFixture(loaded: false)
        let session = Session()
        let before = session.reminderKey(for: fixture.store)
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(session.focusedEvVehicleJobID == "dryer")
        #expect(await fixture.transport.fetchCount == 0)
        await fixture.store.refresh()
        #expect(before != session.reminderKey(for: fixture.store))
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(session.focusedEvVehicleJobID == nil)
        #expect(fixture.store.selectedProfileID == "dryer")
        #expect(await fixture.transport.fetchCount == 1)
    }

    @Test(arguments: [true, false])
    func staleCacheGetsOneLookupBeforeConsumingTheLink(found: Bool) async {
        let jobs = SiteJob.starters()
        let cached = jobs.filter { $0.id != "dryer" }
        let fixture = await JobsStoreFixture(server: found ? jobs : cached, cached: cached, loaded: false)
        let session = Session()
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(await fixture.transport.fetchCount == 1)
        #expect(fixture.store.selectedProfileID == (found ? "dryer" : "car"))
        #expect(session.focusedEvVehicleJobID == nil)
    }

    @Test func offlineLookupKeepsLinkForRecovery() async {
        let fixture = await JobsStoreFixture(cached: [], loaded: false)
        await fixture.transport.failFetches(with: URLError(.notConnectedToInternet))
        let session = Session()
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(session.focusedEvVehicleJobID == "dryer")
        #expect(fixture.store.loadState == .showingCached)
        await fixture.transport.failFetches(with: nil)
        await fixture.store.refresh()
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(fixture.store.selectedProfileID == "dryer")
        #expect(session.focusedEvVehicleJobID == nil)
    }

    @Test func aStoreFromAnotherHomeCannotConsumeTheLink() async {
        let fixture = await JobsStoreFixture(siteID: "other")
        let session = Session()
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(session.focusedEvVehicleJobID == "dryer")
        #expect(fixture.store.selectedProfileID == "car")
    }

    @Test func cancelledTransportCannotConfirmAMissingJob() async {
        let fixture = await JobsStoreFixture(cached: [], loaded: false)
        let session = Session()
        await fixture.transport.failFetches(with: CancellationError())
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(session.focusedEvVehicleJobID == "dryer")
        await fixture.transport.failFetches(with: nil)
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(fixture.store.selectedProfileID == "dryer")
    }

    @Test func cancelledTaskCannotConsumeALateSuccess() async {
        let fixture = await JobsStoreFixture(cached: [], loaded: false)
        let session = Session()
        await fixture.transport.holdNextFetch()
        let lookup = Task { await session.applyReminderLink(siteID: "site-1", store: fixture.store) }
        await fixture.transport.waitForFetches(1)
        lookup.cancel()
        await fixture.transport.releaseHeldFetch()
        await lookup.value
        #expect(session.focusedEvVehicleJobID == "dryer")
        #expect(fixture.store.selectedProfileID == "car")
    }

    @Test func offlineLinkSelectsCachedJobWithoutOverridingALaterPick() async throws {
        let fixture = await JobsStoreFixture(cached: SiteJob.starters(), loaded: false)
        let session = Session()
        session.canRequestAccountData = false
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(fixture.store.selectedProfileID == "dryer")
        #expect(session.focusedEvVehicleJobID == nil)
        try fixture.store.selectProfile(id: "washer")
        session.canRequestAccountData = true
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(fixture.store.selectedProfileID == "washer")
        #expect(await fixture.transport.fetchCount == 0)
    }

    @Test func failedVerificationWaitsForRestoredAccess() async {
        let fixture = await JobsStoreFixture(cached: [], loaded: false)
        let session = Session()
        session.canRequestAccountData = false
        let waiting = session.reminderKey(for: fixture.store)
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(await fixture.transport.fetchCount == 0)
        #expect(session.focusedEvVehicleJobID == "dryer")
        session.canRequestAccountData = true
        #expect(waiting != session.reminderKey(for: fixture.store))
        await session.applyReminderLink(siteID: "site-1", store: fixture.store)
        #expect(fixture.store.selectedProfileID == "dryer")
    }

    enum Replacement: CaseIterable { case home, session, link }

    @Test(arguments: Replacement.allCases)
    func oldLookupCannotConsumeNewLink(_ replacement: Replacement) async {
        let fixture = await JobsStoreFixture(cached: [], loaded: false)
        let session = Session()
        let original = session.reminderKey(for: fixture.store)
        await fixture.transport.holdNextFetch()
        let lookup = Task { await session.applyReminderLink(siteID: "site-1", store: fixture.store) }
        await fixture.transport.waitForFetches(1)
        switch replacement {
        case .home: session.selectedSiteID = "other"
        case .session: session.siteGeneration += 1
        case .link: session.focusedEvVehicleJobID = "washer"
        }
        #expect(original != session.reminderKey(for: fixture.store))
        await fixture.transport.releaseHeldFetch()
        await lookup.value
        #expect(session.focusedEvVehicleJobID == (replacement == .link ? "washer" : "dryer"))
        #expect(fixture.store.selectedProfileID == "car")
    }

    @Test func pageEditKeepsTheCurrentPick() async throws {
        let fixture = await JobsStoreFixture()
        let editor = JobEditor()
        let job = try #require(fixture.store.profile(id: "dryer"))
        var value = ProfileDraft(profile: job)
        editor.open(value, efficiencyFirst: true)
        #expect(editor.efficiencyFirst)
        value.name = ""
        #expect(!editor.saveExisting(value, in: fixture.store))
        #expect(editor.draft != nil)
        #expect(editor.editorError != nil)
        value.name = "New dryer"
        #expect(editor.saveExisting(value, in: fixture.store))
        await fixture.store.waitUntilIdle()
        #expect(editor.draft == nil)
        #expect(fixture.store.profile(id: job.id)?.name == value.name)
        #expect(fixture.store.selectedProfileID == "car")
        editor.open(value)
        #expect(!editor.efficiencyFirst)
        #expect(editor.editorError == nil)
    }

    @Test func removedJobCannotBeSelectedOrSaved() async throws {
        let fixture = await JobsStoreFixture()
        let editor = JobEditor()
        let job = try #require(fixture.store.profile(id: "dryer"))
        let draft = ProfileDraft(profile: job)
        editor.open(draft)
        editor.pendingDeletion = job
        editor.confirmDeletion(in: fixture.store)
        await fixture.store.waitUntilIdle()
        #expect(editor.pendingDeletion == nil)
        editor.pendingDeletion = job
        editor.confirmDeletion(in: fixture.store)
        #expect(editor.pendingDeletion == nil)
        #expect(editor.validationMessage != nil)
        editor.validationMessage = nil
        #expect(!editor.select(job, in: fixture.store))
        #expect(editor.validationMessage != nil)
        #expect(!editor.saveExisting(draft, in: fixture.store))
        #expect(editor.draft == draft)
        #expect(editor.editorError != nil)
    }
}
