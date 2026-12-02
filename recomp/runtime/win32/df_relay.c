/* Delta Force online through a relay (recomp/relay/dfrelay.py; the protocol is in docs/DF-RELAY.md). The games talk over
 * UDP (Netsock, port 3568), which needs the host's router forwarded; through the relay every player's game only sends
 * out, so nobody opens anything.
 *
 * It carries the virtual network winsock.c already has for copies on one computer (W32_NETVIRT: copy k is 127.0.0.k,
 * its sockets bound on 127.0.0.1 at base + 2000 k + port % 2000) between computers: the relay gives each player a copy
 * number (the host 1, joiners 2-9), and this bridge stands in, on each computer, for the other players' copies. A
 * datagram the game sends to 127.0.0.j:p lands on a bridge socket bound where copy j's port p would be; the bridge
 * sends it to the relay for player j, whose bridge hands it to its game from a socket where this copy's sending port
 * would be. The game sees the others at 127.0.0.j exactly as on one computer, so its LAN search finds the host
 * (127.0.0.1) and Internet's address box takes 127.0.0.1.
 *
 * On with DF_RELAY=<relay host[:port]> and DF_ROOM=host|<room code> (the launch window sets them, with DF_RELAY_CODE,
 * DF_RELAY_BUILD, DF_RELAY_NAME, DF_RELAY_PUBLIC, DF_RELAY_PASS and DF_RELAY_STATUS, as the other ports' relay.c). On its own computer the host is
 * always copy 1 and a joiner always copy 2, so the game never waits for the relay: the handshake runs beside it, a
 * joiner's tried again until the host's room is there ("waiting for the host's room"), and the bridge swaps a joiner's
 * own number at the relay with 2 as it carries datagrams. The DHT and the router are off. */
#include "edition.h"
#include <stdint.h>
#ifdef DF_EDITION
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

enum { R_HELLO = 1, R_COOKIE, R_WELCOME, R_DATA, R_BYE, R_PING, R_PONG, R_ERROR };
enum { MAX_PAYLOAD = 4096, PING_S = 5, IDLE_S = 30, LOCALS = 64, TRIES = 6 };

/* winsock.c: the virtual network's port mapping */
uint16_t w32_netvirt_real(int k, uint16_t vport);
int w32_netvirt_vport(uint16_t real, int *k, uint16_t *vport);

static const char *cfg(const char *n) { const char *v = getenv(n); return v && *v ? v : 0; }
int dfrelay_on(void) { static int on = -1; if (on < 0) on = cfg("DF_RELAY") && cfg("DF_ROOM"); return on; }
static int hosting(void) { return dfrelay_on() && !strcasecmp(cfg("DF_ROOM"), "host"); }
static double now_s(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (double)t.tv_sec + t.tv_nsec * 1e-9; }

/* the launch window's view: DF_RELAY_STATUS rewritten whole (key=value lines), and the same on stderr */
static void status(const char *fmt, ...)
{
    static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
    char s[512]; va_list ap; va_start(ap, fmt); vsnprintf(s, sizeof s, fmt, ap); va_end(ap);
    pthread_mutex_lock(&m);
    fprintf(stderr, "dfrelay: %s", s);
    const char *path = cfg("DF_RELAY_STATUS");
    if (path) { char tmp[1024]; snprintf(tmp, sizeof tmp, "%s.tmp", path); FILE *f = fopen(tmp, "w"); if (f) { fputs(s, f); fclose(f); rename(tmp, path); } }
    pthread_mutex_unlock(&m);
}

static int rfd = -1;                                    /* the relay (a connected UDP socket) */
static int own;                                         /* this player's number at the relay: 1 the host, 2-9 a joiner (0: not yet) */
/* a player's number at the relay <-> their copy on this computer: a joiner is copy 2 here, so its own number and 2
 * trade places (a swap: the same both ways); the host's numbers are the relay's */
static int swap_own(int n) { return own <= 2 ? n : n == own ? 2 : n == 2 ? own : n; }
static uint32_t key;                                    /* this player's key at the relay (every datagram carries it) */
static char room[16];
static struct { int fd; int k; uint16_t vport; } L[LOCALS];   /* stand-ins: copy k's port vport, bound where it would be */
/* the games' own ports: Netsock answers every peer at its port 3568 whatever port it wrote from, so each player's are
 * stood in for as soon as that player is heard from (and, on a joiner, the host's from the start) */
