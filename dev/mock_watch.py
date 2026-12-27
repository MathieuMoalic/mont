"""A mock Amazfit watch for the Android emulator.

It joins the emulator's virtual Bluetooth network (netsim) through Bumble and
speaks enough of the watch protocol for a full sync and for call alerts.

    pip install bumble cryptography
    python dev/mock_watch.py --runs 5,2,1

Each run is given as "hours ago it ended". Every message is printed, and
phone calls show up as VIBRATE / STOP lines.
"""

import argparse
import asyncio
import math
import os
import struct
import time
import zlib
from datetime import datetime, timezone

from bumble.core import AdvertisingData
from bumble.device import Device
from bumble.gatt import Characteristic, CharacteristicValue, Service
from bumble.hci import Address
from bumble.transport import open_transport
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

HUAMI = "%s-0000-3512-2118-0009af100700"
AUTH, DATA, WRITE, READ = (HUAMI % c for c in ("00000001", "00000005", "00000016", "00000017"))
CURRENT_TIME = "00002A2B-0000-1000-8000-00805F9B34FB"
P = Characteristic.Properties

DEGREE = 163
POLYNOMIAL = (1 << DEGREE) | 0xC9
BASE = (0x3F0EBA16286A2D57EA0991168D4994637E8343E36, 0x0D51FBC6C71A0094FA2CDD545B11C5C0C797324F1)
SCALAR_MASK = (1 << (DEGREE - 1)) - 1
RUN_MINUTES = 30


def log(*parts):
    print(time.strftime("%H:%M:%S"), *parts, flush=True)


def fmul(a, b):
    out = 0
    while b:
        if b & 1:
            out ^= a
        b >>= 1
        a <<= 1
        if a >> DEGREE:
            a ^= POLYNOMIAL
    return out


def finv(a):
    out = 1
    for _ in range(DEGREE - 1):
        a = fmul(a, a)
        out = fmul(out, a)
    return out


def point_add(p, q):
    if p is None:
        return q
    if p == q:
        slope = fmul(p[1], finv(p[0])) ^ p[0]
        x = fmul(slope, slope) ^ slope ^ 1
        return x, fmul(p[0], p[0]) ^ fmul(slope ^ 1, x)
    slope = fmul(p[1] ^ q[1], finv(p[0] ^ q[0]))
    x = fmul(slope, slope) ^ slope ^ p[0] ^ q[0] ^ 1
    return x, fmul(slope, p[0] ^ x) ^ x ^ p[1]


def point_mul(p, private):
    out = None
    for bit in bin(int.from_bytes(private, "little") & SCALAR_MASK)[2:]:
        if out:
            out = point_add(out, out)
        if bit == "1":
            out = point_add(out, p)
    return out


def point_bytes(p):
    return b"".join(c.to_bytes(24, "little") for c in p)


def aes(key, data, decrypt=False):
    cipher = Cipher(algorithms.AES(key), modes.ECB())
    ctx = cipher.decryptor() if decrypt else cipher.encryptor()
    return ctx.update(data)


def watch_time(ts):
    d = datetime.fromtimestamp(ts, timezone.utc)
    return struct.pack("<HBBBBBb", d.year, d.month, d.day, d.hour, d.minute, d.second, 0)


def make_run(end, minutes=RUN_MINUTES):
    out = b""
    for i in range(minutes * 6 + 1):
        ts = end - minutes * 60 + i * 10
        out += bytes([1, 12, 0, 0, 0, 0]) + struct.pack("<q", ts * 1000)
        angle = 2 * math.pi * i / 90
        lon = int((19.94 + 0.006 * math.cos(angle)) * 3e6)
        lat = int((50.06 + 0.004 * math.sin(angle)) * 3e6)
        out += bytes([2, 20, 0, 0, 0, 0, 0, 0]) + struct.pack("<ii", lon, lat) + bytes(6)
        out += bytes([5, 8, 0, 0]) + struct.pack("<hhh", 170, 100, 0)
        out += bytes([8, 3, 0, 0, 140 + i % 20])
    return out


