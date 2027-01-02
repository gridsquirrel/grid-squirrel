import Foundation
import PWUsageCore

enum ChargeReminderPermission {
    case notDetermined, denied, authorized, provisional, ephemeral, unknown

    var allowsDelivery: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral: true
        case .denied, .notDetermined, .unknown: false
        }
    }
}

struct ChargeReminderNotice {
    enum Trigger {
        case calendar(Date, TimeZone)
        #if DEBUG
            case preview
        #endif
    }

    let identifier: String
    let title: String
    let body: String
    let link: URL
    let trigger: Trigger
    static let soundFileName = "ChargeTap.wav"
}

@MainActor
protocol ChargeReminderDelivery: AnyObject {
    func permission() async -> ChargeReminderPermission
    func requestAuthorization() async throws -> Bool
    func pendingNotificationIdentifiers() async -> [String]
    func deliveredNotificationIdentifiers() async -> [String]
    func removeDeliveredNotifications(withIdentifiers identifiers: [String])
    func addNotificationRequest(_ request: ChargeReminderNotice) async throws
    func removePendingNotificationRequests(withIdentifiers identifiers: [String])
}

/// Serialize home refreshes and account cleanup against one delivery queue.
/// The device adapter converts the notice to the platform's notification request.
@MainActor
final class EvChargeNotificationScheduler: ChargeReminderScheduling {
    private var generation = 0
    private var pendingWork: Task<Void, Never>?
    private struct PendingCycle: Equatable {
        let cycleKey: String
        let signature: String
    }

    private static let deliveredKeysDefaultsKey = "pwusage.evChargeNudges.delivered.v3"
    private static let pendingCyclesDefaultsKey = "pwusage.evChargeNudges.pending.v3"
    private static let maximumStoredKeys = 48

    private let center: any ChargeReminderDelivery
    private let userDefaults: UserDefaults

    init(
        center: any ChargeReminderDelivery,
        userDefaults: UserDefaults = .standard
    ) {
        self.center = center
        self.userDefaults = userDefaults
    }

    func authorizationStatus() async -> ChargeReminderPermission {
        await center.permission()
    }

    func requestAuthorization() async -> ChargeReminderPermission {
        _ = try? await center.requestAuthorization()
        return await center.permission()
    }

    func sync(siteID: String, forecast: EvCalendarForecast, now: Date,
              savedSessions: [String: [EvPlannedChargeSession]] = [:]) async -> ChargeReminderPermission {
        let currentGeneration = generation
        return await enqueue {
            await self.reconcile(siteID: siteID, forecast: forecast, now: now, generation: currentGeneration,
                                 savedSessions: savedSessions)
        }.value
    }

    private func reconcile(
        siteID: String, forecast: EvCalendarForecast, now: Date, generation currentGeneration: Int,
        savedSessions: [String: [EvPlannedChargeSession]]
    ) async -> ChargeReminderPermission {
        let status = await center.permission()
        guard currentGeneration == generation else { return status }
        guard status.allowsDelivery, forecast.hasCalendars else {
            await removePending(for: siteID)
            return status
        }

        let prefix = "ev-charge-\(siteID)-"
        let pendingIDs = Set(await center.pendingNotificationIdentifiers())
        guard currentGeneration == generation else { return status }
        var deliveredCycles = storedDeliveredCycles()
        var pendingCycles = storedPendingCycles()
        promoteDeliveredCycles(
            prefix: prefix, pendingIDs: pendingIDs,
            pendingCycles: &pendingCycles, deliveredCycles: &deliveredCycles
        )

        let activePlans = EvChargeNotificationPlanner.planNotifications(
            siteID: siteID,
            forecast: forecast,
            now: now,
            deliveredCycleKeys: deliveredCycles, savedSessions: savedSessions
        )
        removeStale(pendingIDs, prefix: prefix, plans: activePlans, cycles: &pendingCycles)

        let timeZone = TimeZone(identifier: forecast.timeZone) ?? .gmt
        for plan in activePlans {
            let signature = Self.planSignature(plan)
            if pendingIDs.contains(plan.identifier),
               pendingCycles[plan.identifier] == PendingCycle(cycleKey: plan.cycleKey, signature: signature) {
                continue
            }
            let request = ChargeReminderNotice(
                identifier: plan.identifier, title: plan.title, body: plan.body,
                link: plan.deepLinkURL, trigger: .calendar(plan.fireDate, timeZone)
            )
            do {
                try await center.addNotificationRequest(request)
                guard currentGeneration == generation else { return status }
                pendingCycles[plan.identifier] = PendingCycle(cycleKey: plan.cycleKey, signature: signature)
            } catch {
                continue
            }
        }

        saveDeliveredCycles(deliveredCycles)
        savePendingCycles(pendingCycles)
        return status
    }

