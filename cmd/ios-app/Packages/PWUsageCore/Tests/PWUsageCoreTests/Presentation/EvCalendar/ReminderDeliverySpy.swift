import Foundation
import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
final class ReminderDeliverySpy: ChargeReminderDelivery {
    var status: ChargeReminderPermission = .authorized
    var failAdd = false
    var holdAdd = false
    var adding: CheckedContinuation<Void, Never>?
    var pendingIDs: [String] = []
    var deliveredIDs: [String] = []
    private(set) var addedRequests: [ChargeReminderNotice] = []
    private(set) var removedIDs: [String] = []
    private(set) var requestAuthorizationCount = 0

    func permission() async -> ChargeReminderPermission { status }

    func requestAuthorization() async throws -> Bool {
        requestAuthorizationCount += 1
        status = .authorized
        return true
    }

    func pendingNotificationIdentifiers() async -> [String] { pendingIDs }

    func deliveredNotificationIdentifiers() async -> [String] { deliveredIDs }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        deliveredIDs.removeAll { identifiers.contains($0) }
    }

    func addNotificationRequest(_ request: ChargeReminderNotice) async throws {
        if holdAdd { await withCheckedContinuation { adding = $0 } }
        if failAdd { throw URLError(.cannotConnectToHost) }
        addedRequests.append(request)
        if !pendingIDs.contains(request.identifier) { pendingIDs.append(request.identifier) }
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        removedIDs.append(contentsOf: identifiers)
        pendingIDs.removeAll { identifiers.contains($0) }
    }
}
