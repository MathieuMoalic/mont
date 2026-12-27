package eu.matmoa.mont.watch

import java.math.BigInteger

/**
 * ECDH on NIST B-163, the key exchange behind the watch's session encryption.
 * Coordinates and keys are 24-byte little-endian integers.
 */
object EcdhB163 {
    private const val DEGREE = 163
    private const val COORDINATE_SIZE = 24
    private val ONE = BigInteger.ONE
    private val ZERO = BigInteger.ZERO
    private val POLYNOMIAL = ONE.shiftLeft(DEGREE).xor(BigInteger.valueOf(0xc9))
    private val COEFF_B = BigInteger("20a601907b8c953ca1481eb10512f78744a3205fd", 16)
    private val BASE = Point(
        BigInteger("3f0eba16286a2d57ea0991168d4994637e8343e36", 16),
        BigInteger("0d51fbc6c71a0094fa2cdd545b11c5c0c797324f1", 16),
    )

    // The watch's firmware uses one bit less than the curve order allows.
    private val SCALAR_MASK = ONE.shiftLeft(DEGREE - 1).subtract(ONE)

    private data class Point(val x: BigInteger, val y: BigInteger)

    /** Null when the random private key is too small; retry with another. */
    fun publicKey(private: ByteArray): ByteArray? {
        val scalar = fromBytes(private, 0)
        if (scalar.bitLength() < DEGREE / 2) return null
        return multiply(BASE, scalar.and(SCALAR_MASK))?.let(::toBytes)
    }

    /** Null when the peer's public key is not on the curve. */
    fun sharedSecret(private: ByteArray, remotePublic: ByteArray): ByteArray? {
        val point = Point(fromBytes(remotePublic, 0), fromBytes(remotePublic, COORDINATE_SIZE))
        if (!onCurve(point)) return null
        return multiply(point, fromBytes(private, 0).and(SCALAR_MASK))?.let(::toBytes)
    }

    private fun onCurve(p: Point): Boolean {
        if (p.x.bitLength() > DEGREE || p.y.bitLength() > DEGREE) return false
        val xx = mul(p.x, p.x)
        return mul(p.y, p.y).xor(mul(p.x, p.y)) == mul(xx, p.x).xor(xx).xor(COEFF_B)
    }

    private fun multiply(p: Point, scalar: BigInteger): Point? {
        var acc: Point? = null
        for (i in scalar.bitLength() - 1 downTo 0) {
            acc = acc?.let(::double)
            if (scalar.testBit(i)) acc = add(acc, p)
        }
        return acc
    }

    private fun double(p: Point): Point? {
        if (p.x == ZERO) return null
        val l = mul(p.y, inverse(p.x)).xor(p.x)
        val x = mul(l, l).xor(l).xor(ONE)
        return Point(x, mul(p.x, p.x).xor(mul(l.xor(ONE), x)))
    }

    private fun add(a: Point?, b: Point): Point? {
        if (a == null) return b
        if (a.x == b.x) return if (a.y == b.y) double(a) else null
        val l = mul(a.y.xor(b.y), inverse(a.x.xor(b.x)))
        val x = mul(l, l).xor(l).xor(a.x).xor(b.x).xor(ONE)
        return Point(x, mul(l, a.x.xor(x)).xor(x).xor(a.y))
    }

    private fun mul(a: BigInteger, b: BigInteger): BigInteger {
        var shifted = a
        var result = ZERO
        for (i in 0 until b.bitLength()) {
            if (b.testBit(i)) result = result.xor(shifted)
            shifted = shifted.shiftLeft(1)
            if (shifted.testBit(DEGREE)) shifted = shifted.xor(POLYNOMIAL)
        }
        return result
    }

    private fun inverse(a: BigInteger): BigInteger {
        var u = a
        var v = POLYNOMIAL
        var g = ONE
        var h = ZERO
        while (u != ONE) {
            var shift = u.bitLength() - v.bitLength()
            if (shift < 0) {
                u = v.also { v = u }
                g = h.also { h = g }
                shift = -shift
            }
            u = u.xor(v.shiftLeft(shift))
            g = g.xor(h.shiftLeft(shift))
        }
        return g
    }

    private fun fromBytes(bytes: ByteArray, offset: Int): BigInteger =
        BigInteger(1, bytes.copyOfRange(offset, offset + COORDINATE_SIZE).reversedArray())

    private fun toBytes(p: Point): ByteArray = coordinate(p.x) + coordinate(p.y)

    private fun coordinate(v: BigInteger): ByteArray =
        ByteArray(COORDINATE_SIZE) { v.shiftRight(8 * it).toByte() }
}
