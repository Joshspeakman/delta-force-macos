#!/usr/bin/env python3
"""dfrelay: the internet relay for Delta Force and Delta Force 2. Every player's game sends out to it (UDP), so nobody
forwards a port or opens a firewall. A host gets a room code; joiners give the code; the relay carries datagrams
between the room's players by player number (the host 1, joiners 2-9). Nothing is parsed past the header.

Wire format (runtime/win32/df_relay.c speaks the same; docs/DF-RELAY.md). Every datagram starts
[u8 type][u8 player][u32 key, big-endian]:
  01 HELLO   client -> relay  key 0, then [u32 cookie][text]: "DFR1 host <build> <CODE|*> <listing> <name>" or
                              "DFR1 join <CODE> <build> <password hash|->"; at least 64 bytes (the client pads it).
                              <listing>: "pub" (in the room list) or "priv" (its code only), then ":<password hash>"
                              when the room has a password (16 hex digits of SHA-256("room:" + password): the relay
                              never sees the password itself). (An older host's <name> in its place: private, none.)
  02 COOKIE  relay -> client  [u32 cookie]: send HELLO again with it (proves the address is the sender's own; a reply
                              is always smaller than the HELLO it answers, so the relay is no use as an amplifier)
  03 WELCOME relay -> client  player = this player's number, key = theirs, then the room's code
  04 DATA    client -> relay  player = to whom, key = the sender's, then [u16 from port][u16 to port][payload]
             relay -> client  player = from whom, key = the receiver's, the same after it
  05 BYE     client -> relay  leaving (the host: the room closes, and every joiner is told)
  06 PING / 07 PONG           keepalive (the same datagram back); a player silent for IDLE seconds is dropped
  09 LIST    client -> relay  key 0, then [u32 cookie]["DFR1 list <build>"], at least 64 bytes: answered with a
                              COOKIE first, as HELLO is; then
  0A ROOMS   relay -> client  the public rooms of that build, a line each: "CODE<TAB>players<TAB>9<TAB>locked 0|1<TAB>
                              name", at most ROOMS_BYTES of them
  08 ERROR   relay -> client  text: "no such room", "room full", "room code in use", "bad room code", "wrong password",
                              "version: ...", "the host left", "too many wrong codes, wait a minute",
                              "relay full, try again later", "the relay is shutting down"

On Edgegap (its ARBITRIUM_* variables set) the relay stops its own deployment after EDGEGAP_IDLE_MINUTES (10) with no
room and nobody on it. On Fly.io (FLY_APP_NAME set) it binds fly-global-services, as Fly's UDP needs. On SIGTERM every
player is sent ERROR "the relay is shutting down" and the relay exits 0.

Usage: dfrelay.py [--port 3568] [--host 0.0.0.0]. Standard library only (Python 3.8+)."""
import argparse
import asyncio
import collections
import hashlib
import hmac
import logging
import os
import secrets
import signal
import struct
import time
import urllib.request

HELLO, COOKIE, WELCOME, DATA, BYE, PING, PONG, ERROR, LIST, ROOMS = range(1, 11)
VERSION = 'DFR1'
ALPHABET = 'BCDFGHJKMPQRTVWXY2346789'            # no vowels (no words), no 0/O, 1/I/L, 5/S: read out loud safely
CODE_LEN = 6
PLAYERS = 9                                      # the host 1, joiners 2-9 (the virtual network's copies)
MAX_ROOMS = 2000
PER_IP_PLAYERS = 32
PER_IP_ROOMS = 4
BAD_JOINS_PER_MIN = 20
IDLE = 30
MIN_HELLO = 64
MAX_DATAGRAM = 4106                              # header 10 + 4096
ROOMS_BYTES = 1100                               # a room list fits one datagram anywhere

log = logging.getLogger('dfrelay')


def canon(code):
    return ''.join(code.split()).upper().replace('-', '')


def valid(code):
    return len(code) == CODE_LEN and all(c in ALPHABET for c in code)


class Player:
    __slots__ = ('addr', 'key', 'room', 'slot', 'heard')

    def __init__(self, addr, key, room, slot):
        self.addr, self.key, self.room, self.slot, self.heard = addr, key, room, slot, time.monotonic()


class Room:
    def __init__(self, code, build, name, public=False, password=''):
        self.code, self.build, self.name, self.players = code, build, name, {}
        self.public, self.password = public, password


def listing(word):
    """A host's <listing> word: (public, password hash), or None when it is an older host's name."""
    kind, _, pw = word.partition(':')
    if kind not in ('pub', 'priv') or (pw and (len(pw) != 16 or any(c not in '0123456789abcdef' for c in pw))):
        return None
    return kind == 'pub', pw


def clean(name):
    return ''.join(c for c in name if c.isprintable() and c != '\t')[:32].strip()


