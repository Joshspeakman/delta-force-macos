#!/usr/bin/env python3
"""The game's side of the Delta Force relay (runtime/win32/df_relay.c) against the real relay (recomp/relay/dfrelay.py)
on this Mac: a host copy and a joiner copy (each on its own port base, as two computers would be) exchange datagrams
over the virtual network through the relay; then a joiner with a wrong code is refused.

  cc -O1 -DDF_EDITION -I runtime -I runtime/win32 -o /tmp/dfrelay_harness tests/dfrelay_harness.c runtime/win32/df_relay.c -pthread
  python3 tests/dfrelay_e2e.py /tmp/dfrelay_harness          (from recomp/)
  RELAY_E2E_ADDR=host:port python3 tests/dfrelay_e2e.py ...  (against a running relay instead, e.g. one on Edgegap)
"""
import os, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))


def free():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def main():
    h = os.path.abspath(sys.argv[1]); tmp = tempfile.mkdtemp(prefix='dfrelay-e2e-'); rp = free()
    remote = os.environ.get('RELAY_E2E_ADDR', '').strip()
    relay = None if remote else subprocess.Popen([sys.executable, '-u', os.path.join(HERE, '..', 'relay', 'dfrelay.py'), '--port', str(rp), '--host', '127.0.0.1'],
                                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(0.7)
        base = dict(os.environ, DF_RELAY=remote or f'127.0.0.1:{rp}', DF_RELAY_BUILD='0123456789abcdef')
        host = subprocess.Popen([h, 'host', '10'], env=dict(base, DF_ROOM='host', DF_RELAY_CODE='K7QM4P', DF_RELAY_NAME='Tester',
                                                            W32_NETVIRT_BASE='30000', DF_RELAY_STATUS=f'{tmp}/host.txt'),
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        time.sleep(1.0)
        st = open(f'{tmp}/host.txt').read()
        assert 'state=hosting' in st and 'room=K7QM4P' in st and 'player=1' in st, st
        join = subprocess.run([h, 'join'], env=dict(base, DF_ROOM='k7q-m4p', W32_NETVIRT_BASE='10000', DF_RELAY_STATUS=f'{tmp}/join.txt'),
                              capture_output=True, text=True, timeout=60)
        print(join.stdout, end='')
        assert join.returncode == 0, join.stdout + join.stderr
        assert 'player=2' in open(f'{tmp}/join.txt').read()
        out, _ = host.communicate(timeout=30)
        assert 'host: copy 1' in out and 'from copy 2 port 3568' in out, out
        # a joiner first: it waits for the host's room, then plays (here the host comes 4 s later, another room)
        early = subprocess.Popen([h, 'join'], env=dict(base, DF_ROOM='TMV4Q2', W32_NETVIRT_BASE='10000', DF_RELAY_STATUS=f'{tmp}/early.txt'),
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        time.sleep(4)
        assert 'state=waiting' in open(f'{tmp}/early.txt').read()
        late = subprocess.Popen([h, 'host', '12'], env=dict(base, DF_ROOM='host', DF_RELAY_CODE='TMV4Q2', DF_RELAY_NAME='Late',
                                                            W32_NETVIRT_BASE='30000', DF_RELAY_STATUS=f'{tmp}/late.txt'), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        out, _ = early.communicate(timeout=60)
        print(out, end='')
        assert early.returncode == 0 and 'player=2' in open(f'{tmp}/early.txt').read(), out
        late.terminate()
        # a code that is wrong for good: the joiner waits too (the host may yet come), saying so
        wrong = subprocess.Popen([h, 'join'], env=dict(base, DF_ROOM='BBBBBB', W32_NETVIRT_BASE='10000', DF_RELAY_STATUS=f'{tmp}/wrong.txt'),
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(3)
        said = open(f'{tmp}/wrong.txt').read()
        wrong.terminate()
        assert 'waiting for the host' in said, said
        bad = subprocess.run([h, 'join'], env=dict(base, DF_ROOM='TMV4Q2', DF_RELAY_BUILD='1111111111111111', W32_NETVIRT_BASE='10000',
                                                    DF_RELAY_STATUS=f'{tmp}/bad.txt'), capture_output=True, text=True, timeout=30)
        assert bad.returncode != 0 and 'version' in open(f'{tmp}/bad.txt').read()
        # two joiners at once (players 2 and 3 at the relay, each copy 2 on its own computer)
        host3 = subprocess.Popen([h, 'host', '15'], env=dict(base, DF_ROOM='host', DF_RELAY_CODE='QMX7KD', W32_NETVIRT_BASE='30000',
                                                             DF_RELAY_STATUS=f'{tmp}/h3.txt'), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        time.sleep(1)
        js = [subprocess.Popen([h, 'join'], env=dict(base, DF_ROOM='QMX7KD', W32_NETVIRT_BASE=b, DF_RELAY_STATUS=f'{tmp}/j{b}.txt'),
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) for b in ('10000', '5000')]
        outs = [j.communicate(timeout=60)[0] for j in js]
        print(''.join(outs), end='')
        assert all(j.returncode == 0 for j in js), outs
        players = sorted(open(f'{tmp}/j{b}.txt').read().split('player=')[1].strip() for b in ('10000', '5000'))
        assert players == ['2', '3'], players
        hout, _ = host3.communicate(timeout=30)
        assert 'from copy 2 port 3568' in hout and 'from copy 3 port 3568' in hout, hout
        print('dfrelay e2e: OK (host copy 1, joiner copy 2, datagrams both ways in order with their virtual addresses; a joiner before the host waits, then plays; an unknown room waits; another build refused; two joiners at once)')
    finally:
        if relay: relay.terminate(); relay.wait(timeout=10)


if __name__ == '__main__':
    main()
