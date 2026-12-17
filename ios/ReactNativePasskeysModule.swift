import AuthenticationServices
import ExpoModulesCore
import LocalAuthentication

struct PasskeyContext {
    let passkeyDelegate: PasskeyDelegate
    let promise: Promise
    var isCreate = false
}

final public class ReactNativePasskeysModule: Module, PasskeyResultHandler {
    private var passkeyContext: PasskeyContext?
    // The platform's own error behind the last failed create and the last failed get. The
    // rejection keeps the library's exception for its code; these keep what that mapping drops
    // (domain, the provider's text, the underlying errors) for the JS side to attach.
    private var lastCreateFailure: [String: Any]?
    private var lastGetFailure: [String: Any]?

    public func definition() -> ModuleDefinition {
        Name("ReactNativePasskeys")

        Function("isSupported") { () -> Bool in
            if #available(iOS 15.0, *) {
                return true
            } else {
                return false
            }
        }

        Function("isAutoFillAvailable") { () -> Bool in
            return false
        }

        Function("lastCreateFailure") { () -> [String: Any]? in
            return lastCreateFailure
        }

        Function("lastGetFailure") { () -> [String: Any]? in
            return lastGetFailure
        }

        // Only Android can prepare a get ahead of the tap
        AsyncFunction("prepareGet") { (_: PublicKeyCredentialRequestOptions) -> Bool in
            return false
        }

        AsyncFunction("get") {
            (request: PublicKeyCredentialRequestOptions, options: GetOptions?, promise: Promise) throws in
            lastGetFailure = nil
            do {
                // - all the throws are already in the helper `isAvailable` so we don't need to do anything
                // ? this seems like a code smell ... what is the best way to do this
                let _ = try isAvailable()
            } catch let error {
                throw error
            }
            let passkeyDelegate = PasskeyDelegate(handler: self)
            passkeyContext = PasskeyContext(passkeyDelegate: passkeyDelegate, promise: promise)

            guard let challengeData: Data = Data(base64URLEncoded: request.challenge) else {
                throw InvalidChallengeException()
            }

            let platformKeyAssertionRequest = try preparePlatformAssertionRequest(
                challenge: challengeData, request: request)
            var authorizationRequests: [ASAuthorizationRequest] = [platformKeyAssertionRequest]

            // Asking for a security key as well makes iOS open a chooser sheet instead of going
            // straight to Face ID, so only ask when the caller wants one or a listed credential is
            // known to be a security key
            if options?.securityKey == true || listsSecurityKey(request.allowCredentials) {
                authorizationRequests.append(
                    prepareCrossPlatformAssertionRequest(challenge: challengeData, request: request))
            }

            let authController = ASAuthorizationController(
                authorizationRequests: authorizationRequests)

            passkeyDelegate.performAuthForController(controller: authController)
        }.runOnQueue(.main)

        AsyncFunction("create") {
            (request: PublicKeyCredentialCreationOptions, promise: Promise) throws in
            lastCreateFailure = nil
            do {
                // - all the throws are already in the helper `isAvailable` so we don't need to do anything
                // ? this seems like a code smell ... what is the best way to do this
                let _ = try isAvailable()
            } catch let error {
                throw error
            }

            let passkeyDelegate = PasskeyDelegate(handler: self)
            let context = PasskeyContext(
                passkeyDelegate: passkeyDelegate, promise: promise, isCreate: true)

            guard let challengeData: Data = Data(base64URLEncoded: request.challenge) else {
                throw InvalidChallengeException()
            }

            guard let userId: Data = Data(base64URLEncoded: request.user.id) else {
                throw InvalidUserIdException()
            }

            var crossPlatformKeyRegistrationRequest:
                ASAuthorizationSecurityKeyPublicKeyCredentialRegistrationRequest?
            var platformKeyRegistrationRequest:
                ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest?

            if request.authenticatorSelection?.authenticatorAttachment
                == AuthenticatorAttachment.crossPlatform
            {
                crossPlatformKeyRegistrationRequest = prepareCrossPlatformRegistrationRequest(
                    challenge: challengeData,
                    userId: userId,
                    request: request)
            } else {
                platformKeyRegistrationRequest = try preparePlatformRegistrationRequest(
                    challenge: challengeData,
                    userId: userId,
                    request: request)
            }

            let authController: ASAuthorizationController

            if platformKeyRegistrationRequest != nil {
                authController = ASAuthorizationController(authorizationRequests: [
                    platformKeyRegistrationRequest!
                ])
            } else {
                authController = ASAuthorizationController(authorizationRequests: [
                    crossPlatformKeyRegistrationRequest!
                ])
            }

            passkeyContext = context

            context.passkeyDelegate.performAuthForController(controller: authController)
        }.runOnQueue(.main)

