# Delta Force online through a relay

Both games play online over UDP 3568 (Netsock): the host's router has to forward that port, and the host's firewall
has to let it in. **Online Server** (the launch window's Multiplayer, Online) plays the same games through a relay
instead: every player's game only sends out to it, so nobody opens anything. No relay is built into the app: the
player names one, or uses a group's lobby, or starts one on their own Edgegap account.

## Pieces

| Piece | Where |
|---|---|
| The relay | `recomp/relay/dfrelay.py` (UDP, Python standard library only), with its `Dockerfile`, `fly.toml` and `edgegap.json` |
| The game's side | `recomp/runtime/win32/df_relay.c`, on the virtual network in `winsock.c` (`W32_NETVIRT`) |
| The launch window's rows | `recomp/host/launcher_relay.m` (included by `launcher.m`; the same file as the Diablo II port's), with `edgegap_client.m` |
| Starting one by hand | `scripts/edgegap-deploy`, `scripts/edgegap-stop` (`recomp/relay/edgegap.py`) |
| Building its image for Edgegap | `.github/workflows/edgegap-server.yml`, on a `server-v*` tag |

## Launch window: Multiplayer, Online: Online Server

Only the rows the choice needs are shown (NovaWorld and Router are the game's own online's, and are hidden):

| Row | What it does |
|---|---|
| **Server** | Where the relay is. **Fly.io**: an address (`name.fly.dev`, a bare Fly app name, or `host:port`), yours or a friend's. **Edgegap**: a running Edgegap relay's `host:port`. **Edgegap Lobby**: your group's lobby starts a relay near the host and tells joiners where it is and the room code; nobody needs an Edgegap account. **Your Edgegap**: Play as host starts a relay near you on your own account |
| **Relay** | The relay's address: press it and paste (⌘V) |
| **Lobby** | The lobby's address and passphrase (one sheet). The passphrase stays on this Mac |
| **Edgegap** | Your API token (Edgegap: User Settings, Tokens), and the app and version (`delta-force-relay`, `v1`). The token stays on this Mac |
| **Room** | Host a Room, or Join a Room |
| **Room Code** | Host: your code, made for you (press for a new one); tell friends. Join: the host's code (with a lobby it can stay empty) |
| **Your Relay** | Shown while a relay you started on your account is running: Stop It |

In the game, the host hosts as usual (any connection type: the relay carries them all). A joiner's LAN or NovaWorld
search lists the host's game (Join); in Delta Force, Internet by address takes **127.0.0.1** (the relay's network gives
the host that address on every player's Mac).
Delta Force and Delta Force 2 keep apart (the relay compares the game's executable), and the lobby keeps their groups
apart. A room holds the host and up to eight joiners.

With Your Edgegap, Play shows the relay's address and the room code once it is ready (**Copy and Play** puts both on
the clipboard). When the game ends, the launch window's process (waiting without a window) offers to stop the relay;
Quit in the launch window offers the same. Edgegap bills a relay while it runs; it also stops itself after ten minutes
with nobody on it.

The passphrase and the token are kept in `~/Library/Application Support/Delta Force Launcher/edgegap.json` (Delta Force
2: `Delta Force 2 Launcher`), readable by you alone: never in `launcher.plist`, a log, a crash report or the game's
environment, and outside what the game's sandbox may read. A crash report replaces the relay's and the lobby's
addresses with `(server)`.

## How it works

`winsock.c` already has a virtual network for copies of a game on one computer (`W32_NETVIRT`): copy *k* is 127.0.0.*k*,
and its sockets are bound on 127.0.0.1 at `base + 2000 k + port % 2000`. Netsock answers every peer at that peer's
address on port 3568, so two copies on one computer need two addresses; this gives them those.

The relay carries that network between computers. Each player has a number at the relay: the host 1, joiners 2-9. On
its own computer the host is always copy 1 and a joiner always copy 2, so the game never waits for the relay: from the
game's first network call `df_relay.c` says hello beside it, and a joiner who starts before the host is tried again
every 2 s ("waiting for the host's room") until the room is there. The bridge swaps a joiner's own number with 2 as it
carries datagrams. On each computer the bridge stands in for the other players' copies: a socket bound where copy *j*'s
port *p* would be. A datagram the game sends to 127.0.0.*j*:*p* lands on that
stand-in, goes to the relay for player *j*, and comes out of the stand-in for this copy on player *j*'s computer, into
its game's port. The games see each other at 127.0.0.*j*, exactly as two copies on one Mac, which is how multiplayer
was first tested. With the relay on, the DHT and the router are off.

## Runtime settings (the launch window sets them)

