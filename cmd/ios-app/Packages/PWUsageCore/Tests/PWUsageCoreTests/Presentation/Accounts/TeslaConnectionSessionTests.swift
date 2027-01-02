import PWUsageCore
@testable import PWUsagePresentation
import Testing

@MainActor
struct TeslaConnectionSessionTests {
    private static let signIn = AuthGate.signIn(passkeysAvailable: false)
    private static func on(_ gate: AuthGate) -> AuthStatus { AuthStatus(gate: gate, accountsSignIn: true) }

    private final class Session: TeslaConnectionSession {
        var screenState: SessionScreen
        var gateSession = AccountGateState()
        var authStatus: AuthStatus?
        let accounts: AccountsAPIGateFake
        var accountsAPI: (any AccountsAPI)? { accounts }
        var isDemo = false
        var isSigningOut = false
        var hasLocalSessionToEnd = true
        var isSigningIn = false
        var signInMessage: String?
        var hasAuthenticatedSession = true
        var siteRequestCount = 0
        var siteInstallGeneration = 0
        var loginError: TeslaLoginError?
        var supersedeAt: String?
        var effects: [String] = []

        init(_ gate: AuthGate? = .connectTesla) {
            screenState = gate == .connectTesla ? .accountGate(.connectTesla) : .signedIn
            authStatus = gate.map { AuthStatus(gate: $0, accountsSignIn: true) }
            accounts = AccountsAPIGateFake([authStatus])
        }

        func claimSiteInstall() -> Int {
            siteInstallGeneration += 1
            return siteInstallGeneration
        }

        func invalidateSession(message _: String?, refreshStatus _: Bool) async {
            siteInstallGeneration += 1
            effects.append("invalidate")
            screenState = .signedOut
            gateSession.invalidatePendingReads()
        }

        func restoreGateSession() { effects.append("restore") }
        func prepareForGate(_: AuthGate) {
            siteInstallGeneration += 1
            effects.append("prepare")
        }
        func reloadSitesAfterSignIn() async { effects.append("reload") }
        func presentDemoSheet() { effects.append("demo") }
        func legacySignIn() async throws {
            // Replacing the signed-in home retires the outer reconnect.
            siteInstallGeneration += 1
            effects.append("legacy")
        }
        func presentTeslaLogin(ticket: String) async throws {
            effects.append(ticket)
            if supersedeAt == "login" { siteInstallGeneration += 1 }
            if let loginError { throw loginError }
        }

        func refreshReconnectedHistory() async {
            effects.append("history")
            if supersedeAt == "history" { siteInstallGeneration += 1 }
        }

        func confirmTeslaRecovery() async { effects.append("confirm") }
    }

    @Test(arguments: [AuthGate.connectTesla, .signIn(passkeysAvailable: false)])
    func gateDiscoveredDuringReconnectRetiresLogin(_ gate: AuthGate) async {
        let model = Session(nil)
        model.accounts.statuses = [Self.on(gate)]
        await model.reconnectTesla()
        #expect(model.screenState == .accountGate(gate))
        #expect(model.accounts.ticketRequests == 0)
        #expect(model.effects == (gate == .connectTesla ? ["prepare"] : ["invalidate", "prepare"]))
        #expect(model.signInMessage == nil)
        #expect(!model.isSigningIn)
        #expect(model.siteRequestCount == 0)
    }

    @Test func reconnectUnknownMode() async {
        let model = Session(nil)
        model.accounts.statusError = PWUsageAPIError.invalidResponse
        await model.reconnectTesla()
        #expect(model.effects == ["restore"])
        #expect(model.accounts.ticketRequests == 0)
        #expect(model.signInMessage == "Could not reconnect Tesla. Try again.")
        #expect(model.screenState == .signedIn)
        #expect(model.siteRequestCount == 0)
    }

    @Test(arguments: [true, false])
    func recoverReconnectMode(enabled: Bool) async {
        let model = Session(nil)
        model.accounts.statuses = [AuthStatus(gate: .ready, accountsSignIn: enabled)]
        await model.reconnectTesla()
        #expect(model.accounts.statusReads == 1)
        #expect(model.accounts.ticketRequests == (enabled ? 1 : 0))
        #expect(model.effects == (enabled ? ["tkt-1", "history", "reload", "confirm"] : ["legacy"]))
        #expect(!model.isSigningIn)
        #expect(model.siteRequestCount == 0)
    }

