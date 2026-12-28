package expo.modules.passkeys

import AuthenticationResponseJSON
import GetOptions
import PublicKeyCredentialCreationOptions
import PublicKeyCredentialRequestOptions
import RegistrationResponseJSON
import SignalCurrentUserDetailsOptions
import android.os.SystemClock
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.CredentialManager
import androidx.credentials.GetCredentialRequest
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.PrepareGetCredentialResponse
import androidx.credentials.SignalCurrentUserDetailsRequest
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.CreateCredentialInterruptedException
import androidx.credentials.exceptions.CreateCredentialProviderConfigurationException
import androidx.credentials.exceptions.CreateCredentialUnknownException
import androidx.credentials.exceptions.CreateCredentialUnsupportedException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.GetCredentialInterruptedException
import androidx.credentials.exceptions.GetCredentialProviderConfigurationException
import androidx.credentials.exceptions.GetCredentialUnknownException
import androidx.credentials.exceptions.GetCredentialUnsupportedException
import androidx.credentials.exceptions.NoCredentialException
import androidx.credentials.exceptions.publickeycredential.CreatePublicKeyCredentialDomException
import androidx.credentials.exceptions.publickeycredential.GetPublicKeyCredentialDomException
import androidx.credentials.exceptions.publickeycredential.SignalCredentialStateProviderConfigurationException
import com.google.gson.Gson
import expo.modules.kotlin.Promise
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch

// WebAuthn's default when a request names no timeout.
private const val DEFAULT_REQUEST_TIMEOUT_MS = 60_000L

private class PreparedGet(
    val requestJson: String,
    val handle: PrepareGetCredentialResponse.PendingGetCredentialHandle,
    // elapsedRealtime, so a clock change or deep sleep cannot make an old handle look fresh
    val preparedAtMs: Long,
    timeoutMs: Int?,
) {
    // A handle used past the request's timeout fails at once with "[15] Flow has timed out".
    // Using it only in the first half of the timeout keeps clear of that, and leaves the user
    // at least the other half in the sheet if Google's timer counts from the prepare.
    private val maxAgeMs = (timeoutMs?.toLong()?.takeIf { it > 0 } ?: DEFAULT_REQUEST_TIMEOUT_MS) / 2

    fun isFresh(nowMs: Long): Boolean = nowMs - preparedAtMs <= maxAgeMs
}

class ReactNativePasskeysModule : Module() {

    private val mainScope = CoroutineScope(Dispatchers.Default)

    @Volatile
    private var preparedGet: PreparedGet? = null

    // The platform's own exception behind the last failed create and the last failed get. The
    // rejection keeps its old message for callers that match on it; these keep the type and the
    // provider's text for the JS side to attach (NativeFailure in creation-details.ts).
    @Volatile
    private var lastCreateFailure: Map<String, Any?>? = null

    @Volatile
    private var lastGetFailure: Map<String, Any?>? = null

    override fun definition() = ModuleDefinition {
        Name("ReactNativePasskeys")

        Function("isSupported") {
            val minApiLevelPasskeys = 28
            val currentApiLevel = android.os.Build.VERSION.SDK_INT
            return@Function currentApiLevel >= minApiLevelPasskeys
        }

        Function("isAutoFillAvailable") {
            false
        }

        Function("lastCreateFailure") {
            lastCreateFailure
        }

        Function("lastGetFailure") {
            lastGetFailure
        }

        AsyncFunction("create") { request: PublicKeyCredentialCreationOptions, promise: Promise ->
            val credentialManager =
                CredentialManager.create(appContext.reactContext?.applicationContext!!)
            val json = Gson().toJson(request)
            val createPublicKeyCredentialRequest = CreatePublicKeyCredentialRequest(json)
            lastCreateFailure = null

            mainScope.launch {
                try {
                    val result = appContext.currentActivity?.let {
                        credentialManager.createCredential(it, createPublicKeyCredentialRequest)
                    }
                    val response =
                        result?.data?.getString("androidx.credentials.BUNDLE_KEY_REGISTRATION_RESPONSE_JSON")
                    val createCredentialResponse =
                        Gson().fromJson(response, RegistrationResponseJSON::class.java)
                    promise.resolve(createCredentialResponse)
                } catch (e: CreateCredentialException) {
                    lastCreateFailure = nativeFailure(e)
                    promise.reject("Passkey Create", getRegistrationException(e), e)
                }
            }
        }

        AsyncFunction("prepareGet") { request: PublicKeyCredentialRequestOptions, promise: Promise ->
            // prepareGetCredential needs Android 14; older versions get no head start
            if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                promise.resolve(false)
                return@AsyncFunction
            }
            val credentialManager =
                CredentialManager.create(appContext.reactContext?.applicationContext!!)
            val json = Gson().toJson(request)
            val getCredentialRequest =
                GetCredentialRequest(listOf(GetPublicKeyCredentialOption(json)))

            mainScope.launch {
                try {
                    val prepared = credentialManager.prepareGetCredential(getCredentialRequest)
                    preparedGet = prepared.pendingGetCredentialHandle?.let {
                        PreparedGet(json, it, SystemClock.elapsedRealtime(), request.timeout)
                    }
                    promise.resolve(preparedGet != null)
                } catch (e: Exception) {
                    // A failed prepare only costs the head start: get falls back to getCredential
                    preparedGet = null
                    promise.resolve(false)
                }
            }
        }

