extension EvPlanStore: ChargeReminderStorage {}

typealias EvChargeReminders = ChargeReminderSession<EvPlanStore, EvChargeNotificationScheduler>

extension ChargeReminderSession where Store == EvPlanStore, Scheduler == EvChargeNotificationScheduler {
    convenience init() {
        self.init(scheduler: .shared, status: .notDetermined)
    }
}