static const uint16_t GAME_PORTS[] = {3568, 19010, 19011};
static int seen[10];
static int nl;
static pthread_mutex_t l_lock = PTHREAD_MUTEX_INITIALIZER;

static void put32(uint8_t *p, uint32_t v) { p[0] = (uint8_t)(v >> 24); p[1] = (uint8_t)(v >> 16); p[2] = (uint8_t)(v >> 8); p[3] = (uint8_t)v; }
static uint32_t get32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)(v >> 8); p[1] = (uint8_t)v; }
static uint16_t get16(const uint8_t *p) { return (uint16_t)(p[0] << 8 | p[1]); }

/* a stand-in for copy k's port vport (made the first time it is wanted); its fd, or -1 */
static int local_for(int k, uint16_t vport)
{
    pthread_mutex_lock(&l_lock);
    for (int i = 0; i < nl; i++) if (L[i].k == k && L[i].vport == vport) { int fd = L[i].fd; pthread_mutex_unlock(&l_lock); return fd; }
    int fd = -1;
    if (nl < LOCALS && (fd = socket(AF_INET, SOCK_DGRAM, 0)) >= 0) {
        fcntl(fd, F_SETFD, FD_CLOEXEC); fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
        struct sockaddr_in a; memset(&a, 0, sizeof a); a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        a.sin_port = htons(w32_netvirt_real(k, vport));
        if (bind(fd, (struct sockaddr *)&a, sizeof a)) { fprintf(stderr, "dfrelay: can't stand in for 127.0.0.%d:%u (port %u: %s)\n", k, vport, ntohs(a.sin_port), strerror(errno)); close(fd); fd = -1; }
        else { L[nl].fd = fd; L[nl].k = k; L[nl].vport = vport; nl++; }
    }
    pthread_mutex_unlock(&l_lock);
    return fd;
}

static void send_ctl(int type, int slot, const void *body, size_t n)
{
    uint8_t b[8 + 512]; if (n > 512) n = 512;
    b[0] = (uint8_t)type; b[1] = (uint8_t)slot; put32(b + 2, key); if (n) memcpy(b + 6, body, n);
    send(rfd, b, 6 + n, 0);
}