| Variable | Meaning |
|---|---|
| `DF_RELAY` | The relay, `host[:port]` (UDP 3568 when none is given) |
| `DF_ROOM` | `host`, or the room code to join |
| `DF_RELAY_CODE` | Host: the room code to ask for (shown in the launch window before the game starts) |
| `DF_RELAY_BUILD` | The first 16 hex digits of the game executable's SHA-256: the relay keeps different builds apart |
| `DF_RELAY_NAME` | The host's name, for the relay's log |
| `DF_RELAY_STATUS` | A file rewritten with `state=` (connecting, waiting, hosting, joined, error), `room=`, `player=`, `message=` lines (the launch window shows a last error) |
| `W32_NETVIRT_BASE` | Where the virtual network's ports start on this computer (30000; tests on one computer move one copy) |

## Wire protocol (DFR1)

UDP. Every datagram starts `[u8 type][u8 player][u32 key, big-endian]`.

| Type | Name | Direction | Meaning |
|---|---|---|---|
| 01 | HELLO | client → relay | key 0, `[u32 cookie]`, then `DFR1 host <build> <CODE or *> <name>` or `DFR1 join <CODE> <build>`; at least 64 bytes |
| 02 | COOKIE | relay → client | `[u32 cookie]`: send HELLO again with it. Always smaller than the HELLO it answers |
| 03 | WELCOME | relay → client | player = this player's number, key = theirs, then the room's code |
| 04 | DATA | client → relay | player = to whom, key = the sender's, `[u16 from port][u16 to port]`, the datagram |
| 04 | DATA | relay → client | player = from whom, key = the receiver's, the same after it |
| 05 | BYE | client → relay | leaving; the host leaving closes the room, and its joiners are told |
| 06/07 | PING/PONG | both | keepalive every 5 s; a player silent for 30 s is dropped |
| 08 | ERROR | relay → client | `no such room`, `room full`, `room code in use`, `bad room code`, `version: ...`, `the host left`, `too many wrong codes, wait a minute`, `relay full, try again later`, `the relay is shutting down` |

The cookie (an HMAC of the sender's address and the minute) proves a HELLO came from where it says before the relay
keeps anything, and the relay never answers anything else that isn't from a player's key, so it can't be used to send
datagrams at someone else. Limits: per address 32 players and 4 rooms; 20 wrong codes a minute refuse an address for a
minute; 2000 rooms.

## Running the relay

```
python3 recomp/relay/dfrelay.py --port 3568
```

### On Fly.io

From `recomp/relay` (Fly builds the image remotely). `fly.toml` names no app: put your own name in it. Fly's UDP needs
a dedicated IPv4, and the same port inside and outside; the relay binds `fly-global-services` there by itself.

```
flyctl launch --copy-config --no-deploy     # once: creates the app
flyctl deploy --ha=false                    # exactly one machine: rooms live in its memory
flyctl ips allocate-v4                      # once: a dedicated IPv4 (billed monthly)
```

Players use `<app>.fly.dev` (UDP 3568).

### On Edgegap

`recomp/relay/edgegap.json` is the app version: UDP 3568 named `gameport`, restart policy never, at most 12 hours. On
Edgegap the relay stops its own deployment after `EDGEGAP_IDLE_MINUTES` (10) with nobody on it, and on SIGTERM tells
every player and exits 0.

- **Registering the version:** add the repository secrets `EDGEGAP_API_TOKEN`, `EDGEGAP_REGISTRY_USERNAME`,
  `EDGEGAP_REGISTRY_TOKEN` and the variable `EDGEGAP_REGISTRY_PROJECT`, then push a tag such as `server-v1`.
- **From a terminal:** `EDGEGAP_API_TOKEN=... ./scripts/edgegap-deploy [--ip <a player's public IP> ...]` waits until
  it is ready and prints `host:port` and the request id; `./scripts/edgegap-stop <request id>` stops it.
- **From the launch window:** Server: Your Edgegap, or Edgegap Lobby.

## Tests

```
cd recomp/relay && python3 -m unittest test_dfrelay
cd recomp && cc -O1 -DDF_EDITION -I runtime -I runtime/win32 -o /tmp/dfrelay_harness tests/dfrelay_harness.c runtime/win32/df_relay.c -pthread
python3 tests/dfrelay_e2e.py /tmp/dfrelay_harness      # also: a joiner before the host, another build, two joiners
python3 tests/relay_game_test.py --app work/df1/app/DeltaForce --exe work/df1/Df.exe --game <Delta Force folder> --work <scratch>
python3 tests/relay_game_test.py --no-relay ...        # the same two copies on the virtual network alone
```
