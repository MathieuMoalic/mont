package eu.matmoa.mont.watch

import eu.matmoa.mont.watch.WatchSession.Channel
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
private fun hex(data: ByteArray?) = data?.joinToString("") { "%02x".format(it) }

class WatchProtocolTest {
    // The same Gadgetbridge vectors the backend is tested with.
    private val private1 = bytes("a5a4a7a6a1a0a3a2adacafaea9a8abaab5b4b7b6b1b0b3b2")
    private val public1 = "7a1477df9abf880bd14096084b096db7f3c3d43206000000ebf9e2c8ac89d124682bb481220c54a2fdb0f2e003000000"
    private val private2 = bytes("59504b42457c776e6118130a0d043f362920dbd2d5ccc7fe")
    private val public2 = "99253d7ba62a4e7e4a8f4d83422555bbc06554d802000000f31035057a45f541ec976d245add51af7bc9a29b04000000"
    private val shared = "6081b30aaed97c19731e9662aee4f4d0847b273d05000000073cf844970924eb7633010f80ff09e5d9e22f8807000000"

    @Test
    fun keyExchangeMatchesGadgetbridge() {
        assertEquals(public1, hex(EcdhB163.publicKey(private1)))
        assertEquals(public2, hex(EcdhB163.publicKey(private2)))
        assertEquals(shared, hex(EcdhB163.sharedSecret(private1, bytes(public2))))
        assertEquals(shared, hex(EcdhB163.sharedSecret(private2, bytes(public1))))
    }

    @Test
    fun keyExchangeRejectsWeakAndForeignKeys() {
        assertNull(EcdhB163.publicKey(ByteArray(24)))
        val offCurve = bytes(public2).also { it[0] = (it[0].toInt() xor 1).toByte() }
        assertNull(EcdhB163.sharedSecret(private1, offCurve))
        assertNull(EcdhB163.sharedSecret(private1, ByteArray(48)))
    }

    @Test
    fun plainFrameMatchesTheBackendCodec() {
        val frames = WatchCodec().apply { mtu = 247 }.encode(0x4b, byteArrayOf(1, 2, 3), false)
        assertEquals(listOf("0307000100030000004b00010203"), frames.map(::hex))
    }

    @Test
    fun encryptedFrameMatchesAnIndependentImplementation() {
        val codec = WatchCodec().apply {
            mtu = 247
            setSession(ByteArray(16) { it.toByte() }, 7)
        }
        val frames = codec.encode(0x1e, byteArrayOf(3) + "hello".toByteArray(), true)
        assertEquals(
            listOf("030f000100060000001e003b012927c6a328233b474137af53bebc"),
            frames.map(::hex),
        )
    }

    @Test
    fun longMessagesSurviveChunking() {
        val key = ByteArray(16) { 7 }
        val payload = ByteArray(300) { it.toByte() }
        for (encrypted in listOf(false, true)) {
            val sender = WatchCodec().apply { setSession(key, -1) }
            val receiver = WatchCodec().apply { setSession(key, 0) }
            repeat(300) {
                val done = sender.encode(0x1234, payload, encrypted).mapNotNull(receiver::decode)
                assertEquals(1, done.size)
                assertEquals(0x1234, done[0].endpoint)
                assertArrayEquals(payload, done[0].payload)
            }
        }
    }

    /** Plays the watch's side of the login and records the messages it gets. */
    private class FakeWatch(private val key: ByteArray, private val private: ByteArray) {
        val messages = mutableListOf<Pair<Int, String?>>()
        val failures = mutableListOf<Pair<String, Boolean>>()
        private val codec = WatchCodec()
        private var expected = ByteArray(0)
        val session: WatchSession = WatchSession(
            authKey = bytes("000102030405060708090a0b0c0d0e0f"),
            mtu = 247,
            write = ::receive,
            onReady = {},
            onFailure = { reason, wrongKey -> failures += reason to wrongKey },
        )

        private fun receive(channel: Channel, data: ByteArray) {
            if (channel == Channel.AUTH) {
                val reply = when {
                    data[0].toInt() == 1 -> "10010305"
                    data.drop(2) == aesEncrypt(key, ByteArray(16)).toList() -> "100305"
                    else -> "100325"
                }
                session.onNotification(channel, bytes(reply))
                return
            }
            val message = codec.decode(data) ?: return
            messages += message.endpoint to hex(message.payload)
            if (message.endpoint == 0x82) onKeyExchange(message.payload)
            if (message.endpoint == 0) reply(0, bytes("0401001e0001"))
        }

        private fun onKeyExchange(payload: ByteArray) {
            if (payload[0].toInt() == 4) {
                val random = ByteArray(16) { 0x55 }
                val shared = EcdhB163.sharedSecret(private, payload.copyOfRange(4, 52))!!
                val sessionKey = ByteArray(16) {
                    (shared[it + 8].toInt() xor key[it].toInt()).toByte()
                }
                expected = byteArrayOf(5) + aesEncrypt(key, random) + aesEncrypt(sessionKey, random)
                codec.setSession(sessionKey, 0)
                reply(0x82, bytes("100401") + random + EcdhB163.publicKey(private)!!)
            } else {
                reply(0x82, bytes(if (payload.contentEquals(expected)) "100501" else "100525"))
            }
        }

        private fun reply(endpoint: Int, payload: ByteArray) =
            codec.encode(endpoint, payload, false)
                .forEach { session.onNotification(Channel.READ, it) }
    }

    @Test
    fun logsInAndAnnouncesACall() {
        val watch = FakeWatch(ByteArray(16) { it.toByte() }, private2)
        watch.session.start()
        assertTrue(watch.failures.toString(), watch.session.ready)

        watch.messages.clear()
        watch.session.startCall("Zoé", "+48123")
        watch.session.endCall()
        assertEquals(
            listOf(
                0x1e to "0300000000030000" + "5a6fc3a9" + "000000" + "2b3438313233" + "0000",
                0x1e to "0300000000030200" + "000000" + "0000",
            ),
            watch.messages,
        )
    }

    @Test
    fun reportsAWrongKey() {
        val watch = FakeWatch(ByteArray(16) { 9 }, private2)
        watch.session.start()
        assertFalse(watch.session.ready)
        assertEquals(listOf("the watch rejected the auth key" to true), watch.failures)
    }
}