/* the bridge: the relay one way, the stand-ins the other */
static void *bridge(void *arg)
{
    (void)arg; double heard = now_s(), pinged = 0; int lost = 0;
    uint8_t buf[12 + MAX_PAYLOAD];
    for (;;) {
        struct pollfd pf[1 + LOCALS]; int who[1 + LOCALS], np = 0;
        pf[np].fd = rfd; pf[np].events = POLLIN; who[np++] = -1;
        pthread_mutex_lock(&l_lock); for (int i = 0; i < nl; i++) { pf[np].fd = L[i].fd; pf[np].events = POLLIN; who[np++] = i; } pthread_mutex_unlock(&l_lock);
        int got = poll(pf, (nfds_t)np, 250);
        double t = now_s();
        if (got > 0) for (int p = 0; p < np; p++) {
            if (!(pf[p].revents & POLLIN)) continue;
            if (who[p] < 0) {                                    /* from the relay */
                ssize_t n = recv(rfd, buf, sizeof buf, 0);
                if (n < 6 || get32(buf + 2) != key) continue;   /* not ours */
                heard = t; if (lost) { lost = 0; status("state=%s\nroom=%s\n", hosting() ? "hosting" : "joined", room); }
                if (buf[0] == R_DATA && n >= 10) {
                    int from = buf[1]; uint16_t sv = get16(buf + 6), dv = get16(buf + 8);
                    if (from < 1 || from > 9 || from == own) continue;
                    int copy = swap_own(from), me = hosting() ? 1 : 2;              /* (their copy, and this one, here) */
                    if (!seen[copy]) { seen[copy] = 1; for (int g = 0; g < 3; g++) local_for(copy, GAME_PORTS[g]); }
                    int fd = local_for(copy, sv); if (fd < 0) continue;
                    struct sockaddr_in to; memset(&to, 0, sizeof to); to.sin_family = AF_INET; to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
                    to.sin_port = htons(w32_netvirt_real(me, dv));                      /* this copy's own port dv */
                    sendto(fd, buf + 10, (size_t)n - 10, 0, (struct sockaddr *)&to, sizeof to);
                } else if (buf[0] == R_ERROR) {
                    status("state=error\nroom=%s\nmessage=%.*s\n", room, (int)(n - 6 > 200 ? 200 : n - 6), (char *)buf + 6);
                }
                continue;
            }
            int i = who[p]; pthread_mutex_lock(&l_lock); int fd = L[i].fd, k = L[i].k; uint16_t dv = L[i].vport; pthread_mutex_unlock(&l_lock);
            struct sockaddr_in from; socklen_t fl = sizeof from;
            ssize_t n = recvfrom(fd, buf + 10, MAX_PAYLOAD, 0, (struct sockaddr *)&from, &fl);
            int fk = 0; uint16_t sv = 0;
            if (n < 0 || from.sin_addr.s_addr != htonl(INADDR_LOOPBACK) || !w32_netvirt_vport(ntohs(from.sin_port), &fk, &sv) || fk != (hosting() ? 1 : 2)) continue;   /* this copy's game only */
            buf[0] = R_DATA; buf[1] = (uint8_t)swap_own(k); put32(buf + 2, key); put16(buf + 6, sv); put16(buf + 8, dv);
            send(rfd, buf, 10 + (size_t)n, 0);
        }
        if (t - pinged >= PING_S) { pinged = t; send_ctl(R_PING, 0, 0, 0); }
        if (!lost && t - heard > IDLE_S) { lost = 1; status("state=error\nroom=%s\nmessage=the relay stopped answering\n", room); }
    }
    return 0;
}

/* the relay: "host[:port]" (3568 by default), a connected UDP socket */
static int dial(char *why, size_t cap)
{
    char host[256], port[16] = "3568"; snprintf(host, sizeof host, "%s", cfg("DF_RELAY"));
    char *colon = strrchr(host, ':'); if (colon) { snprintf(port, sizeof port, "%s", colon + 1); *colon = 0; }
    struct addrinfo hint, *res = 0; memset(&hint, 0, sizeof hint); hint.ai_family = AF_INET; hint.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo(host, port, &hint, &res) || !res) { snprintf(why, cap, "can't find the relay %s", host); return -1; }
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s >= 0 && connect(s, res->ai_addr, res->ai_addrlen)) { close(s); s = -1; }
    freeaddrinfo(res);
    if (s < 0) { snprintf(why, cap, "can't reach the relay %s:%s", host, port); return -1; }
    fcntl(s, F_SETFD, FD_CLOEXEC);
    return s;
}
/* one request, answered within a second, tried TRIES times; the answer's length, or -1 */
static ssize_t ask(const uint8_t *req, size_t n, uint8_t *ans, size_t cap, int want)
{
    for (int t = 0; t < TRIES; t++) {
        send(rfd, req, n, 0);
        double until = now_s() + 1.0;
        for (;;) {
            int ms = (int)((until - now_s()) * 1000); if (ms <= 0) break;
            struct pollfd p = {rfd, POLLIN, 0};
            if (poll(&p, 1, ms) <= 0) break;
            ssize_t got = recv(rfd, ans, cap, 0);
            if (got >= 6 && (ans[0] == want || ans[0] == R_ERROR)) return got;
        }
    }
    return -1;
}
/* the handshake, beside the game: dialled again while the relay can't be reached, and a joiner's tried again every 2 s
 * while the host's room isn't there yet; then the bridge. Any other refusal (a code in use, another build, a full
 * room) is said in the status file and ends it: the game plays on, offline. */
