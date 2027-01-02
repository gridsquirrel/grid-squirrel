import Foundation
@testable import PWUsagePresentation
import Testing

@Suite("Charging notifications presentation")
struct ChargingNotificationsPresentationTests {
    @Test("Each permission maps to offer, on or off")
    func states() {
        #expect(ChargingNotificationsPresentation.state(for: .notDetermined) == .offer)
        #expect(ChargingNotificationsPresentation.state(for: .authorized) == .enabled)
        #expect(ChargingNotificationsPresentation.state(for: .provisional) == .enabled)
        #expect(ChargingNotificationsPresentation.state(for: .ephemeral) == .enabled)
        #expect(ChargingNotificationsPresentation.state(for: .denied) == .disabled)
    }

    @Test("Symbols and labels match the Smart Shift bell")
    func symbolsAndLabels() {
        typealias Presentation = ChargingNotificationsPresentation
        #expect(Presentation.symbol(for: .offer) == "bell")
        #expect(Presentation.symbol(for: .enabled) == "bell.fill")
        #expect(Presentation.symbol(for: .disabled) == "bell.slash")
        #expect(Presentation.label(for: .offer) == "Notify me when to plug in")
        #expect(Presentation.label(for: .enabled) == "Charging notifications on")
        #expect(Presentation.label(for: .disabled) == "Charging notifications off")
    }

    @Test func hiddenWithoutAnEligibleCar() {
        typealias Bell = ChargingNotificationsPresentation
        #expect(Bell(isCar: false, hasCalendars: true, permission: .authorized) == nil)
        #expect(Bell(isCar: true, hasCalendars: false, permission: .authorized) == nil)
        #expect(Bell(isCar: true, hasCalendars: true, permission: nil) == nil)
    }

    @Test(arguments: [ChargeReminderPermission.notDetermined, .authorized, .denied, .ephemeral, .provisional, .unknown])
    func onlyUndeterminedPermissionPrompts(_ permission: ChargeReminderPermission) throws {
        let bell = try #require(ChargingNotificationsPresentation(
            isCar: true, hasCalendars: true, permission: permission))
        let prompts = permission == .notDetermined
        #expect(bell.action == (prompts ? .requestPermission : .openSettings))
        #expect(bell.accessibilityHint == (prompts ? "" : "Opens notification settings"))
        #expect((bell.state == .enabled) == permission.allowsDelivery)
    }
}
