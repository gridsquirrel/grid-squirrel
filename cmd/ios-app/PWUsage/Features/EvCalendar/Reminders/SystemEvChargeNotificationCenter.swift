import Foundation
import PWUsageCore
import UserNotifications

@MainActor
protocol EvChargeNotificationCenter: ChargeReminderDelivery {
    func authorizationStatus() async -> UNAuthorizationStatus
    func addNotificationRequest(_ request: UNNotificationRequest) async throws
}

extension EvChargeNotificationCenter {
    func permission() async -> ChargeReminderPermission {
        switch await authorizationStatus() {
        case .authorized: .authorized
        case .denied: .denied
        case .provisional: .provisional
        case .ephemeral: .ephemeral
        case .notDetermined: .notDetermined
        @unknown default: .unknown
        }
    }

    func addNotificationRequest(_ notice: ChargeReminderNotice) async throws {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = UNNotificationSound(named: UNNotificationSoundName(ChargeReminderNotice.soundFileName))
        content.userInfo = ["deepLink": notice.link.absoluteString]
        let trigger: UNNotificationTrigger
        switch notice.trigger {
        case let .calendar(date, timeZone):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            components.calendar = calendar
            components.timeZone = timeZone
            trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        #if DEBUG
            case .preview:
                trigger = UNTimeIntervalNotificationTrigger(timeInterval: 10, repeats: false)
        #endif
        }
        try await addNotificationRequest(UNNotificationRequest(
            identifier: notice.identifier, content: content, trigger: trigger))
    }
}

@MainActor
final class SystemEvChargeNotificationCenter: EvChargeNotificationCenter {
    static let shared = SystemEvChargeNotificationCenter()
    private var center: UNUserNotificationCenter { .current() }

    func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await center.notificationSettings()
        return settings.authorizationStatus
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func pendingNotificationIdentifiers() async -> [String] {
        let requests = await center.pendingNotificationRequests()
        return requests.map(\.identifier)
    }

    func deliveredNotificationIdentifiers() async -> [String] {
        await center.deliveredNotifications().map(\.request.identifier)
    }

    func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func addNotificationRequest(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

extension EvChargeNotificationScheduler {
    static let shared = EvChargeNotificationScheduler(center: SystemEvChargeNotificationCenter.shared)

    #if DEBUG
        static func canTestReminder(apiOrigin: URL?) -> Bool {
            guard let host = apiOrigin?.host?.lowercased() else { return false }
            return !AppConfiguration.releasedAPIOriginHosts.contains(host)
        }

        func scheduleTestReminder(
            siteID: String, apiOrigin: URL?, forecast: EvCalendarForecast? = nil, now: Date = .now
        ) async -> Bool {
            guard Self.canTestReminder(apiOrigin: apiOrigin),
                  let link = EvChargeNotificationPlanner.smartShiftDeepLink(siteID: siteID, vehicleJobID: "")
            else { return false }
            let plan = forecast.flatMap { forecast -> EvChargeNotificationRequest? in
                guard forecast.siteId == siteID else { return nil }
                return EvChargeNotificationPlanner.planNotifications(
                    siteID: siteID, forecast: forecast, now: now, deliveredCycleKeys: []
                ).min { $0.fireDate < $1.fireDate }
            }
            // Sign-out clears this prefix. No home or charging cycle owns the test.
            return await enqueuePreview(ChargeReminderNotice(
                identifier: "ev-charge-test",
                title: plan.map { "Test · " + $0.title } ?? "Test · Example EV: good time to charge",
                body: plan?.body ?? "Plug in at 8:00 PM to charge to 80% (Off-Peak).",
                link: plan?.deepLinkURL ?? link, trigger: .preview
            ))
        }
    #endif
}
