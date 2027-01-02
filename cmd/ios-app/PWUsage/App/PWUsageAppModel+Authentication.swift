import Foundation
import PWUsageCore

extension PWUsageAppModel {
    func signIn() async {
        if isDemo { return presentDemoSheet() }
        guard allowsTeslaSignIn, !isSigningIn, !isSigningOut else { return }
        isSigningIn = true
        signInMessage = nil
        defer { isSigningIn = false }
        siteRequestCount += 1
        defer { siteRequestCount -= 1 }
        let generation = claimSiteInstall()
        do {
            try await completeSignIn(generation: generation)
        } catch {
            guard generation == siteInstallGeneration else { return }
            await handleSignInFailure(error)
        }
    }

    private func handleSignInFailure(_ error: any Error) async {
        switch error {
        case let error as PWUsageAPIError:
            if case .updateRequired(let requirement) = error {
                requireAppUpdate(requirement)
            } else if error == .signInRequired {
                await invalidateSession(message: "Sign-in expired. Try again.")
            } else if authService.isAuthenticated {
                screenState = .unavailable
                signInMessage =
                    "You’re signed in, but \(Brand.name) could not load your sites. "
                        + "Check your connection and try again."
            } else {
                screenState = .signedOut
                signInMessage = "Could not complete sign-in. Try again."
            }
        case let error as MobileAuthService.AuthError:
            screenState = .signedOut
            // The server has accounts on, but this launch could not see it: re-read so the account sign-in shows.
            if error == .accountSignInRequired { _ = await refreshGate() }
            signInMessage = error.signInMessage
        default:
            screenState = .signedOut
            signInMessage = "Could not connect to \(Brand.name). Try again."
        }
    }

    private func completeSignIn(generation: Int) async throws {
        try await legacySignIn()
        guard generation == siteInstallGeneration, !Task.isCancelled else { return }
        let availableSites = try await api.fetchSites()
        await installAuthorizedSites(availableSites, generation: generation)
        guard generation == siteInstallGeneration, !Task.isCancelled else { return }
        _ = await refreshGate()
    }
}
