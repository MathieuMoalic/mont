package eu.matmoa.mont.watch

import java.util.zip.CRC32
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

internal fun aesEncrypt(key: ByteArray, data: ByteArray): ByteArray =
    aes(Cipher.ENCRYPT_MODE, key, data)

internal fun aesDecrypt(key: ByteArray, data: ByteArray): ByteArray =
    aes(Cipher.DECRYPT_MODE, key, data)

private fun aes(mode: Int, key: ByteArray, data: ByteArray): ByteArray =
    Cipher.getInstance("AES/ECB/NoPadding").run {
        init(mode, SecretKeySpec(key, "AES"))
        doFinal(data)
    }

internal fun le32(v: Int): ByteArray = ByteArray(4) { (v ushr (8 * it)).toByte() }

internal fun readLe(data: ByteArray, offset: Int, size: Int): Int =
    (0 until size).fold(0) { acc, i -> acc or ((data[offset + i].toInt() and 0xff) shl (8 * i)) }

private const val FIRST = 0x01
private const val LAST = 0x02
private const val NEEDS_ACK = 0x04
private const val ENCRYPTED = 0x08
private const val FIRST_HEADER = 11
private const val NEXT_HEADER = 5

/** The watch's chunked message framing and session cipher. */
class WatchCodec {
    class Message(val endpoint: Int, val payload: ByteArray, val ack: ByteArray?)

    var mtu = MIN_MTU
    private var handle = 0
    private var sessionKey: ByteArray? = null
    private var sequence = 0

    private var rxHandle = -1
    private var rxEndpoint = 0
    private var rxLength = 0
    private var rxBuffer = ByteArray(0)

    fun setSession(key: ByteArray, firstSequence: Int) {
        sessionKey = key
        sequence = firstSequence
    }

    fun encode(endpoint: Int, payload: ByteArray, encrypted: Boolean): List<ByteArray> {
        handle = (handle + 1) and 0xff
        val body = if (encrypted) encrypt(payload) else payload
        val chunkSize = minOf(512, maxOf(MIN_MTU, mtu) - 3)
        val frames = mutableListOf<ByteArray>()
        var offset = 0
        do {
            val first = frames.isEmpty()
            val header = if (first) FIRST_HEADER else NEXT_HEADER
            val size = minOf(body.size - offset, chunkSize - header)
            val last = offset + size == body.size
            val flags = (if (encrypted) ENCRYPTED else 0) or
                (if (first) FIRST else 0) or
                (if (last) LAST or NEEDS_ACK else 0)
            var frame = byteArrayOf(3, flags.toByte(), 0, handle.toByte(), frames.size.toByte())
            if (first) {
                frame += le32(payload.size) + le32(endpoint).copyOf(2)
            }
            frames += frame + body.copyOfRange(offset, offset + size)
            offset += size
        } while (offset < body.size)
        return frames
    }

    /** Feeds one notification; returns the message it completes, if any. */
    fun decode(data: ByteArray): Message? {
        if (data.size < NEXT_HEADER || data[0].toInt() != 3) return null
        val flags = data[1].toInt()
        val frameHandle = data[3].toInt() and 0xff
        val first = flags and FIRST != 0
        if (first) {
            if (data.size < FIRST_HEADER) return null
            rxHandle = frameHandle
            rxLength = readLe(data, 5, 4)
            rxEndpoint = readLe(data, 9, 2)
            rxBuffer = ByteArray(0)
        } else if (frameHandle != rxHandle) {
            return null
        }
        rxBuffer += data.copyOfRange(if (first) FIRST_HEADER else NEXT_HEADER, data.size)
        if (flags and LAST == 0) return null

        rxHandle = -1
        val payload = if (flags and ENCRYPTED != 0) {
            val key = sessionKey ?: return null
            if (rxBuffer.size % 16 != 0 || rxLength !in 0..rxBuffer.size) return null
            aesDecrypt(messageKey(key, frameHandle), rxBuffer).copyOf(rxLength)
        } else {
            rxBuffer
        }
        val ack = if (flags and NEEDS_ACK != 0) byteArrayOf(4, 0, data[3], 1, data[4]) else null
        return Message(rxEndpoint, payload, ack)
    }

    private fun encrypt(payload: ByteArray): ByteArray {
        val key = checkNotNull(sessionKey) { "no session key" }
        val signed = payload + le32(sequence++)
        val crc = CRC32().apply { update(signed) }.value.toInt()
        val body = signed + le32(crc)
        return aesEncrypt(messageKey(key, handle), body.copyOf((body.size + 15) / 16 * 16))
    }

    private fun messageKey(key: ByteArray, handle: Int): ByteArray =
        ByteArray(16) { (key[it].toInt() xor handle).toByte() }

    companion object {
        const val MIN_MTU = 23
    }
}
