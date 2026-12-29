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
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Native Android platform screen-lock confirmation (`android.hardware.biometrics.BiometricPrompt`,
 * API 31+, zero external library) used before restoring a backup or deleting all data.
 *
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
     * Prompts the user with Android's native screen-lock sheet (biometrics or PIN/pattern/password).
     * MUST be called from a background thread (never blocks the Android Main thread).
     */
    fun confirmBlocking(
        activityProvider: () -> Activity?,
        context: Context,
        title: String,
        subtitle: String
    ): Boolean {
        TodayTestOverrides.deviceLockPromptOverride?.let { override ->
            return override.invoke(title, subtitle)
        }
        if (!isDeviceSecure(context)) {
            return true
        }
        val activity = activityProvider() ?: return false
        if (activity.isFinishing || activity.isDestroyed) return false

        val latch = CountDownLatch(1)
        val confirmed = AtomicBoolean(false)

        Handler(Looper.getMainLooper()).post {
            if (activity.isFinishing || activity.isDestroyed) {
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
                            confirmed.set(true)
                            latch.countDown()
                        }

                        override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                            confirmed.set(false)
                            latch.countDown()
                        }

                        override fun onAuthenticationFailed() {
                            // BiometricPrompt stays open for retry until user succeeds or cancels.
                        }
                    }
                )
            } catch (_: Throwable) {
                confirmed.set(false)
                latch.countDown()
            }
        }

        return try {
            latch.await()
            confirmed.get()
        } catch (_: InterruptedException) {
            false
        }
    }
}
