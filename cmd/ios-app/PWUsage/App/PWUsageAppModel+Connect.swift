import PWUsageCore

extension PWUsageAppModel: TeslaConnectionSession {
    /// A legacy handoff can replace the account, even if the same homes are returned.
    /// Invalidate the old scope before storing the cookie, including when expiry raced the sheet.
    func legacySignIn() async throws {
        let needsConfirmation = coordinator?.requiresTeslaReconnect == true
        var discardedGeneration: Int?
        try await authService.signIn { [weak self] in
            guard let self, accountScopeID != nil || offlineAccess != nil || expiredAccess != nil else { return }
            discardHome()
            discardedGeneration = siteInstallGeneration
        }
        guard discardedGeneration == siteInstallGeneration, !isSigningOut else { return }
        await bootstrap()
        if needsConfirmation, let coordinator, coordinator.canRequestAccountData {
            await coordinator.refreshAll(trigger: .automaticRecovery)
        }
    }

    var hasAuthenticatedSession: Bool { authService.isAuthenticated }

    func presentTeslaLogin(ticket: String) async throws {
        try await authService.connectTesla(ticket: ticket)
    }

    func refreshReconnectedHistory() async {
        coordinator?.requiresTeslaCommandReauthorization = false
        await siteHistory?.fullHistory.refresh()
    }

    func confirmTeslaRecovery() async {
        // Only a fresh reading clears the reconnect screen. Stay "Connecting…" until it
        // lands, or the screen offers its button again after the auth sheet closes.
        // The app is asking, not the person: recovery joins the restored poll and imports no history.
        if let coordinator, coordinator.requiresTeslaReconnect, coordinator.canRequestAccountData {
            await coordinator.refreshAll(trigger: .automaticRecovery)
        }
    }
}