        AsyncFunction("signalCurrentUserDetails") {
            (request: SignalCurrentUserDetailsOptions) async throws -> Bool in
            guard let userHandle: Data = Data(base64URLEncoded: request.userId) else {
                throw InvalidUserIdException()
            }

            // ASCredentialUpdater comes with the iOS 26 SDK, which only Swift 6.2 and up can build
            #if compiler(>=6.2)
                if #available(iOS 26.0, *) {
                    try await ASCredentialUpdater().reportPublicKeyCredentialUpdate(
                        relyingPartyIdentifier: request.rpId,
                        userHandle: userHandle,
                        newName: request.name)
                    return true
                }
            #endif

            return false
        }
        // Drops a ceremony iOS started but never answered (sheet cancelled by
        // backgrounding, or a delegate that never fired): the stale slot would
        // otherwise reject every get and create with
        // PendingPasskeyRequestException until the process restarts. A
        // still-visible sheet is left alone; its late callbacks find no
        // context and are dropped.
        AsyncFunction("cancel") { () -> Bool in
            guard let stale = passkeyContext else {
                return false
            }
            passkeyContext = nil
            keepFailure(
                [
                    "platform": "ios", "cancelled": true, "domain": "ReactNativePasskeys",
                    "code": 0, "message": "Pending passkey request cancelled", "underlying": [],
                ], isCreate: stale.isCreate)
            stale.promise.reject(UserCancelledException(
                name: "UserCancelledException",
                description: "Pending passkey request cancelled"))
            return true
        }.runOnQueue(.main)

    }

    private func isAvailable() throws -> Bool {
        if #unavailable(iOS 15.0) {
            throw NotSupportedException()
        }

        if passkeyContext != nil {
            throw PendingPasskeyRequestException()
        }

        if LAContext().biometricType == .none {
            throw BiometricException()
        }

        return true
    }

    private func keepFailure(_ failure: [String: Any], isCreate: Bool) {
        if isCreate {
            lastCreateFailure = failure
        } else {
            lastGetFailure = failure
        }
    }

    internal func onSuccess(_ data: PublicKeyCredentialJSON) {
        guard let promise = passkeyContext?.promise else {
            log.error("Passkey context has been lost")
            return
        }
        passkeyContext = nil

        if let registrationResult: RegistrationResponseJSON = data.get() {
            promise.resolve(registrationResult)
            return
        }

        if let assertionResult: AuthenticationResponseJSON = data.get() {
            promise.resolve(assertionResult)
            return
        }
    }

    internal func onFailure(_ error: Error) {
        guard let context = passkeyContext else {
            log.error("Passkey context has been lost")
            return
        }
        let promise = context.promise
        passkeyContext = nil
        keepFailure(nativeFailure(error), isCreate: context.isCreate)
        promise.reject(
            handleASAuthorizationError(
                errorCode: (error as NSError).code,
                localizedDescription: error.localizedDescription))
    }

}