    @Test(arguments: [true, false])
    func unauthorizedTicketRoutesWithoutStaleMessage(reconnecting: Bool) async {
        let model = Session(reconnecting ? .ready : .connectTesla)
        model.accounts.ticketError = AccountsAPIError.rejected(statusCode: 401)
        model.accounts.statuses = [Self.on(Self.signIn)]
        if reconnecting { await model.reconnectTesla() } else { await model.connectTesla() }
        #expect(model.accounts.statusReads == 1)
        #expect(model.screenState == .accountGate(Self.signIn))
        #expect(model.effects == ["restore", "invalidate", "prepare"])
        #expect(model.signInMessage == nil)
        #expect(!model.isSigningIn)
    }

    @Test func connectFailureMessageStillShows() async {
        let model = Session()
        model.accounts.ticketError = AccountsAPIError.rejected(statusCode: 500)
        await model.connectTesla()
        #expect(model.accounts.statusReads == 0)
        #expect(model.screenState == .accountGate(.connectTesla))
        #expect(model.signInMessage == "Could not connect Tesla. Try again.")
    }

    @Test(arguments: [true, false])
    func connectUnavailableRefreshesTheGate(expired: Bool) async {
        let model = Session()
        model.loginError = .connectUnavailable
        if expired { model.accounts.statuses = [Self.on(Self.signIn)] }
        await model.connectTesla()
        #expect(model.accounts.statusReads == 1)
        #expect(model.screenState == .accountGate(expired ? Self.signIn : .connectTesla))
        #expect(model.signInMessage == (expired ? nil : "Something changed while connecting. Try again."))
    }

    @Test func connectWithUnreadableStatusShowsAMessage() async {
        let model = Session()
        model.accounts.statusError = PWUsageAPIError.invalidResponse
        await model.connectTesla()
        #expect(model.effects == ["tkt-1"])
        #expect(model.signInMessage == "Something went wrong. Try again.")
        #expect(!model.isSigningIn)
    }

    @Test func clearingGateReloadsExactlyOnce() async {
        let model = Session()
        model.accounts.statuses = [Self.on(.ready)]
        await model.connectTesla()
        #expect(model.effects == ["tkt-1", "restore", "reload"])
    }

    @Test(arguments: ["login", "history"])
    func newerSiteRequestRetiresRecovery(stage: String) async {
        let model = Session(.ready)
        model.supersedeAt = stage
        await model.reconnectTesla()
        #expect(model.effects == (stage == "login" ? ["tkt-1"] : ["tkt-1", "history"]))
        #expect(model.siteRequestCount == 0)
        #expect(!model.isSigningIn)
    }

    @Test func supersededFailureDoesNotRestoreCredentials() async {
        let model = Session(.ready)
        model.supersedeAt = "login"
        model.loginError = .connectUnavailable
        await model.reconnectTesla()
        #expect(model.effects == ["tkt-1"])
        #expect(model.signInMessage == nil)
        #expect(model.accounts.statusReads == 0)
    }

    @Test func secondAttemptCannotStartDuringModeLookup() async throws {
        let model = Session(nil)
        model.accounts.holdStatuses = true
        let first = Task { await model.reconnectTesla() }
        try await eventually { model.accounts.heldStatusCount == 1 }
        #expect(model.isSigningIn)
        #expect(model.siteRequestCount == 1)
        model.accounts.holdStatuses = false
        await model.reconnectTesla()
        #expect(model.accounts.statusReads == 1)
        model.accounts.resumeStatus(0, with: Self.on(.ready))
        await first.value
        #expect(model.accounts.ticketRequests == 1)
        #expect(model.siteRequestCount == 0)
    }

    @Test("Sign-in messages explain missing Powerwall access and stay silent on cancel")
    func signInMessageForAuthErrors() {
        #expect(TeslaLoginError.cancelled.signInMessage == nil)
        #expect(TeslaLoginError.noSites.signInMessage
            == "Tesla sign-in worked, but this account has no Powerwall access. "
            + "If someone removed your access in Tesla, ask them to add you again.")
        #expect(TeslaLoginError.serverRejectedLogin.signInMessage == "Could not complete sign-in. Try again.")
        #expect(TeslaLoginError.accountSignInRequired.signInMessage
            == "This account signs in with its email or a passkey.")
    }
}
