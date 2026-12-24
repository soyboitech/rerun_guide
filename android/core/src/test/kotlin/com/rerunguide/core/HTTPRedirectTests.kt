package com.rerunguide.core

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import com.sun.net.httpserver.HttpsConfigurator
import com.sun.net.httpserver.HttpsServer
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.net.InetSocketAddress
import java.net.ProtocolException
import java.security.KeyStore
import java.util.Collections
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.TrustManagerFactory

/** `HTTP.data` never follows https → http: the token header would go out in the clear. With `followsRedirects` off it
 *  follows none: that is how a typed address is asked for a server, and how a sign-in first asks it over https. */
class HTTPRedirectTests {
    /** A TLS server with a throwaway certificate for 127.0.0.1 (made by the test JDK's own keytool, trusted while
     *  `block` runs) and a plain one, both started and without handlers. */
    private fun servers(block: (secure: HttpsServer, plain: HttpServer) -> Unit) {
        val dir = kotlin.io.path.createTempDirectory().toFile()
        val ks = File(dir, "k.p12"); val pass = "test-only".toCharArray()
        val made = ProcessBuilder(File(System.getProperty("java.home"), "bin/keytool").path, "-genkeypair", "-keystore", ks.path,
            "-storetype", "PKCS12", "-storepass", String(pass), "-alias", "k", "-keyalg", "RSA", "-dname", "CN=127.0.0.1",
            "-ext", "SAN=ip:127.0.0.1", "-validity", "1").redirectErrorStream(true).start().waitFor()
        assertTrue("keytool", made == 0)
        val store = KeyStore.getInstance("PKCS12").apply { ks.inputStream().use { load(it, pass) } }
        val ssl = SSLContext.getInstance("TLS").apply {
            init(KeyManagerFactory.getInstance("SunX509").apply { init(store, pass) }.keyManagers,
                 TrustManagerFactory.getInstance("PKIX").apply { init(store) }.trustManagers, null)
        }
        val plain = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply { start() }
        val secure = HttpsServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply { httpsConfigurator = HttpsConfigurator(ssl); start() }
        val trusted = HttpsURLConnection.getDefaultSSLSocketFactory()
        HttpsURLConnection.setDefaultSSLSocketFactory(ssl.socketFactory)
        try { block(secure, plain) } finally {
            HttpsURLConnection.setDefaultSSLSocketFactory(trusted)
            plain.stop(0); secure.stop(0); dir.deleteRecursively()
        }
    }

    @Test fun testHttpsToHttpRedirectIsRefused() = servers { secure, plain ->
        val tokens = Collections.synchronizedList(mutableListOf<String?>())
        plain.createContext("/") { tokens.add(it.requestHeaders.getFirst("X-Plex-Token")); it.sendResponseHeaders(200, -1); it.close() }
        secure.createContext("/") { it.responseHeaders.add("Location", "http://127.0.0.1:${plain.address.port}/"); it.sendResponseHeaders(302, -1); it.close() }
        val req = URLRequest("https://127.0.0.1:${secure.address.port}/").apply { setValue("server-token", forHTTPHeaderField = "X-Plex-Token") }
        try { runBlocking { HTTP.data(req) }; fail("followed the redirect") } catch (_: ProtocolException) {}
        assertTrue(tokens.toString(), tokens.isEmpty())
    }

    /** The https question before a password or a Quick Connect code (Swift's test of the same name, for what only this
     *  port has): https when the server itself answers there, the address as given when https only points elsewhere.
     *  The refused redirect is read to its end, or its socket is never handed back. */
    @Test fun testSignInAsksForHttpsFirst() = servers { secure, _ ->
        fun answer(x: HttpExchange, code: Int, body: String) {
            val b = body.toByteArray(); x.sendResponseHeaders(code, b.size.toLong()); x.responseBody.use { it.write(b) }
        }
        secure.createContext("/") { answer(it, 200, """{"Id":"s1"}""") }
        secure.createContext("/hop") { it.responseHeaders.add("Location", "/System/Info/Public"); answer(it, 302, "moved") }
        val s = "127.0.0.1:${secure.address.port}"
        runBlocking {
            assertEquals("https://$s/jf", JellyfinClient.secureBase("http://$s/jf", "d"))
            assertEquals("http://$s/hop", JellyfinClient.secureBase("http://$s/hop", "d"))
            try { HTTP.data(URLRequest("https://$s/hop").apply { followsRedirects = false }); fail("followed the redirect") }
            catch (e: MediaServerError.http) { assertEquals("moved", e.body) }
        }
    }