    private func removeStale(
        _ pendingIDs: Set<String>, prefix: String, plans: [EvChargeNotificationRequest],
        cycles: inout [String: PendingCycle]
    ) {
        let wanted = Set(plans.map(\.identifier))
        let stale = pendingIDs.filter { $0.hasPrefix(prefix) && !wanted.contains($0) }
        center.removePendingNotificationRequests(withIdentifiers: Array(stale))
        for id in stale { cycles.removeValue(forKey: id) }
    }

    func clearPendingNotifications(for siteID: String) async {
        await beginClearingPendingNotifications(for: siteID).value
    }

    /// Queue immediately so a launch refresh cannot schedule a replacement ahead of cleanup.
    func beginClearingPendingNotifications(for siteID: String) -> Task<Void, Never> {
        enqueue { await self.removePending(for: siteID) }
    }

    private func removePending(for siteID: String) async {
        let prefix = "ev-charge-\(siteID)-"
        let pendingIDs = Set(await center.pendingNotificationIdentifiers())
        var deliveredCycles = storedDeliveredCycles()
        var pendingCycles = storedPendingCycles()
        promoteDeliveredCycles(
            prefix: prefix, pendingIDs: pendingIDs,
            pendingCycles: &pendingCycles, deliveredCycles: &deliveredCycles
        )
        let matching = pendingIDs.filter { $0.hasPrefix(prefix) }
        if !matching.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: Array(matching))
            for id in matching {
                pendingCycles.removeValue(forKey: id)
            }
        }
        saveDeliveredCycles(deliveredCycles)
        savePendingCycles(pendingCycles)
    }

    func beginClearingNotifications() -> Task<Void, Never> {
        generation += 1
        let currentGeneration = generation
        return enqueue { await self.clearAllNotifications(generation: currentGeneration) }
    }

    /// Keep additions, per-home invalidation and sign-out in request order. A
    /// pending add must finish before we ask the system which reminders to remove.
    private func enqueue<Result: Sendable>(
        _ action: @escaping @MainActor () async -> Result
    ) -> Task<Result, Never> {
        let previous = pendingWork
        let task = Task {
            await previous?.value
            return await action()
        }
        pendingWork = Task { _ = await task.value }
        return task
    }

    func clearAllNotifications() async {
        await beginClearingNotifications().value
    }

    private func clearAllNotifications(generation currentGeneration: Int) async {
        let pendingIDs = await center.pendingNotificationIdentifiers()
        guard currentGeneration == generation else { return }
        let matching = pendingIDs.filter { $0.hasPrefix("ev-charge-") }
        if !matching.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: matching)
        }
        let delivered = await center.deliveredNotificationIdentifiers().filter { $0.hasPrefix("ev-charge-") }
        guard currentGeneration == generation else { return }
        if !delivered.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: delivered)
        }
        savePendingCycles([:])
        saveDeliveredCycles([])
    }

    private func promoteDeliveredCycles(
        prefix: String,
        pendingIDs: Set<String>,
        pendingCycles: inout [String: PendingCycle],
        deliveredCycles: inout Set<String>
    ) {
        let deliveredIDs = pendingCycles.keys.filter { $0.hasPrefix(prefix) && !pendingIDs.contains($0) }
        for id in deliveredIDs {
            if let record = pendingCycles.removeValue(forKey: id) {
                deliveredCycles.insert(record.cycleKey)
            }
        }
    }

    private func storedDeliveredCycles() -> Set<String> {
        Set(userDefaults.stringArray(forKey: Self.deliveredKeysDefaultsKey) ?? [])
    }

    private func saveDeliveredCycles(_ keys: Set<String>) {
        let trimmed = Array(keys.sorted().suffix(Self.maximumStoredKeys))
        userDefaults.set(trimmed, forKey: Self.deliveredKeysDefaultsKey)
    }

    private func storedPendingCycles() -> [String: PendingCycle] {
        guard let raw = userDefaults.dictionary(forKey: Self.pendingCyclesDefaultsKey) as? [String: [String: String]]
        else { return [:] }
        var result: [String: PendingCycle] = [:]
        for (id, entry) in raw {
            if let cycleKey = entry["cycleKey"], let signature = entry["signature"] {
                result[id] = PendingCycle(cycleKey: cycleKey, signature: signature)
            }
        }
        return result
    }

    private func savePendingCycles(_ cycles: [String: PendingCycle]) {
        let encoded = cycles.mapValues { ["cycleKey": $0.cycleKey, "signature": $0.signature] }
        userDefaults.set(encoded, forKey: Self.pendingCyclesDefaultsKey)
    }

    private static func planSignature(_ plan: EvChargeNotificationRequest) -> String {
        "\(Int(plan.fireDate.timeIntervalSince1970))|\(plan.body)|\(ChargeReminderNotice.soundFileName)"
    }

    #if DEBUG
        func enqueuePreview(_ notice: ChargeReminderNotice) async -> Bool {
            let currentGeneration = generation
            return await enqueue { [self] in
                let permission = await center.permission()
                guard permission.allowsDelivery,
                      generation == currentGeneration else { return false }
                do {
                    try await center.addNotificationRequest(notice)
                    return true
                } catch {
                    return false
                }
            }.value
        }
    #endif
}
