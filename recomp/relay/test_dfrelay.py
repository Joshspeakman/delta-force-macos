"""dfrelay.py against real loopback UDP sockets: the cookie handshake, rooms, DATA both ways, keys, leaving, limits.
Run: python3 -m unittest test_dfrelay (from this folder)."""
import asyncio
import hashlib
import socket
import struct
import unittest

import dfrelay as R

BUILD = '0123456789abcdef'


class Client:
    def __init__(self, port):
        self.s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.s.bind(('127.0.0.1', 0))
        self.s.connect(('127.0.0.1', port))
        self.s.setblocking(False)
        self.key, self.slot, self.room = 0, 0, ''

    def __del__(self):
        self.s.close()

    async def recv(self, timeout=1.0):
        loop = asyncio.get_running_loop()
        end = loop.time() + timeout
        while loop.time() < end:
            try:
                d = self.s.recv(8192)
                return struct.unpack_from('>BBI', d) + (d[6:],)
            except BlockingIOError:
                await asyncio.sleep(0.005)
        return None

    def hello_bytes(self, text, cookie=b'\0\0\0\0', pad=128):
        b = struct.pack('>BBI', R.HELLO, 0, 0) + cookie + text.encode()
        return b + b'\0' * max(0, pad - len(b))

    async def hello(self, text):
        self.s.send(self.hello_bytes(text))
        kind, _, _, body = await self.recv()
        assert kind == R.COOKIE, kind
        self.s.send(self.hello_bytes(text, body[:4]))
        r = await self.recv()
        kind, slot, key, body = r
        if kind == R.WELCOME:
            self.key, self.slot, self.room = key, slot, body.decode()
        return r

    def data(self, to, sport, dport, payload, key=None):
        self.s.send(struct.pack('>BBIHH', R.DATA, to, self.key if key is None else key, sport, dport) + payload)


class RelayTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.relay = R.Relay()
        loop = asyncio.get_running_loop()
        self.transport, _ = await loop.create_datagram_endpoint(lambda: self.relay, local_addr=('127.0.0.1', 0))
        self.port = self.transport.get_extra_info('sockname')[1]

    async def asyncTearDown(self):
        self.transport.close()

    async def room(self):
        h = Client(self.port)
        kind, slot, key, body = await h.hello(f'DFR1 host {BUILD} K7QM4P Tester')
        self.assertEqual((kind, slot, body), (R.WELCOME, 1, b'K7QM4P'))
        return h

    async def test_a_host_and_a_joiner_trade_datagrams_by_player_number(self):
        h = await self.room()
        j = Client(self.port)
        kind, slot, _, body = await j.hello(f'DFR1 join k7q-m4p {BUILD}')
        self.assertEqual((kind, slot, body), (R.WELCOME, 2, b'K7QM4P'))
        j.data(1, 3568, 3568, b'search')
        kind, frm, key, body = await h.recv()
        self.assertEqual((kind, frm, key), (R.DATA, 2, h.key))
        self.assertEqual(struct.unpack_from('>HH', body) + (body[4:],), (3568, 3568, b'search'))
        h.data(2, 3568, 3568, b'answer' * 100)
        kind, frm, key, body = await j.recv()
        self.assertEqual((kind, frm, key, body[4:]), (R.DATA, 1, j.key, b'answer' * 100))

    async def test_a_hello_is_answered_with_less_and_a_short_one_not_at_all(self):
        c = Client(self.port)
        c.s.send(c.hello_bytes(f'DFR1 host {BUILD} * X', pad=0))     # under 64 bytes
        self.assertIsNone(await c.recv(0.3))
        c.s.send(c.hello_bytes(f'DFR1 host {BUILD} * X', pad=64))
        kind, _, _, body = await c.recv()
        self.assertEqual(kind, R.COOKIE)
        self.assertLess(6 + len(body), 64)
        c.s.send(c.hello_bytes(f'DFR1 host {BUILD} * X', b'abcd'))  # a wrong cookie: only a cookie again
        kind, _, _, _ = await c.recv()
        self.assertEqual(kind, R.COOKIE)

    async def test_a_datagram_without_a_players_key_is_dropped_unanswered(self):
        h = await self.room()
        j = Client(self.port); await j.hello(f'DFR1 join K7QM4P {BUILD}')
        x = Client(self.port)
        x.data(1, 3568, 3568, b'forged', key=j.key ^ 1)
        x.s.send(struct.pack('>BBI', R.PING, 0, 12345))
        self.assertIsNone(await h.recv(0.3))
        self.assertIsNone(await x.recv(0.3))

    async def test_codes_versions_and_a_full_room(self):
        await self.room()
        twin = Client(self.port)
        self.assertEqual((await twin.hello(f'DFR1 host {BUILD} K7QM4P X'))[3], b'room code in use')
        self.assertEqual((await Client(self.port).hello(f'DFR1 host {BUILD} K7QM4A X'))[3], b'bad room code')
        self.assertEqual((await Client(self.port).hello(f'DFR1 join BBBBBB {BUILD}'))[3], b'no such room')
        self.assertIn(b'version', (await Client(self.port).hello('DFR1 join K7QM4P 1111111111111111'))[3])
        self.assertIn(b'version', (await Client(self.port).hello('XXR1 join K7QM4P x'))[3])
        joiners = [Client(self.port) for _ in range(8)]
        for k, j in enumerate(joiners):
            self.assertEqual((await j.hello(f'DFR1 join K7QM4P {BUILD}'))[1], k + 2)
        # (per address limits: these all come from 127.0.0.1; 1 host + 8 joiners + the refused ones never counted)
        self.assertEqual((await Client(self.port).hello(f'DFR1 join K7QM4P {BUILD}'))[3], b'room full')

    async def test_the_host_leaving_closes_the_room_and_tells_its_joiners(self):
        h = await self.room()
        j = Client(self.port); await j.hello(f'DFR1 join K7QM4P {BUILD}')
        h.s.send(struct.pack('>BBI', R.BYE, 0, h.key))
        kind, _, key, body = await j.recv()
        self.assertEqual((kind, key, body), (R.ERROR, j.key, b'the host left'))
        self.assertEqual((await Client(self.port).hello(f'DFR1 join K7QM4P {BUILD}'))[3], b'no such room')

    async def test_wrong_codes_are_limited(self):
        await self.room()
        for _ in range(R.BAD_JOINS_PER_MIN):
            await Client(self.port).hello(f'DFR1 join BBBBBB {BUILD}')
        self.assertIn(b'too many wrong codes', (await Client(self.port).hello(f'DFR1 join K7QM4P {BUILD}'))[3])

    async def test_a_silent_player_is_dropped_and_a_ping_answered(self):
        h = await self.room()
        h.s.send(struct.pack('>BBI', R.PING, 0, h.key) + b'x')
        kind, _, key, body = await h.recv()
        self.assertEqual((kind, key, body), (R.PONG, h.key, b'x'))
        for p in self.relay.by_key.values():
            p.heard -= R.IDLE + 1
        self.relay.sweep()
        self.assertFalse(self.relay.rooms)

    async def test_a_lost_welcome_is_sent_again(self):
        h = await self.room()
        again = await h.hello(f'DFR1 host {BUILD} K7QM4P Tester')
        self.assertEqual((again[0], again[1], again[2]), (R.WELCOME, 1, h.key))

    async def listed(self, build=BUILD):
        c = Client(self.port)
        b = struct.pack('>BBI', R.LIST, 0, 0) + b'\0\0\0\0' + f'DFR1 list {build}'.encode()
        c.s.send(b + b'\0' * (64 - len(b)))
        kind, _, _, body = await c.recv()
        self.assertEqual(kind, R.COOKIE)
        b = struct.pack('>BBI', R.LIST, 0, 0) + body[:4] + f'DFR1 list {build}'.encode()
        c.s.send(b + b'\0' * (64 - len(b)))
        kind, _, _, body = await c.recv()
        self.assertEqual(kind, R.ROOMS)
        return [l.split('\t') for l in body.decode().splitlines()]

    async def test_public_rooms_are_listed_with_their_players_and_lock(self):
        pw = hashlib.sha256(b'room:hunter').hexdigest()[:16]
        await Client(self.port).hello(f'DFR1 host {BUILD} K7QM4P pub Night Ops')
        await Client(self.port).hello(f'DFR1 host {BUILD} TMV4Q2 pub:{pw} Locked one')
        await Client(self.port).hello(f'DFR1 host {BUILD} QMX7KD priv Hidden')
        await Client(self.port).hello(f'DFR1 host fedcba9876543210 BBBBBB pub Other build')
        await Client(self.port).hello(f'DFR1 join K7QM4P {BUILD} -')
        rooms = await self.listed()
        self.assertEqual(rooms, [['K7QM4P', '2', '9', '0', "Night Ops"], ['TMV4Q2', '1', '9', '1', 'Locked one']])
        self.assertEqual(await self.listed('0000000000000000'), [])
        self.assertIsNone(R.listing('OldHost'))                                    # an older host's name: private
        self.assertIsNone(R.listing('pub:xyz'))
        self.assertEqual(R.listing('priv'), (False, ''))

    async def test_a_password_is_needed_to_join_a_locked_room(self):
        pw = hashlib.sha256(b'room:hunter').hexdigest()[:16]
        await Client(self.port).hello(f'DFR1 host {BUILD} TMV4Q2 priv:{pw} Locked')
        self.assertEqual((await Client(self.port).hello(f'DFR1 join TMV4Q2 {BUILD}'))[3], b'wrong password')
        self.assertEqual((await Client(self.port).hello(f'DFR1 join TMV4Q2 {BUILD} -'))[3], b'wrong password')
        self.assertEqual((await Client(self.port).hello(f'DFR1 join TMV4Q2 {BUILD} 0123456789abcdef'))[3], b'wrong password')
        kind, slot, _, _ = await Client(self.port).hello(f'DFR1 join TMV4Q2 {BUILD} {pw}')
        self.assertEqual((kind, slot), (R.WELCOME, 2))

    async def test_a_list_without_its_cookie_gets_only_a_cookie(self):
        c = Client(self.port)
        await Client(self.port).hello(f'DFR1 host {BUILD} K7QM4P pub Open')
        b = struct.pack('>BBI', R.LIST, 0, 0) + b'abcd' + f'DFR1 list {BUILD}'.encode()
        c.s.send(b + b'\0' * (64 - len(b)))
        kind, _, _, _ = await c.recv()
        self.assertEqual(kind, R.COOKIE)
        c.s.send(b[:20])                                                           # short: no answer at all
        self.assertIsNone(await c.recv(0.3))


if __name__ == '__main__':
    unittest.main()