    /** What a typed or pasted address can mean, best first: a page's address is cut down to its server, a proxy's prefix
     *  stays, a typed port is the only one, https comes before http. */
    @Test fun testTypedAddresses() {
        fun tried(typed: String, vararg want: String) = assertEquals(typed, want.toList(), JellyfinClient.addresses(typed))
        tried(" 192.168.1.20/ ", "https://192.168.1.20", "https://192.168.1.20:8920", "http://192.168.1.20:8096", "http://192.168.1.20")
        tried("http://nas:8096/web/index.html#!/home", "https://nas:8096", "http://nas:8096")
        tried("https://example.com/jellyfin/web/", "https://example.com/jellyfin", "https://example.com:8920/jellyfin")
        tried("HTTPS://web.example.com:8443/webmail?next=/web", "https://web.example.com:8443/webmail")
        tried("nas:/Web/", "https://nas", "https://nas:8920", "http://nas:8096", "http://nas")
        tried("http://")
    }

    /** All of them are asked at the same time and the best server wins, waited for if it is slower, without a wait for a
     *  worse one. A page that isn't a server's counts for nothing. Quick Connect is off only when the server says so. */
    @Test fun testBestAnsweringAddress() = servers { secure, plain ->
        fun answer(x: HttpExchange, body: String) { val b = body.toByteArray(); x.sendResponseHeaders(200, b.size.toLong()); x.responseBody.use { it.write(b) } }
        secure.createContext("/") { Thread.sleep(300); answer(it, """{"Id":"s1"}""") }
        secure.createContext("/slow") { Thread.sleep(1500); answer(it, """{"Id":"s1"}""") }
        plain.createContext("/") { answer(it, """{"Id":"s2"}""") }
        plain.createContext("/page") { answer(it, "<html>") }
        plain.createContext("/QuickConnect") { answer(it, "true") }
        plain.createContext("/off/QuickConnect") { answer(it, "false") }
        val s = "https://127.0.0.1:${secure.address.port}"; val p = "http://127.0.0.1:${plain.address.port}"
        runBlocking {
            assertEquals(p, JellyfinClient.answering(JellyfinClient.addresses("$p/web/index.html#!/home"), "d"))
            assertEquals(s, JellyfinClient.answering(listOf(s, p), "d"))
            val start = System.nanoTime()
            assertEquals(p, JellyfinClient.answering(listOf("$p/page", p, "$s/slow"), "d"))
            assertTrue("waited for a worse one", System.nanoTime() - start < 1_000_000_000)
            assertEquals(null, JellyfinClient.answering(listOf("$p/page"), "d"))
            assertEquals(listOf(true, false, false), listOf("$p/off", p, "$p/page").map { JellyfinClient.quickConnectIsOff(it, "d") })
        }
    }

    /** A sign-in poll goes on through a request that failed on the way or a busy server: the code on screen stays good. An
     *  expired code and a refusal end it. */
    @Test fun testSignInPollOutlivesAFailedRequest() {
        var status = 503
        val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
            createContext("/") { it.sendResponseHeaders(status, -1); it.close() }; start()
        }
        suspend fun poll() = JellyfinClient.quickConnectIsApproved("http://127.0.0.1:${server.address.port}", "s", "d")
        runBlocking {
            assertEquals(false, poll())
            status = 429; assertEquals(false, poll())
            status = 404; try { poll(); fail("expired") } catch (_: MediaServerError.notFound) {}
            status = 401; try { poll(); fail("refused") } catch (_: MediaServerError.unauthorized) {}
            server.stop(0)
            assertEquals(false, poll())   // nothing answers at all
        }
    }

    /** The code on screen stays while the answer is "not yet". An expired one makes way for a fresh one by itself, at most
     *  ten; a server that hands out none (Quick Connect switched off) isn't asked again. */
    @Test fun testExpiredSignInCodeIsReplaced() = runBlocking {
        var made = 0; var asked = 0; val shown = mutableListOf<Int>()
        val account = approvedCode(every = 0, request = { made += 1; made }, show = { shown.add(it) }) { code ->
            asked += 1
            if (code < 3) throw MediaServerError.notFound("expired")
            if (asked < 6) null else "account"
        }
        assertEquals("account", account); assertEquals(listOf(1, 2, 3), shown); assertEquals(6, asked)
        made = 0
        try { approvedCode<Unit, String>(every = 0, request = { made += 1 }, show = { }) { throw MediaServerError.notFound("expired") }; fail("no end") }
        catch (_: MediaServerError.refused) { assertEquals(10, made) }
        try { approvedCode<Unit, String>(request = { made += 1; throw MediaServerError.notFound("off") }, show = { }) { null }; fail("off") }
        catch (_: MediaServerError.notFound) { assertEquals(11, made) }
    }
}