        // Credential Manager never blocks a new get on an unanswered one, so
        // there is nothing to free. Only iOS needs this.
        AsyncFunction("cancel") { promise: Promise ->
            promise.resolve(false)
        }

        AsyncFunction("get") { request: PublicKeyCredentialRequestOptions, _: GetOptions?, promise: Promise ->
            val credentialManager =
                CredentialManager.create(appContext.reactContext?.applicationContext!!)
            val json = Gson().toJson(request)
            val getCredentialRequest =
                GetCredentialRequest(listOf(GetPublicKeyCredentialOption(json)))
            // A handle is bound to the exact request it was prepared for, is spent by one get, and
            // one too old is dropped rather than handed to Google
            val prepared = preparedGet?.takeIf {
                it.requestJson == json && it.isFresh(SystemClock.elapsedRealtime())
            }
            preparedGet = null
            lastGetFailure = null

            mainScope.launch {
                try {
                    val result = appContext.currentActivity?.let {
                        if (prepared != null &&
                            android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.UPSIDE_DOWN_CAKE
                        ) {
                            credentialManager.getCredential(it, prepared.handle)
                        } else {
                            credentialManager.getCredential(it, getCredentialRequest)
                        }
                    }
                    val response =
                        result?.credential?.data?.getString("androidx.credentials.BUNDLE_KEY_AUTHENTICATION_RESPONSE_JSON")
                    val getCredentialResponse =
                        Gson().fromJson(response, AuthenticationResponseJSON::class.java)
                    promise.resolve(getCredentialResponse)
                } catch (e: GetCredentialException) {
                    lastGetFailure = nativeFailure(e)
                    promise.reject("Passkey Get", getAuthenticationException(e), e)
                }
            }
        }

        AsyncFunction("signalCurrentUserDetails") { request: SignalCurrentUserDetailsOptions, promise: Promise ->
            // Credential providers only take signals from Android 15
            val minApiLevelSignals = 35
            val currentApiLevel = android.os.Build.VERSION.SDK_INT

            if (currentApiLevel < minApiLevelSignals) {
                promise.resolve(false)
            } else {
                val credentialManager =
                    CredentialManager.create(appContext.reactContext?.applicationContext!!)
                val json = Gson().toJson(request)

                mainScope.launch {
                    try {
                        credentialManager.signalCredentialState(SignalCurrentUserDetailsRequest(json))
                        promise.resolve(true)
                    } catch (e: SignalCredentialStateProviderConfigurationException) {
                        // Nothing on the device takes signals, which is the same as no support
                        promise.resolve(false)
                    } catch (e: Exception) {
                        // Nothing handles this coroutine's exceptions, so one left uncaught ends the app
                        promise.reject("Passkey Signal", e.message ?: e.toString(), e)
                    }
                }
            }
        }
    }

    private fun nativeFailure(e: CreateCredentialException): Map<String, Any?> =
        mapOf(
            "platform" to "android",
            "cancelled" to (e is CreateCredentialCancellationException),
            "type" to e.type,
            "className" to e.javaClass.name,
            "message" to e.errorMessage?.toString(),
            "domError" to (e as? CreatePublicKeyCredentialDomException)?.domError?.type,
        )

    private fun nativeFailure(e: GetCredentialException): Map<String, Any?> =
        mapOf(
            "platform" to "android",
            "cancelled" to (e is GetCredentialCancellationException),
            "type" to e.type,
            "className" to e.javaClass.name,
            "message" to e.errorMessage?.toString(),
            "domError" to (e as? GetPublicKeyCredentialDomException)?.domError?.type,
        )

    private fun getRegistrationException(e: CreateCredentialException) =
        when (e) {
            is CreatePublicKeyCredentialDomException -> {
                val errorType = e.domError.javaClass.simpleName
                val errorMessage = e.message ?: "Unknown error"
                "DomError: $errorType - $errorMessage"
            }

            is CreateCredentialCancellationException -> {
                "UserCancelled"
            }

            is CreateCredentialInterruptedException -> {
                "Interrupted"
            }

            is CreateCredentialProviderConfigurationException -> {
                "NotConfigured"
            }

            is CreateCredentialUnknownException -> {
                "UnknownError"
            }

            is CreateCredentialUnsupportedException -> {
                "NotSupported"
            }

            else -> e.toString()
        }

    private fun getAuthenticationException(e: GetCredentialException) =
        when (e) {
            is GetPublicKeyCredentialDomException -> {
                val errorType = e.domError.javaClass.simpleName
                val errorMessage = e.message ?: "Unknown error"
                "DomError: $errorType - $errorMessage"
            }

            is GetCredentialCancellationException -> {
                "UserCancelled"
            }

            is GetCredentialInterruptedException -> {
                "Interrupted"
            }

            is GetCredentialProviderConfigurationException -> {
                "NotConfigured"
            }

            is GetCredentialUnknownException -> {
                "UnknownError"
            }

            is GetCredentialUnsupportedException -> {
                "NotSupported"
            }

            is NoCredentialException -> {
                "NoCredentials"
            }

            else -> {
                e.toString()
            }
        }

}
