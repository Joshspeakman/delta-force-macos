#!/usr/bin/env python3
"""Delta Force through the online relay, two copies on this Mac (test mode: muted, background windows, input in-process):
the relay (recomp/relay/dfrelay.py) on a free UDP port, a host copy that hosts a cooperative game and starts the mission,
and a joiner copy on its own port base (as another computer would be) whose NovaWorld search finds the host's game
through the relay and joins it. Checks the relay's numbers (host 1, joiner 2), datagrams both ways, and writes
screenshots: join/found.png (the session listed), join/later.png (in the mission, "Number of players: 2").

  python3 tests/relay_game_test.py --app work/df1/app/DeltaForce --exe work/df1/Df.exe --game <Delta Force folder> --work <scratch>

Delta Force 1's menus (640x480): accept soldier (318,439), Multiplayer (320,172), Host (320,222) / Play (320,192);
host: Start Hosting, Accept Mission, Start Mission (each 318,439); join: Search (380,104), the first session (450,190),
Join (380,130). The app and the work folder must be given by their real paths (the sandbox reads them by path)."""
import argparse, hashlib, os, socket, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
ap.add_argument('--no-relay', action='store_true', help="the same on the virtual network alone, no relay (W32_NETVIRT 1 and 2): what was there before")
ap.add_argument('--app', required=True); ap.add_argument('--exe', required=True); ap.add_argument('--game', required=True); ap.add_argument('--work', required=True)
a = ap.parse_args()
app, exe, work = (os.path.realpath(p) for p in (a.app, a.exe, a.work))
for d in ('host', 'join'): os.makedirs(os.path.join(work, d), exist_ok=True)


def free():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(('127.0.0.1', 0)); return s.getsockname()[1]


rp = free(); build = hashlib.sha256(open(exe, 'rb').read()).hexdigest()[:16]
relay = subprocess.Popen([sys.executable, '-u', os.path.join(HERE, '..', 'relay', 'dfrelay.py'), '--port', str(rp), '--host', '127.0.0.1'],
                         stdout=open(os.path.join(work, 'relay.log'), 'w'), stderr=subprocess.STDOUT)
procs = []
try:
    time.sleep(0.7)

    def copy(who, base, script, extra, seconds):
        d = os.path.join(work, who)
        env = dict(os.environ, DS_TEST='1', W32_AUDIO_MUTE='1', W32_NETLOG='1', DS_SCRIPT=script.replace('@', d))
        if a.no_relay: env.update(W32_NETVIRT='1' if who == 'host' else '2', DF_NO_P2P='1', DS_NO_PORTMAP='1')
        else: env.update(DF_RELAY=f'127.0.0.1:{rp}', DF_RELAY_BUILD=build, DF_RELAY_STATUS=os.path.join(d, 'status.txt'), W32_NETVIRT_BASE=str(base), **extra)
        p = subprocess.Popen(['timeout', str(seconds), app, '--exe', exe, '--game', a.game, '--data', d], env=env,
                             stdout=open(os.path.join(work, who + '.log'), 'w'), stderr=subprocess.STDOUT)
        procs.append(p); return p

    copy('host', 30000, '600:click:318,439;900:click:320,172;1200:click:320,222;1500:click:318,439;1900:click:318,439;2300:click:318,439;'
                        '3000:shot:@/hosting.png;7000:shot:@/later.png', {'DF_ROOM': 'host', 'DF_RELAY_CODE': 'K7QM4P', 'DF_RELAY_NAME': 'HostMac'}, 180)
    time.sleep(28)                                       # the host in the mission (it opens the session there)
    copy('join', 10000, '600:click:318,439;900:click:320,172;1200:click:320,192;1500:click:380,104;1900:shot:@/found.png;'
                        '2000:click:450,190;2200:click:380,130;2900:shot:@/joined.png;4000:shot:@/later.png', {'DF_ROOM': 'K7QM4P'}, 120)
    later = os.path.join(work, 'join', 'later.png')
    for _ in range(120):
        if os.path.exists(later): break
        time.sleep(1)
    time.sleep(3)
finally:
    for p in procs:
        p.terminate()
    relay.terminate(); relay.wait(timeout=10)

read = lambda f: open(f).read() if os.path.exists(f) else ''
hs = read(os.path.join(work, 'host', 'status.txt')); js = read(os.path.join(work, 'join', 'status.txt'))
hl = open(os.path.join(work, 'host.log'), errors='replace').read(); jl = open(os.path.join(work, 'join.log'), errors='replace').read()
import re
def came_from(log, lo, hi):                              # datagrams that arrived from a copy's port range (winsock.c vreal)
    return sum(1 for m in re.finditer(r'recvfrom \S+ \d+ bytes from 127\.0\.0\.1:(\d+)', log) if lo <= int(m.group(1)) < hi)
from_joiner = came_from(hl, 30000 + 2000 * 2, 30000 + 2000 * 3)          # the joiner, copy 2, on the host's Mac
from_host = came_from(jl, (30000 if a.no_relay else 10000) + 2000 * 1, (30000 if a.no_relay else 10000) + 2000 * 2)   # the host, copy 1, on the joiner's
relayed = a.no_relay or ('state=hosting' in hs and 'player=1' in hs and 'state=joined' in js and 'player=2' in js)
ok = relayed and from_joiner >= 50 and from_host >= 50 and os.path.exists(later)
print('%s game test: %s (host %s, joiner %s; datagrams from the joiner %d, from the host %d); screenshots in %s' % (
    'virtual network' if a.no_relay else 'relay', 'OK' if ok else 'FAILED', 'copy 1' if a.no_relay else 'player 1' if 'player=1' in hs else hs.strip(),
    'copy 2' if a.no_relay else 'player 2' if 'player=2' in js else js.strip(), from_joiner, from_host, work))
sys.exit(0 if ok else 1)
