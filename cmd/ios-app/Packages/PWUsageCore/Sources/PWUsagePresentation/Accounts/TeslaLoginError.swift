enum TeslaLoginError: Error, Equatable {
    case alreadyInProgress
    case invalidCallback
    case stateMismatch
    case noSites
    case serverRejectedLogin
    case cancelled
    case webAuthenticationFailed
    case sessionCouldNotStart
    case forecastCleanupFailed
    /// The ticket or the account's session is no longer usable; try again.
    case connectUnavailable
    case connectRefused(ConnectRefusal)
    /// A plain Tesla sign-in reached an account that signs in with its email or a passkey.
    case accountSignInRequired
    var signInMessage: String? {
        switch self {
        case .cancelled: nil
        case .connectUnavailable: "Something changed while connecting. Try again."
        case .accountSignInRequired: "This account signs in with its email or a passkey."
        case let .connectRefused(refusal): refusal.message
        case .noSites:
            "Tesla sign-in worked, but this account has no Powerwall access. "
                + "If someone removed your access in Tesla, ask them to add you again."
        default: "Could not complete sign-in. Try again."
        }
    }
}