private func prepareCrossPlatformRegistrationRequest(
    challenge: Data,
    userId: Data,
    request: PublicKeyCredentialCreationOptions
) -> ASAuthorizationSecurityKeyPublicKeyCredentialRegistrationRequest {

    let crossPlatformCredentialProvider = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(
        relyingPartyIdentifier: request.rp.id!)

    let crossPlatformRegistrationRequest =
        crossPlatformCredentialProvider.createCredentialRegistrationRequest(
            challenge: challenge,
            displayName: request.user.displayName,
            name: request.user.name,
            userID: userId)

    // Set request options to the Security Key provider
    crossPlatformRegistrationRequest.credentialParameters = request.pubKeyCredParams.map({
        $0.appleise()
    })

    if let residentCredPref = request.authenticatorSelection?.residentKey {
        crossPlatformRegistrationRequest.residentKeyPreference = residentCredPref.appleise()
    }

    if let userVerificationPref = request.authenticatorSelection?.userVerification {
        crossPlatformRegistrationRequest.userVerificationPreference =
            userVerificationPref.appleise()
    }

    if let rpAttestationPref = request.attestation {
        crossPlatformRegistrationRequest.attestationPreference = rpAttestationPref.appleise()
    }

    if let excludedCredentials = request.excludeCredentials {
        if !excludedCredentials.isEmpty {
            if #available(iOS 17.4, *) {
                crossPlatformRegistrationRequest.excludedCredentials = excludedCredentials.map({
                    $0.getCrossPlatformDescriptor()
                })
            }
        }
    }

    return crossPlatformRegistrationRequest

}

private func preparePlatformRegistrationRequest(
    challenge: Data,
    userId: Data,
    request: PublicKeyCredentialCreationOptions
) throws -> ASAuthorizationPlatformPublicKeyCredentialRegistrationRequest {
    let platformKeyCredentialProvider = ASAuthorizationPlatformPublicKeyCredentialProvider(
        relyingPartyIdentifier: request.rp.id!)

    let platformKeyRegistrationRequest =
        platformKeyCredentialProvider.createCredentialRegistrationRequest(
            challenge: challenge,
            name: request.user.name,
            userID: userId)

    //    if let residentCredPref = request.authenticatorSelection?.residentKey {
    //        platformKeyRegistrationRequest.residentKeyPreference = residentCredPref.appleise()
    //    }

    // TODO: integrate this
    // platformKeyRegistrationRequest.shouldShowHybridTransport

    if #available(iOS 17, *) {
        switch request.extensions?.largeBlob?.support {
        case .preferred:
            platformKeyRegistrationRequest.largeBlob =
                ASAuthorizationPublicKeyCredentialLargeBlobRegistrationInput.supportPreferred
        case .required:
            platformKeyRegistrationRequest.largeBlob =
                ASAuthorizationPublicKeyCredentialLargeBlobRegistrationInput.supportRequired
        case .none:
            break
        }
    }

    if #available(iOS 18, *) {
        if let prf = request.extensions?.prf {
            platformKeyRegistrationRequest.prf =
                try prf.eval.map { eval in
                    guard let first = Data(base64URLEncoded: eval.first) else {
                        throw InvalidPRFInputException(
                            name: "InvalidFirstPRFInput",
                            description: "Incorrect base64url encoding")
                    }

                    let second = try eval.second.map {
                        guard let data = Data(base64URLEncoded: $0) else {
                            throw InvalidPRFInputException(
                                name: "InvalidSecondPRFInput",
                                description: "Incorrect base64url encoding")
                        }

                        return data
                    }

                    return .inputValues(
                        ASAuthorizationPublicKeyCredentialPRFRegistrationInput.InputValues(
                            saltInput1: first, saltInput2: second))
                } ?? .checkForSupport
        }
    }

    if let userVerificationPref = request.authenticatorSelection?.userVerification {
        platformKeyRegistrationRequest.userVerificationPreference = userVerificationPref.appleise()
    }

    if let rpAttestationPref = request.attestation {
        platformKeyRegistrationRequest.attestationPreference = rpAttestationPref.appleise()
    }

    if let excludedCredentials = request.excludeCredentials {
        if !excludedCredentials.isEmpty {
            if #available(iOS 17.4, *) {
                platformKeyRegistrationRequest.excludedCredentials = excludedCredentials.map({
                    $0.getPlatformDescriptor()
                })
            }
        }
    }

    return platformKeyRegistrationRequest
}

private func listsSecurityKey(_ allowCredentials: [PublicKeyCredentialDescriptor]?) -> Bool {
    return allowCredentials?.contains(where: { descriptor in
        descriptor.transports?.contains(where: { $0.appleise() != nil }) == true
    }) == true
}

