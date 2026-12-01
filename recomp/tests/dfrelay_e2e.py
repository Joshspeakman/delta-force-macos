#!/usr/bin/env python3
"""The game's side of the Delta Force relay (runtime/win32/df_relay.c) against the real relay (recomp/relay/dfrelay.py)
on this Mac: a host copy and a joiner copy (each on its own port base, as two computers would be) exchange datagrams
over the virtual network through the relay; then a joiner with a wrong code is refused.

  cc -O1 -DDF_EDITION -I runtime -I runtime/win32 -o /tmp/dfrelay_harness tests/dfrelay_harness.c runtime/win32/df_relay.c -pthread
  python3 tests/dfrelay_e2e.py /tmp/dfrelay_harness          (from recomp/)
"""
import os, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))


def free():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]


def main():
    h = os.path.abspath(sys.argv[1]); tmp = tempfile.mkdtemp(prefix='dfrelay-e2e-'); rp = free()
    relay = subprocess.Popen([sys.executable, '-u', os.path.join(HERE, '..', 'relay', 'dfrelay.py'), '--port', str(rp), '--host', '127.0.0.1'],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(0.7)
        base = dict(os.environ, DF_RELAY=f'127.0.0.1:{rp}', DF_RELAY_BUILD='0123456789abcdef')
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
        wrong = subprocess.run([h, 'join'], env=dict(base, DF_ROOM='BBBBBB', W32_NETVIRT_BASE='10000', DF_RELAY_STATUS=f'{tmp}/wrong.txt'),
                               capture_output=True, text=True, timeout=30)
        said = open(f'{tmp}/wrong.txt').read()
        assert wrong.returncode != 0 and 'no such room' in said, said
        print('dfrelay e2e: OK (host copy 1, joiner copy 2, datagrams both ways in order with their virtual addresses, a wrong room refused)')
    finally:
        relay.terminate(); relay.wait(timeout=10)


if __name__ == '__main__':
    main()
