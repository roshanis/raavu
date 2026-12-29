package local.example.raavu.backup

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import local.example.raavu.engine.TodayTestOverrides
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicReference

/**
 * Distinct outcomes of asking Android's screen-lock prompt so the UI never confuses a user
 * cancellation with a system/permission error where the prompt could not be shown.
 */
enum class LockConfirmOutcome(val wireCode: Int) {
    CANCELLED(0),
    CONFIRMED(1),
    UNAVAILABLE(2);

    companion object {
        fun fromWireCode(code: Int): LockConfirmOutcome = when (code) {
            1 -> CONFIRMED
            2 -> UNAVAILABLE
            else -> CANCELLED
        }
    }
}

/**
 * Native Android platform screen-lock confirmation (`android.hardware.biometrics.BiometricPrompt`,
 * API 31+, zero external library) used before restoring a backup or deleting all data.
 *
 * Requires the normal permission `android.permission.USE_BIOMETRIC` in `AndroidManifest.xml`.
 * When the phone has no screen lock set (`!KeyguardManager.isDeviceSecure`), the confirmation
 * dialog states that plainly and this helper allows the confirmed action to proceed (matching
 * iOS `OwnerAnswer.noPasscode.allowsAction`).
 */
object DeviceLockPrompt {
    fun isDeviceSecure(context: Context): Boolean {
        TodayTestOverrides.deviceSecureOverride?.let { return it }
        val km = context.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
        return km?.isDeviceSecure == true
    }

    /**
     * Classifies a `BiometricPrompt.AuthenticationCallback.onAuthenticationError` code into
     * [LockConfirmOutcome.CANCELLED] (user dismissed or cancelled the prompt) versus
     * [LockConfirmOutcome.UNAVAILABLE] (Android could not show or complete the prompt).
     */
    internal fun classifyErrorCode(errorCode: Int): LockConfirmOutcome = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED -> LockConfirmOutcome.CANCELLED
        else -> LockConfirmOutcome.UNAVAILABLE
    }

    /**
     * Prompts the user with Android's native screen-lock sheet (biometrics or PIN/pattern/password).
     * MUST be called from a background thread (never blocks the Android Main thread).
     */
    fun confirmBlocking(
        activityProvider: () -> Activity?,
        context: Context,
        title: String,
        subtitle: String
    ): LockConfirmOutcome {
        TodayTestOverrides.deviceLockOutcomeOverride?.let { override ->
            return LockConfirmOutcome.fromWireCode(override.invoke(title, subtitle))
        }
        TodayTestOverrides.deviceLockPromptOverride?.let { override ->
            return if (override.invoke(title, subtitle)) {
                LockConfirmOutcome.CONFIRMED
            } else {
                LockConfirmOutcome.CANCELLED
            }
        }
        if (!isDeviceSecure(context)) {
            return LockConfirmOutcome.CONFIRMED
        }
        val activity = activityProvider() ?: return LockConfirmOutcome.UNAVAILABLE
        if (activity.isFinishing || activity.isDestroyed) return LockConfirmOutcome.UNAVAILABLE

        val latch = CountDownLatch(1)
        val outcome = AtomicReference(LockConfirmOutcome.UNAVAILABLE)

        Handler(Looper.getMainLooper()).post {
            if (activity.isFinishing || activity.isDestroyed) {
                outcome.set(LockConfirmOutcome.UNAVAILABLE)
                latch.countDown()
                return@post
            }
            try {
                val prompt = BiometricPrompt.Builder(activity)
                    .setTitle(title)
                    .setSubtitle(subtitle)
                    .setAllowedAuthenticators(
                        BiometricManager.Authenticators.BIOMETRIC_STRONG or
                            BiometricManager.Authenticators.BIOMETRIC_WEAK or
                            BiometricManager.Authenticators.DEVICE_CREDENTIAL
                    )
                    .build()
                val cancellation = CancellationSignal()
                prompt.authenticate(
                    cancellation,
                    activity.mainExecutor,
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                            outcome.set(LockConfirmOutcome.CONFIRMED)
                            latch.countDown()
                        }

                        override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                            outcome.set(classifyErrorCode(errorCode))
                            latch.countDown()
                        }

                        override fun onAuthenticationFailed() {
                            // BiometricPrompt stays open for retry until user succeeds or cancels.
                        }
                    }
                )
            } catch (_: Throwable) {
                outcome.set(LockConfirmOutcome.UNAVAILABLE)
                latch.countDown()
            }
        }

        return try {
            latch.await()
            outcome.get()
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            LockConfirmOutcome.CANCELLED
        }
    }
}
