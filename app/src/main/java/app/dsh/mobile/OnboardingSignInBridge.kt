package app.dsh.mobile

import app.dsh.mobile.engine.DeepSeekSignIn

/** What the onboarding wait page may say about the DeepSeek account. */
internal enum class OnboardingSignInStatus { ACCOUNT, API_KEY, CONNECTED, SIGNED_OUT, IN_PROGRESS, UNKNOWN }

/**
 * The single place onboarding reads the sign-in state.
 *
 * Backed by backend contract v1 (`后端接口需求.md`):
 * `DeepSeekSignIn.state(webUrl)` — read-only, no side effects, 3 s cap,
 * never throws. Until the engine ships it, this file is the only one that
 * needs a stub (return [OnboardingSignInStatus.UNKNOWN]); the page then says
 * "暂时无法确认登录状态" instead of inventing a result.
 */
internal object OnboardingSignInBridge {
    suspend fun read(webUrl: String): OnboardingSignInStatus =
        when (val state = DeepSeekSignIn.state(webUrl)) {
            is DeepSeekSignIn.State.CredentialStored -> when (state.kind) {
                DeepSeekSignIn.CredentialKind.ACCOUNT -> OnboardingSignInStatus.ACCOUNT
                DeepSeekSignIn.CredentialKind.API_KEY -> OnboardingSignInStatus.API_KEY
                DeepSeekSignIn.CredentialKind.UNKNOWN -> OnboardingSignInStatus.CONNECTED
            }
            DeepSeekSignIn.State.SignedOut -> OnboardingSignInStatus.SIGNED_OUT
            is DeepSeekSignIn.State.InProgress -> OnboardingSignInStatus.IN_PROGRESS
            is DeepSeekSignIn.State.Unknown -> OnboardingSignInStatus.UNKNOWN
        }
}