private func prepareCrossPlatformAssertionRequest(
    challenge: Data,
    request: PublicKeyCredentialRequestOptions
) -> ASAuthorizationSecurityKeyPublicKeyCredentialAssertionRequest {

    let crossPlatformCredentialProvider = ASAuthorizationSecurityKeyPublicKeyCredentialProvider(
        relyingPartyIdentifier: request.rpId)

    let crossPlatformAssertionRequest:
        ASAuthorizationSecurityKeyPublicKeyCredentialAssertionRequest =
            crossPlatformCredentialProvider.createCredentialAssertionRequest(challenge: challenge)

    if let userVerificationPref = request.userVerification {
        crossPlatformAssertionRequest.userVerificationPreference = userVerificationPref.appleise()
    }

    if let allowCredentials = request.allowCredentials {
        if !allowCredentials.isEmpty {
            crossPlatformAssertionRequest.allowedCredentials = allowCredentials.map({
                $0.getCrossPlatformDescriptor()
            })
        }
    }

    return crossPlatformAssertionRequest
}

private func preparePlatformAssertionRequest(
    challenge: Data, request: PublicKeyCredentialRequestOptions
) throws -> ASAuthorizationPlatformPublicKeyCredentialAssertionRequest {

    let platformKeyCredentialProvider = ASAuthorizationPlatformPublicKeyCredentialProvider(
        relyingPartyIdentifier: request.rpId)

    let platformKeyAssertionRequest: ASAuthorizationPlatformPublicKeyCredentialAssertionRequest =
        platformKeyCredentialProvider.createCredentialAssertionRequest(challenge: challenge)

    if #available(iOS 17, *) {
        if request.extensions?.largeBlob?.read == true {
            platformKeyAssertionRequest.largeBlob =
                ASAuthorizationPublicKeyCredentialLargeBlobAssertionInput.read
        } else if let blob = request.extensions?.largeBlob?.write {
            guard let blobData = Data(base64URLEncoded: blob) else {
                throw InvalidLargeBlobWriteInputException(
                    name: "InvalidLargeBlobWriteInput", description: "Incorrect base64url encoding")
            }
            platformKeyAssertionRequest.largeBlob =
                ASAuthorizationPublicKeyCredentialLargeBlobAssertionInput.write(blobData)
        }
    }

    if #available(iOS 18, *) {
        if let prfInputs = request.extensions?.prf {
            /// Helper function to decode PRF values
            func decodePRFValues(
                _ values: AuthenticationExtensionsPRFValues,
                credentialId: String?
            ) throws -> ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues {
                guard let first = Data(base64URLEncoded: values.first) else {
                    throw InvalidPRFInputException(
                        name: "InvalidFirstPRFInput",
                        description: credentialId.map {
                            "Incorrect base64url encoding for credential \($0)"
                        } ?? "Incorrect base64url encoding")
                }

                let second = try values.second.map {
                    guard let data = Data(base64URLEncoded: $0) else {
                        throw InvalidPRFInputException(
                            name: "InvalidSecondPRFInput",
                            description: credentialId.map {
                                "Incorrect base64url encoding for credential \($0)"
                            } ?? "Incorrect base64url encoding")
                    }
                    return data
                }

                return ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues(
                    saltInput1: first,
                    saltInput2: second
                )
            }

            // Handle evalByCredential first (per WebAuthn spec: evalByCredential takes precedence, eval is fallback)
            if let evalByCredential = prfInputs.evalByCredential, !evalByCredential.isEmpty {
                // Validate that allowCredentials is specified per WebAuthn spec
                guard let allowCredentials = request.allowCredentials, !allowCredentials.isEmpty
                else {
                    throw InvalidPRFInputException(
                        name: "NotSupportedError",
                        description: "evalByCredential requires allowCredentials to be specified")
                }

                var perCredentialInputs:
                    [Data: ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues] = [:]

                // Process each credential in allowCredentials
                for descriptor in allowCredentials {
                    guard let credentialIdData = Data(base64URLEncoded: descriptor.id) else {
                        throw InvalidPRFInputException(
                            name: "SyntaxError",
                            description: "Credential ID is not valid base64url")
                    }

                    // Check if there's a specific entry in evalByCredential for this credential
                    // If not, use eval as fallback (per WebAuthn spec)
                    guard let values = evalByCredential[descriptor.id] ?? prfInputs.eval else {
                        throw InvalidPRFInputException(
                            name: "MissingPRFInput",
                            description: "No PRF input provided for credential \(descriptor.id)")
                    }

                    perCredentialInputs[credentialIdData] = try decodePRFValues(
                        values, credentialId: descriptor.id)
                }

                platformKeyAssertionRequest.prf = .perCredentialInputValues(perCredentialInputs)
            }
            // Handle eval only (single input for selected credential)
            else if let eval = prfInputs.eval {
                platformKeyAssertionRequest.prf = .inputValues(
                    try decodePRFValues(eval, credentialId: nil))
            }
        }
    }

    // TODO: integrate this
    // platformKeyAssertionRequest.shouldShowHybridTransport

    if let userVerificationPref = request.userVerification {
        platformKeyAssertionRequest.userVerificationPreference = userVerificationPref.appleise()
    }

    if let allowCredentials = request.allowCredentials {
        if !allowCredentials.isEmpty {
            platformKeyAssertionRequest.allowedCredentials = allowCredentials.map({
                $0.getPlatformDescriptor()
            })
        }
    }

    return platformKeyAssertionRequest
}

