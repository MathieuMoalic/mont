package eu.matmoa.mont.watch

import java.security.SecureRandom

/**
 * Logs in to the watch and sends it call notifications. Transport-free: bytes
 * go out through [write] and come in through [onNotification].
 */
class WatchSession(
    private val authKey: ByteArray,
    private val mtu: Int,
    private val write: (Channel, ByteArray) -> Unit,
    private val onReady: () -> Unit,
    private val onFailure: (reason: String, wrongKey: Boolean) -> Unit,
    private val randomKey: () -> ByteArray = { ByteArray(24).also(SecureRandom()::nextBytes) },
) {
    enum class Channel { AUTH, WRITE, READ }

    private val codec = WatchCodec()
    private var privateKey = ByteArray(0)
    private var notificationsEncrypted = true
    private var keySent = false

    var ready = false
        private set

    fun start() = write(Channel.AUTH, byteArrayOf(1, 0, 2, 0))

    fun onNotification(channel: Channel, data: ByteArray) {
        if (channel == Channel.AUTH) {
            onAuth(data)
            return
        }
        val message = codec.decode(data) ?: return
        message.ack?.let { write(Channel.READ, it) }
        when (message.endpoint) {
            SESSION_KEY_ENDPOINT -> onSessionKey(message.payload)
            SERVICES_ENDPOINT -> onServices(message.payload)
        }
    }

    /** Makes the watch vibrate and show the caller until [endCall]. */
    fun startCall(name: String, number: String?) = send(
        NOTIFICATION_ENDPOINT,
        callHeader(CALL_START) + name.toByteArray() + byteArrayOf(0, 0, 0) +
            (number ?: "").toByteArray() + NO_REPLY,
        notificationsEncrypted,
    )

    fun endCall() = send(
        NOTIFICATION_ENDPOINT,
        callHeader(CALL_END) + byteArrayOf(0, 0, 0) + NO_REPLY,
        notificationsEncrypted,
    )

    private fun callHeader(state: Byte) =
        byteArrayOf(CMD_SEND, 0, 0, 0, 0, TYPE_CALL, state, 0)

    private fun onAuth(data: ByteArray) {
        val hex = data.joinToString("") { "%02x".format(it) }
        when {
            hex == "100305" || hex == "10010100" -> startSessionKeyExchange()
            data.size >= 3 && (data[2].toInt() == 0x02 || data[2].toInt() == 0x25) ->
                onFailure("the watch rejected the auth key", true)
            keySent -> onFailure("unexpected auth reply $hex", false)
            hex.startsWith("100103") -> sendAuthKey(ByteArray(16))
            hex.startsWith("100001") && data.size >= 20 -> sendAuthKey(data.copyOfRange(4, 20))
            else -> onFailure("unexpected auth challenge $hex", false)
        }
    }

    private fun sendAuthKey(challenge: ByteArray) {
        keySent = true
        write(Channel.AUTH, byteArrayOf(3, 0) + aesEncrypt(authKey, challenge))
    }

    // The watch mishandles large frames until the exchange is over, so the
    // codec stays at the minimum MTU until then.
    private fun startSessionKeyExchange() {
        var public: ByteArray?
        do {
            privateKey = randomKey()
            public = EcdhB163.publicKey(privateKey)
        } while (public == null)
        send(SESSION_KEY_ENDPOINT, byteArrayOf(4, 2, 0, 2) + public)
    }

    private fun onSessionKey(payload: ByteArray) {
        val head = payload.take(3).map { it.toInt() }
        when {
            head == listOf(0x10, 0x04, 0x01) && payload.size >= 67 -> {
                val random = payload.copyOfRange(3, 19)
                val shared = EcdhB163.sharedSecret(privateKey, payload.copyOfRange(19, 67))
                if (shared == null) {
                    onFailure("the watch sent an invalid public key", false)
                    return
                }
                val sessionKey = ByteArray(16) {
                    (shared[it + 8].toInt() xor authKey[it].toInt()).toByte()
                }
                codec.setSession(sessionKey, readLe(shared, 0, 4))
                send(
                    SESSION_KEY_ENDPOINT,
                    byteArrayOf(5) + aesEncrypt(authKey, random) + aesEncrypt(sessionKey, random),
                )
            }
            head == listOf(0x10, 0x05, 0x01) -> {
                codec.mtu = mtu
                send(SERVICES_ENDPOINT, byteArrayOf(3))
                ready = true
                onReady()
            }
            head == listOf(0x10, 0x05, 0x25) -> onFailure("the watch rejected the auth key", true)
            else -> onFailure("session key exchange failed: $head", false)
        }
    }

    private fun onServices(payload: ByteArray) {
        if (payload.size < 3 || payload[0].toInt() != 4) return
        for (offset in 3..payload.size - 3 step 3) {
            if (readLe(payload, offset, 2) == NOTIFICATION_ENDPOINT) {
                notificationsEncrypted = payload[offset + 2].toInt() == 1
            }
        }
    }

    private fun send(endpoint: Int, payload: ByteArray, encrypted: Boolean = false) =
        codec.encode(endpoint, payload, encrypted).forEach { write(Channel.WRITE, it) }

    private companion object {
        const val SERVICES_ENDPOINT = 0x0000
        const val NOTIFICATION_ENDPOINT = 0x001e
        const val SESSION_KEY_ENDPOINT = 0x0082
        const val CMD_SEND: Byte = 0x03
        const val TYPE_CALL: Byte = 0x03
        const val CALL_START: Byte = 0x00
        const val CALL_END: Byte = 0x02

        /** End of the number, then "replying from the watch is not possible". */
        val NO_REPLY = byteArrayOf(0, 0)
    }
}
