import PWUsageCore

/// The account gate and dashboard share the login handoff. Only a dashboard
/// reconnect owns a site installation and waits for a confirming reading.
@MainActor
protocol TeslaConnectionSession: SiteInstallSession {
    var isSigningIn: Bool { get set }
    var signInMessage: String? { get set }
    var hasAuthenticatedSession: Bool { get }

    func presentDemoSheet()
    func legacySignIn() async throws
    func presentTeslaLogin(ticket: String) async throws
    func refreshReconnectedHistory() async
    func confirmTeslaRecovery() async
}

extension TeslaConnectionSession {
    func connectTesla() async {
        if isDemo { return presentDemoSheet() }
        guard accountsSignIn, !isSigningIn, !isSigningOut else { return }
        isSigningIn = true
        defer { isSigningIn = false }
        guard await attemptTeslaLogin(generation: nil, fallback: "Could not connect Tesla. Try again.") else { return }
        switch await readGate() {
        case .applied(reloadedSites: true), .superseded: return
        case .applied(reloadedSites: false): if !isGated { await reloadSitesAfterSignIn() }
        case .unreadable: signInMessage = "Something went wrong. Try again."
        }
    }

    func reconnectTesla() async {
        if isDemo { return presentDemoSheet() }
        guard screenState == .signedIn, !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }
        siteRequestCount += 1
        defer { siteRequestCount -= 1 }
        let generation = claimSiteInstall()
        guard await attemptTeslaLogin(generation: generation, fallback: "Could not reconnect Tesla. Try again.")
        else { return }
        await refreshReconnectedHistory()
        guard generation == siteInstallGeneration, !Task.isCancelled else { return }
        await reloadSitesAfterSignIn()
        await confirmTeslaRecovery()
    }

    private func attemptTeslaLogin(generation: Int?, fallback: String) async -> Bool {
        signInMessage = nil
        let wasAuthenticated = hasAuthenticatedSession
        let screen = screenState
        do {
            try await runTeslaLogin()
            return generation == nil || generation == siteInstallGeneration
        } catch {
            if let generation, generation != siteInstallGeneration { return false }
            // A failed exchange can clear the local flag while the dashboard cookie remains valid.
            if wasAuthenticated { restoreGateSession() }
            let message = await connectFailureMessage(error, fallback: fallback)
            if screenState == screen { signInMessage = message }
            return false
        }
    }

    /// The Tesla login sheet. With accounts on, a single-use ticket first ties the sheet to the
    /// signed-in account (the sheet shares no cookies with the app); off, it is today's sign-in.
    private func runTeslaLogin() async throws {
        // A successful homes read can restore the dashboard before the sign-in mode is known.
        if accountsAPI != nil, authStatus == nil {
            let generation = siteInstallGeneration
            guard case .applied = await readGate(), generation == siteInstallGeneration,
                  screenState == .signedIn, !isSigningOut, !Task.isCancelled
            else { throw PWUsageAPIError.invalidResponse }
        }
        if allowsTeslaSignIn { return try await legacySignIn() }
        guard accountsSignIn, let accountsAPI else { throw PWUsageAPIError.invalidResponse }
        let ticket = try await accountsAPI.connectTicket()
        try await presentTeslaLogin(ticket: ticket)
    }

    /// The message for a failed Tesla login, or nil when the person cancelled. A refusal never ends
    /// the session; a ticket request the server answers 401 means the session is gone, so the gate
    /// is re-read.
    private func connectFailureMessage(_ error: Error, fallback: String) async -> String? {
        if let authError = error as? TeslaLoginError {
            switch authError {
            case .cancelled: return nil
            case .connectUnavailable:
                // The session may be what changed; the next gate read sends a stale one to sign-in.
                if accountsSignIn { await refreshGate() }
                return authError.signInMessage
            case .connectRefused, .noSites: return authError.signInMessage
            default: return fallback
            }
        }
        if accountsSignIn, Self.isUnauthorized(error) { await refreshGate() }
        return fallback
    }

    private static func isUnauthorized(_ error: Error) -> Bool {
        (error as? AccountsAPIError) == .rejected(statusCode: 401) || (error as? PWUsageAPIError) == .signInRequired
    }
}