private func nativeErrorLink(_ error: NSError) -> [String: Any] {
    var link: [String: Any] = [
        "domain": error.domain, "code": error.code, "message": error.localizedDescription,
    ]
    if let failureReason = error.localizedFailureReason {
        link["failureReason"] = failureReason
    }
    return link
}

// The platform's error as JS reads it (NativeFailure in creation-details.ts).
func nativeFailure(_ error: Error) -> [String: Any] {
    let outer = error as NSError
    var underlying: [NSError] = []
    var next = outer.userInfo[NSUnderlyingErrorKey] as? NSError
    // Bounded, since nothing stops an error from listing itself
    while let link = next, underlying.count < 4 {
        underlying.append(link)
        next = link.userInfo[NSUnderlyingErrorKey] as? NSError
    }

    var failure = nativeErrorLink(outer)
    failure["platform"] = "ios"
    failure["cancelled"] = isUserCancel(outer, underlying: underlying)
    failure["underlying"] = underlying.map(nativeErrorLink)
    return failure
}

// Apple's cancel is also what a provider's failure can surface as, so it counts as the user's
// only when nothing else sits underneath it, or only a provider's own userCanceled does.
private func isUserCancel(_ error: NSError, underlying: [NSError]) -> Bool {
    guard error.domain == ASAuthorizationErrorDomain,
        error.code == ASAuthorizationError.Code.canceled.rawValue
    else {
        return false
    }
    return underlying.allSatisfy {
        $0.domain == ASExtensionErrorDomain && $0.code == ASExtensionError.Code.userCanceled.rawValue
    }
}

func handleASAuthorizationError(errorCode: Int, localizedDescription: String = "") -> Exception {
    switch errorCode {
    case 1001:
        return UserCancelledException(
            name: "UserCancelledException", description: localizedDescription)
    case 1004:
        return PasskeyRequestFailedException(
            name: "PasskeyRequestFailedException", description: localizedDescription)
    case 4004:
        return NotConfiguredException(
            name: "NotConfiguredException", description: localizedDescription)
    default:
        return UnknownException(name: "UnknownException", description: localizedDescription)
    }
}

extension LAContext {
    enum BiometricType: String {
        case none
        case touchID
        case faceID
        case opticID
    }

    var biometricType: BiometricType {
        var error: NSError?

        guard self.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            // Capture these recoverable error thru Crashlytics
            return .none
        }

        if #available(iOS 11.0, *) {
            switch self.biometryType {
            case .none:
                return .none
            case .touchID:
                return .touchID
            case .faceID:
                return .faceID
            case .opticID:
                return .opticID
            @unknown default:
                return .none
            }
        } else {
            return self.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
                ? .touchID : .none
        }
    }
}
