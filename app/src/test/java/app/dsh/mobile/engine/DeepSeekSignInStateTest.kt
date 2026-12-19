package app.dsh.mobile.engine

import kotlinx.coroutines.delay
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI

class DeepSeekSignInStateTest {

    private val url = "http://127.0.0.1:3080/?token=launch-secret"
    private fun baseState() = JSONObject().put("links", JSONObject())

    @Test fun standaloneBrowserOnlyAcceptsTheOfficialAuthorizationPage() {
        val target = "https://platform.deepseek.com/dsh/authorize"
        assertTrue(StandaloneSignIn.validDestination("$target?demo=1"))
        for (url in listOf(
            "$target#fragment", "$target?%74oken=private", "$target/extra",
            "https://platform.deepseek.com.example.org/dsh/authorize",
            "https://user@platform.deepseek.com/dsh/authorize", "not a URI",
        )) assertTrue(!StandaloneSignIn.validDestination(url))
    }

    @Test fun emptyUrlDoesNotTouchTransport() = runBlocking {
        var calls = 0
        val result = DeepSeekSignIn.stateWithTransport(webUrl = "", transport = fake {
            calls++
        })
        assertEquals(DeepSeekSignIn.State.Unknown(DeepSeekSignIn.UnknownReason.ENGINE_NOT_READY), result)
        assertEquals(0, calls)
    }

    @Test fun signedOutWithoutAttemptIsSignedOut() {
        val result = DeepSeekSignIn.mapState(
            baseState().put("status", "signed-out").put("attempt", JSONObject.NULL),
        )
        assertEquals(DeepSeekSignIn.State.SignedOut, result)
    }

    @Test fun signedOutWithAttemptIsInProgress() {
        val result = DeepSeekSignIn.mapState(
            baseState().put("status", "signed-out")
                .put("attempt", JSONObject().put("id", "a1")),
        )
        assertEquals(DeepSeekSignIn.State.InProgress("a1"), result)
    }

    @Test fun finishedAttemptsAreNotPending() {
        for (phase in listOf("failed", "cancelled", "expired")) {
            val raw = baseState().put("status", "signed-out").put("attempt",
                JSONObject().put("id", "old").put("phase", phase))
            assertEquals(DeepSeekSignIn.State.SignedOut, DeepSeekSignIn.mapState(raw))
        }
    }

    @Test fun officialKeyIsCheckedIndependentlyOfTheAccount() = runBlocking {
        val transport = object : DeepSeekSignIn.StateTransport {
            override suspend fun exchange(base: URI, token: String, timeoutMs: Int) = "cookie"
            override suspend fun getState(base: URI, cookie: String, timeoutMs: Int) =
                baseState().put("status", "signed-out")
            override suspend fun hasOfficialKey(base: URI, cookie: String, timeoutMs: Int) = true
        }
        assertEquals(DeepSeekSignIn.State.CredentialStored(DeepSeekSignIn.CredentialKind.API_KEY),
            DeepSeekSignIn.stateWithTransport(url, transport))
    }

    @Test fun credentialSourceMappingIsConservative() {
        assertEquals(
            DeepSeekSignIn.State.CredentialStored(DeepSeekSignIn.CredentialKind.ACCOUNT),
            DeepSeekSignIn.mapState(baseState().put("status", "credential-stored")
                .put("credentialSource", "browser")),
        )
        assertEquals(
            DeepSeekSignIn.State.CredentialStored(DeepSeekSignIn.CredentialKind.API_KEY),
            DeepSeekSignIn.mapState(baseState().put("status", "credential-stored")
                .put("credentialKind", "api-key")),
        )
        assertEquals(
            DeepSeekSignIn.State.CredentialStored(DeepSeekSignIn.CredentialKind.UNKNOWN),
            DeepSeekSignIn.mapState(baseState().put("status", "credential-stored")),
        )
    }

    @Test fun malformedStatusIsProtocolUnknown() = runBlocking {
        val result = DeepSeekSignIn.stateWithTransport(url, object : DeepSeekSignIn.StateTransport {
            override suspend fun exchange(base: URI, token: String, timeoutMs: Int) = "cookie"
            override suspend fun getState(base: URI, cookie: String, timeoutMs: Int) =
                baseState().put("status", "unexpected")
        })
        assertEquals(
            DeepSeekSignIn.State.Unknown(DeepSeekSignIn.UnknownReason.PROTOCOL),
            result,
        )
    }

    @Test fun slowReadMapsToTimeout() = runBlocking {
        val result = DeepSeekSignIn.stateWithTransport(url, object : DeepSeekSignIn.StateTransport {
            override suspend fun exchange(base: URI, token: String, timeoutMs: Int) = "cookie"
            override suspend fun getState(base: URI, cookie: String, timeoutMs: Int): JSONObject {
                delay(3_500)
                return baseState().put("status", "signed-out")
            }
        })
        assertEquals(
            DeepSeekSignIn.State.Unknown(DeepSeekSignIn.UnknownReason.TIMEOUT),
            result,
        )
    }

    @Test fun cancellationIsNotConvertedToUnknown() = runBlocking {
        val job = launch {
            DeepSeekSignIn.stateWithTransport(url, object : DeepSeekSignIn.StateTransport {
                override suspend fun exchange(base: URI, token: String, timeoutMs: Int): String {
                    delay(Long.MAX_VALUE)
                    return "cookie"
                }
                override suspend fun getState(base: URI, cookie: String, timeoutMs: Int) =
                    baseState().put("status", "signed-out")
            })
        }
        delay(20)
        job.cancelAndJoin()
        assertTrue(job.isCancelled)
    }

    private fun fake(onExchange: () -> Unit): DeepSeekSignIn.StateTransport =
        object : DeepSeekSignIn.StateTransport {
            override suspend fun exchange(base: URI, token: String, timeoutMs: Int): String {
                onExchange()
                return "cookie"
            }

            override suspend fun getState(base: URI, cookie: String, timeoutMs: Int) =
                baseState().put("status", "signed-out")
        }
}