class MockWatch:
    def __init__(self, args):
        self.key = bytes.fromhex(args.key)
        self.args = args
        now = int(time.time())
        ends = [int(now - float(h) * 3600) for h in args.runs.split(",") if h]
        self.runs = {end - RUN_MINUTES * 60: make_run(end) for end in ends}
        self.reset()

    def reset(self):
        self.session_key = None
        self.handle = 0
        self.rx = b""
        self.pending = b""
        self.mtu = 23

    # ── GATT ──

    def characteristics(self):
        def write(handler):
            return CharacteristicValue(write=lambda _c, v: self.spawn(handler(bytes(v))))

        w = Characteristic.Permissions.WRITEABLE
        self.auth = Characteristic(AUTH, P.WRITE | P.NOTIFY, w, write(self.on_auth))
        self.data = Characteristic(DATA, P.NOTIFY, w, b"")
        self.write_char = Characteristic(
            WRITE, P.WRITE_WITHOUT_RESPONSE | P.NOTIFY, w, write(self.on_chunk)
        )
        self.read = Characteristic(
            READ, P.WRITE_WITHOUT_RESPONSE | P.NOTIFY, w, write(self.on_ack)
        )
        clock = Characteristic(CURRENT_TIME, P.WRITE, w, write(self.on_clock))
        return [self.auth, self.data, self.write_char, self.read, clock]

    def spawn(self, coroutine):
        self.queue.put_nowait(coroutine)

    async def worker(self):
        self.queue = asyncio.Queue()
        while True:
            try:
                await (await self.queue.get())
            except Exception as e:
                log("ERROR", repr(e))

    async def on_clock(self, value):
        year, *rest = struct.unpack("<HBBBBB", value[:7])
        log("clock set to %04d-%02d-%02d %02d:%02d:%02d" % (year, *rest))

    async def on_ack(self, _value):
        pass

    async def on_auth(self, value):
        if value[0] == 1:
            reply = bytes([0x10, 1, 3, 5])
        elif value[2:] == aes(self.key, bytes(16)):
            log("legacy login ok")
            reply = bytes([0x10, 3, 5])
        else:
            log("legacy login: WRONG KEY")
            reply = bytes([0x10, 3, 0x25])
        await self.device.notify_subscribers(self.auth, reply)

    # ── chunked messages ──

    async def on_chunk(self, frame):
        if frame[0] != 3:
            return
        flags, handle = frame[1], frame[3]
        if flags & 1:
            self.rx_len, self.rx_endpoint = struct.unpack("<IH", frame[5:11])
            self.rx = frame[11:]
        else:
            self.rx += frame[5:]
        if not flags & 2:
            return
        payload = self.rx
        if flags & 8:
            if not self.session_key:
                log("encrypted message before the session key")
                return
            plain = aes(bytes(k ^ handle for k in self.session_key), payload, decrypt=True)
            signed = plain[: self.rx_len + 4]
            crc = struct.unpack("<I", plain[self.rx_len + 4 : self.rx_len + 8])[0]
            if crc != zlib.crc32(signed):
                log("encrypted message with a BAD CHECKSUM")
                return
            payload = plain[: self.rx_len]
        await self.on_message(self.rx_endpoint, payload, bool(flags & 8))

    async def send(self, endpoint, payload):
        self.handle = (self.handle + 1) & 0xFF
        size = 20
        frame = bytes([self.handle, 0]) + struct.pack("<IH", len(payload), endpoint)
        head, rest = payload[: size - 11], payload[size - 11 :]
        chunks = [head] + [rest[i : i + size - 5] for i in range(0, len(rest), size - 5)]
        for i, chunk in enumerate(chunks):
            flags = (1 if i == 0 else 0) | (6 if i == len(chunks) - 1 else 0)
            header = frame if i == 0 else bytes([self.handle, i])
            await self.device.notify_subscribers(self.read, bytes([3, flags, 0]) + header + chunk)

    async def on_message(self, endpoint, payload, encrypted):
        if endpoint == 0x82:
            await self.on_session_key(payload)
        elif endpoint == 0x00:
            services = [(0x17, 1), (0x1E, 1), (0x4B, 0)]
            body = b"".join(struct.pack("<HB", *s) for s in services)
            await self.send(0, b"\x04" + struct.pack("<H", len(services)) + body)
        elif endpoint == 0x4B:
            await self.on_fetch(payload)
        elif endpoint == 0x1E:
            self.on_notification(payload, encrypted)
        else:
            log("message on 0x%04x: %s" % (endpoint, payload.hex()))

    async def on_session_key(self, payload):
        if payload[0] == 4:
            private = os.urandom(24)
            self.random = os.urandom(16)
            peer = tuple(int.from_bytes(payload[i : i + 24], "little") for i in (4, 28))
            shared = point_bytes(point_mul(peer, private))
            self.session_key = bytes(a ^ b for a, b in zip(shared[8:24], self.key))
            public = point_bytes(point_mul(BASE, private))
            await self.send(0x82, bytes([0x10, 4, 1]) + self.random + public)
        else:
            good = payload[1:] == aes(self.key, self.random) + aes(self.session_key, self.random)
            log("session key", "ok" if good else "WRONG")
            await self.send(0x82, bytes([0x10, 5, 1 if good else 0x25]))

    def on_notification(self, payload, encrypted):
        if payload[0] != 3 or payload[5] != 3:
            log("notification", payload.hex())
            return
        name, rest = payload[8:].split(b"\0", 1)
        number = rest[2:].split(b"\0", 1)[0]
        what = "VIBRATE" if payload[6] == 0 else "STOP"
        log(what, "name=%r number=%r encrypted=%s" % (name.decode(), number.decode(), encrypted))

    # ── data fetches ──

    async def on_fetch(self, msg):
        if msg[0] == 1:
            kind = msg[1]
            *date, quarters = struct.unpack("<HBBBBBb", msg[2:10])
            since = int(datetime(*date, tzinfo=timezone.utc).timestamp())
            if kind == 0x06:
                since -= quarters * 900
            start, self.pending = self.records(kind, since)
            log("fetch 0x%02x since %s: %d bytes" % (kind, datetime.fromtimestamp(since, timezone.utc), len(self.pending)))
            await self.send(
                0x4B, bytes([0x10, 1, 1]) + struct.pack("<I", len(self.pending)) + watch_time(start)
            )
        elif msg[0] == 2:
            for i in range(0, len(self.pending), 200):
                counter = bytes([(i // 200) & 0xFF])
                await self.device.notify_subscribers(self.data, counter + self.pending[i : i + 200])
            await self.send(0x4B, bytes([0x10, 2, 1]) + struct.pack("<I", zlib.crc32(self.pending)))
        elif msg[0] == 3:
            await self.send(0x4B, bytes([0x10, 3, 1]))

    def records(self, kind, since):
        now = int(time.time())
        offset = int(time.localtime().tm_gmtoff)
        if kind == 0x06:
            starts = [start for start in self.runs if start >= since]
            return (min(starts), self.runs[min(starts)]) if starts else (since, b"")
        if kind == 0x01:
            start = max(since, now + offset - 36 * 3600) // 60 * 60
            minutes = min((now + offset - start) // 60, 1440)
            out = b""
            for i in range(max(minutes, 0)):
                ts = start + i * 60
                awake = 7 <= ts // 3600 % 24 < 23
                hr = int((82 if awake else 52) + 9 * math.sin(ts / 2400) + 4 * math.sin(ts / 420))
                out += bytes([1, 0, 9 if awake and ts // 1800 % 3 else 0, hr, 0, 0, 0, 0])
            return start, out
        if kind == 0x49:
            first = max(since, now - 36 * 3600) // 600 * 600
            out = b""
            for ts in range(first, now, 600):
                awake = 7 <= (ts + offset) // 3600 % 24 < 23
                value = int((42 if awake else 78) + 12 * math.sin(ts / 3000) + 5 * math.sin(ts / 700))
                out += struct.pack("<IbB", ts, offset // 900, value)
            return first, out
        return since, b""

    # ── main ──

    async def run(self):
        asyncio.get_running_loop().create_task(self.worker())
        async with await open_transport(self.args.transport) as (source, sink):
            self.device = Device.with_hci(self.args.name, Address(self.args.mac), source, sink)
            self.device.add_service(Service("FEE0", self.characteristics()))
            self.device.on("connection", self.on_connection)
            await self.device.power_on()
            await self.advertise()
            log("advertising as", self.args.name, self.args.mac, "with", len(self.runs), "runs")
            await source.wait_for_termination()

    async def advertise(self):
        data = AdvertisingData(
            [
                (AdvertisingData.FLAGS, bytes([6])),
                (AdvertisingData.COMPLETE_LOCAL_NAME, self.args.name.encode()),
            ]
        )
        await self.device.start_advertising(auto_restart=False, advertising_data=bytes(data))

    def on_connection(self, connection):
        self.reset()
        log("CONNECTED", connection.peer_address)

        def on_disconnection(reason):
            log("DISCONNECTED reason", reason)
            self.spawn(self.advertise())

        connection.on("disconnection", on_disconnection)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runs", default="5,2", help="hours ago each run ended")
    parser.add_argument("--key", default="000102030405060708090a0b0c0d0e0f")
    parser.add_argument("--mac", default="F0:F1:F2:F3:F4:F5")
    parser.add_argument("--name", default="Amazfit Cheetah Pro")
    parser.add_argument("--transport", default="android-netsim")
    asyncio.run(MockWatch(parser.parse_args()).run())