class Relay(asyncio.DatagramProtocol):
    def __init__(self):
        self.secret = secrets.token_bytes(32)
        self.rooms, self.by_key = {}, {}
        self.bad = collections.defaultdict(list)
        self.transport = None
        self.quiet_since = time.monotonic()

    # ---- sending ----
    def send(self, addr, kind, slot, key, body=b''):
        if self.transport:
            self.transport.sendto(struct.pack('>BBI', kind, slot, key) + body, addr)

    def error(self, addr, key, text):
        self.send(addr, ERROR, 0, key, text.encode()[:56])

    # ---- cookies: an HMAC of the address and the minute ----
    def cookie(self, addr, minute):
        return hmac.new(self.secret, f'{addr[0]}:{addr[1]}:{minute}'.encode(), hashlib.sha256).digest()[:4]

    def cookie_ok(self, addr, c):
        m = int(time.time() // 60)
        return any(hmac.compare_digest(c, self.cookie(addr, k)) for k in (m, m - 1))

    def refused(self, ip):
        now = time.monotonic()
        self.bad[ip] = [t for t in self.bad[ip] if now - t < 60]
        return len(self.bad[ip]) >= BAD_JOINS_PER_MIN

    def counts(self, ip):
        players = sum(1 for p in self.by_key.values() if p.addr[0] == ip)
        rooms = sum(1 for r in self.rooms.values() if 1 in r.players and r.players[1].addr[0] == ip)
        return players, rooms

    def new_key(self):
        while True:
            k = secrets.randbits(32)
            if k and k not in self.by_key:
                return k

    # ---- datagrams ----
    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        if len(data) < 6 or len(data) > MAX_DATAGRAM:
            return
        kind, slot, key = struct.unpack_from('>BBI', data)
        if kind == HELLO:
            return self.hello(data, addr)
        if kind == LIST:
            return self.list(data, addr)
        p = self.by_key.get(key)
        if not p:
            return                                      # not a player: nothing is answered
        if p.addr != addr:                              # the player's router moved them: the key says who they are
            p.addr = addr
        p.heard = time.monotonic()
        if kind == DATA and len(data) >= 10:
            to = p.room.players.get(slot)
            if to and to is not p:
                self.send(to.addr, DATA, p.slot, to.key, data[6:])
        elif kind == PING:
            self.send(addr, PONG, 0, key, data[6:][:32])
        elif kind == BYE:
            self.leave(p, 'left')

    def list(self, data, addr):
        if len(data) < MIN_HELLO:
            return
        c = data[6:10]
        if c == b'\0\0\0\0' or not self.cookie_ok(addr, c):
            self.send(addr, COOKIE, 0, 0, self.cookie(addr, int(time.time() // 60)))
            return
        text = data[10:].split(b'\0', 1)[0].decode('utf-8', 'replace').split()
        if len(text) < 3 or text[0] != VERSION or text[1] != 'list':
            return self.error(addr, 0, f'version: this relay speaks {VERSION}')
        body = b''
        for r in sorted(self.rooms.values(), key=lambda r: (-len(r.players), r.name)):
            if not r.public or r.build != text[2][:32] or 1 not in r.players:
                continue
            line = f'{r.code}\t{len(r.players)}\t{PLAYERS}\t{1 if r.password else 0}\t{r.name}\n'.encode()
            if len(body) + len(line) > ROOMS_BYTES:
                break
            body += line
        self.send(addr, ROOMS, 0, 0, body)

    def hello(self, data, addr):
        if len(data) < MIN_HELLO:
            return
        c = data[6:10]
        if c == b'\0\0\0\0' or not self.cookie_ok(addr, c):
            self.send(addr, COOKIE, 0, 0, self.cookie(addr, int(time.time() // 60)))
            return
        text = data[10:].split(b'\0', 1)[0].decode('utf-8', 'replace').split()
        ip = addr[0]
        for p in list(self.by_key.values()):            # the same player again (its WELCOME was lost): the same answer
            if p.addr == addr:
                self.send(addr, WELCOME, p.slot, p.key, p.room.code.encode())
                return
        if len(text) < 3 or text[0] != VERSION:
            return self.error(addr, 0, f'version: this relay speaks {VERSION}')
        players, rooms = self.counts(ip)
        if players >= PER_IP_PLAYERS:
            return self.error(addr, 0, 'relay full, try again later')
        if text[1] == 'host' and len(text) >= 4:
            if len(self.rooms) >= MAX_ROOMS or rooms >= PER_IP_ROOMS:
                return self.error(addr, 0, 'relay full, try again later')
            want = canon(text[3])
            if want == '*':
                want = ''.join(secrets.choice(ALPHABET) for _ in range(CODE_LEN))
                while want in self.rooms:
                    want = ''.join(secrets.choice(ALPHABET) for _ in range(CODE_LEN))
            if not valid(want):
                return self.error(addr, 0, 'bad room code')
            if want in self.rooms:
                self.bad[ip].append(time.monotonic())   # (it shows the code exists)
                return self.error(addr, 0, 'room code in use')
            how = listing(text[4]) if len(text) >= 5 else None
            public, password = how or (False, '')
            room = Room(want, text[2][:32], clean(' '.join(text[5:] if how else text[4:])), public, password)
            self.rooms[want] = room
            self.join(room, 1, addr)
            log.info('%s: hosting %s (%s%s)', ip, want, 'public' if public else 'private', ', password' if password else '')
        elif text[1] == 'join':
            if self.refused(ip):
                return self.error(addr, 0, 'too many wrong codes, wait a minute')
            room = self.rooms.get(canon(text[2]))
            if not room:
                self.bad[ip].append(time.monotonic())
                return self.error(addr, 0, 'no such room')
            if text[3][:32] != room.build:
                return self.error(addr, 0, 'version: the host plays another build of the game')
            if room.password and (len(text) < 5 or not hmac.compare_digest(text[4], room.password)):
                self.bad[ip].append(time.monotonic())
                return self.error(addr, 0, 'wrong password')
            free = [s for s in range(2, PLAYERS + 1) if s not in room.players]
            if not free:
                return self.error(addr, 0, 'room full')
            self.join(room, free[0], addr)
            log.info('%s: joined %s as %d', ip, room.code, free[0])
        else:
            self.error(addr, 0, f'version: this relay speaks {VERSION}')

    def join(self, room, slot, addr):
        p = Player(addr, self.new_key(), room, slot)
        room.players[slot] = p
        self.by_key[p.key] = p
        self.send(addr, WELCOME, slot, p.key, room.code.encode())

    def leave(self, p, why):
        room = p.room
        self.by_key.pop(p.key, None)
        room.players.pop(p.slot, None)
        if p.slot == 1:                                 # the host gone: the room goes, and its joiners are told
            for q in list(room.players.values()):
                self.error(q.addr, q.key, 'the host left')
                self.by_key.pop(q.key, None)
            room.players.clear()
            self.rooms.pop(room.code, None)
            log.info('room %s closed (%s)', room.code, why)

    def sweep(self):
        now = time.monotonic()
        for p in [p for p in self.by_key.values() if now - p.heard > IDLE]:
            if p.key in self.by_key:
                self.leave(p, 'silent')
        if self.by_key:
            self.quiet_since = now

    def shutdown(self):
        for p in list(self.by_key.values()):
            self.error(p.addr, p.key, 'the relay is shutting down')


def edgegap_self_stop():
    url, token = os.environ.get('ARBITRIUM_DELETE_URL'), os.environ.get('ARBITRIUM_DELETE_TOKEN')
    if not url or not token:
        return
    try:
        rq = urllib.request.Request(url, method='DELETE', headers={'Authorization': token})
        with urllib.request.urlopen(rq, timeout=15) as r:
            log.info('self-stop: Edgegap answered %d', r.status)
    except Exception as e:                              # (Edgegap's own time limit still ends it)
        log.info('self-stop failed: %s', e)


async def main():
    ap = argparse.ArgumentParser(description='Delta Force relay')
    ap.add_argument('--port', type=int, default=3568, help='UDP port (default 3568)')
    ap.add_argument('--host', default=None, help='address to bind (default 0.0.0.0; fly-global-services on Fly.io)')
    a = ap.parse_args()
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(message)s')
    host = a.host or ('fly-global-services' if os.environ.get('FLY_APP_NAME') else '0.0.0.0')
    loop = asyncio.get_running_loop()
    relay = Relay()
    transport, _ = await loop.create_datagram_endpoint(lambda: relay, local_addr=(host, a.port))
    log.info('dfrelay on %s:%d (UDP)', host, a.port)
    stop = asyncio.Event()
    for s in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(s, stop.set)
    edgegap = bool(os.environ.get('ARBITRIUM_DELETE_URL'))
    idle_min = float(os.environ.get('EDGEGAP_IDLE_MINUTES', '10'))
    if edgegap:
        log.info('on Edgegap: it stops itself after %g minutes with nobody on it', idle_min)
    while not stop.is_set():
        try:
            await asyncio.wait_for(stop.wait(), timeout=min(2.0, max(0.5, idle_min * 60 / 4)))
        except asyncio.TimeoutError:
            pass
        relay.sweep()
        if edgegap and not relay.by_key and time.monotonic() - relay.quiet_since > idle_min * 60:
            log.info('nobody on it for %g minutes: stopping this deployment', idle_min)
            await loop.run_in_executor(None, edgegap_self_stop)
            edgegap = False
    log.info('SIGTERM: closing')
    relay.shutdown()
    await asyncio.sleep(0.2)
    transport.close()


if __name__ == '__main__':
    asyncio.run(main())