static void *handshake(void *arg)
{
    (void)arg; char why[300]; uint8_t req[200], ans[600]; int said_wait = 0; ssize_t n = -1;
    status("state=connecting\n");
    while ((rfd = dial(why, sizeof why)) < 0) { status("state=error\nmessage=%s\n", why); sleep(5); }
    char hello[118];                                   /* (the HELLO is 128 bytes: 10 of header and cookie, then this) */
    const char *build = cfg("DF_RELAY_BUILD") ? cfg("DF_RELAY_BUILD") : "unknown", *pass = cfg("DF_RELAY_PASS");
    /* a host's listing: "pub" (in the relay's room list) or "priv" (its code only), and ":<password hash>" when the
     * room has a password; then the room's name. A joiner gives the hash of the password it was told, or "-". */
    if (hosting()) snprintf(hello, sizeof hello, "DFR1 host %s %s %s%s%s %.32s", build, cfg("DF_RELAY_CODE") ? cfg("DF_RELAY_CODE") : "*",
                            cfg("DF_RELAY_PUBLIC") ? "pub" : "priv", pass ? ":" : "", pass ? pass : "", cfg("DF_RELAY_NAME") ? cfg("DF_RELAY_NAME") : "player");
    else snprintf(hello, sizeof hello, "DFR1 join %s %s %s", cfg("DF_ROOM"), build, pass ? pass : "-");
    for (;;) {
        /* HELLO: [1][0][key 0][cookie][text], padded to 128 bytes (the relay answers it with less) */
        memset(req, 0, sizeof req); req[0] = R_HELLO; memcpy(req + 10, hello, strlen(hello));
        n = ask(req, 128, ans, sizeof ans, R_COOKIE);
        if (n >= 10 && ans[0] == R_COOKIE) { memcpy(req + 6, ans + 6, 4); n = ask(req, 128, ans, sizeof ans, R_WELCOME); }
        if (n < 0) { status("state=error\nmessage=the relay did not answer\n"); sleep(3); continue; }
        if (ans[0] == R_ERROR) {
            char msg[201]; snprintf(msg, sizeof msg, "%.*s", (int)(n - 6 > 200 ? 200 : n - 6), (char *)ans + 6);
            if (!hosting() && !strcmp(msg, "no such room")) {           /* the host isn't in yet: asked again */
                if (!said_wait++) status("state=waiting\nroom=%s\nmessage=waiting for the host's room\n", cfg("DF_ROOM"));
                sleep(2); continue;
            }
            status("state=error\nroom=%s\nmessage=%s\n", hosting() ? "" : cfg("DF_ROOM"), msg); close(rfd); rfd = -1; return 0;
        }
        if (ans[0] != R_WELCOME || n < 6 || ans[1] < 1 || ans[1] > 9) { status("state=error\nmessage=bad data from the relay\n"); sleep(3); continue; }
        break;
    }
    key = get32(ans + 2); snprintf(room, sizeof room, "%.*s", (int)(n - 6 > 15 ? 15 : n - 6), (char *)ans + 6);
    own = ans[1];
    void dfrelay_bye(void); atexit(dfrelay_bye);
    status("state=%s\nroom=%s\nplayer=%d\n", hosting() ? "hosting" : "joined", room, own);
    return bridge(0);
}
/* the relay's part, started once: a joiner's stand-ins for the host's game ports at once (the game may search before
 * the handshake is done: those datagrams wait in them), then the handshake and the bridge in a thread of their own */
static void start(void)
{
    if (!hosting()) { seen[1] = 1; for (int g = 0; g < 3; g++) local_for(1, GAME_PORTS[g]); }
    pthread_t th; if (pthread_create(&th, 0, handshake, 0)) { status("state=error\nmessage=out of threads\n"); return; }
    pthread_detach(th);
}
/* winsock.c (w32_netvirt), once: this copy's number here (the host 1, a joiner 2), at once; the relay's part starts beside
 * the game. 0: no relay. */
int dfrelay_copy(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    if (!dfrelay_on()) return 0;
    pthread_once(&once, start);
    return hosting() ? 1 : 2;
}
/* the game ending: the relay told, so the room (or this place in it) goes at once */
void dfrelay_bye(void) { if (rfd >= 0 && own) send_ctl(R_BYE, 0, 0, 0); }
#else
int dfrelay_on(void) { return 0; }                     /* the other games built from this runtime: no relay */
int dfrelay_copy(void) { return 0; }
void dfrelay_bye(void) {}
#endif
