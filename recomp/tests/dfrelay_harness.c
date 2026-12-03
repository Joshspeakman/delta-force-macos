/* df_relay.c on its own (tests/dfrelay_e2e.py runs it), with winsock.c's virtual-network mapping copied here:
 *   host:  this copy's "game" is a UDP socket on its port 3568 that answers each datagram in upper case, to the sender
 *   join:  the "game" sends lines from its port 3568 to the host (127.0.0.1:3568 on the virtual network) and checks the
 *          answers come back in order, from the host's copy and port */
#include <arpa/inet.h>
#include <ctype.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
int dfrelay_copy(void);
static int base(void) { const char *e = getenv("W32_NETVIRT_BASE"); return e ? atoi(e) : 30000; }
uint16_t w32_netvirt_real(int k, uint16_t vport) { return (uint16_t)(base() + 2000 * k + vport % 2000); }
int w32_netvirt_vport(uint16_t real, int *k, uint16_t *vport)
{
    if (real < base() + 2000 || real >= base() + 20000) return 0;
    *k = (real - base()) / 2000; uint16_t low = (uint16_t)((real - base()) % 2000); *vport = low == 1568 ? 3568 : low; return 1;
}
static int game_socket(int own)
{
    int s = socket(AF_INET, SOCK_DGRAM, 0); struct sockaddr_in a; memset(&a, 0, sizeof a);
    a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); a.sin_port = htons(w32_netvirt_real(own, 3568));
    if (bind(s, (struct sockaddr *)&a, sizeof a)) { perror("bind"); exit(1); }
    return s;
}
int main(int argc, char **argv)
{
    int own = dfrelay_copy();
    printf("%s: copy %d here\n", argv[1], own); fflush(stdout);
    if (!own) return 1;
    int s = game_socket(own); char b[2048];
    if (!strcmp(argv[1], "host")) {
        time_t end = time(0) + atoi(argv[2]);
        struct timeval tv = {1, 0}; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
        while (time(0) < end) {
            struct sockaddr_in f; socklen_t fl = sizeof f; ssize_t n = recvfrom(s, b, sizeof b, 0, (struct sockaddr *)&f, &fl);
            if (n <= 0) continue;
            int k; uint16_t vp; if (!w32_netvirt_vport(ntohs(f.sin_port), &k, &vp)) continue;
            for (ssize_t i = 0; i < n; i++) b[i] = (char)toupper((unsigned char)b[i]);
            sendto(s, b, (size_t)n, 0, (struct sockaddr *)&f, fl);
            printf("host: %zd bytes from copy %d port %u\n", n, k, vp); fflush(stdout);
        }
        return 0;
    }
    for (int w = 0; w < 300 && getenv("DF_RELAY_STATUS"); w++) {   /* the room joined (a joiner may start before the host) */
        FILE *f = fopen(getenv("DF_RELAY_STATUS"), "r"); char st[256] = ""; if (f) { size_t r = fread(st, 1, sizeof st - 1, f); st[r] = 0; fclose(f); }
        if (strstr(st, "state=joined")) break;
        if (strstr(st, "state=error")) { printf("join: %s", st); return 1; }
        usleep(100000);
    }
    struct sockaddr_in to; memset(&to, 0, sizeof to); to.sin_family = AF_INET; to.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    to.sin_port = htons(w32_netvirt_real(1, 3568));
    struct timeval tv = {2, 0}; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    int good = 0;
    for (int i = 0; i < 50; i++) {
        char line[64]; int ln = snprintf(line, sizeof line, "datagram %d from the joiner", i);
        sendto(s, line, (size_t)ln, 0, (struct sockaddr *)&to, sizeof to);
        struct sockaddr_in f; socklen_t fl = sizeof f; ssize_t n = recvfrom(s, b, sizeof b, 0, (struct sockaddr *)&f, &fl);
        int k = 0; uint16_t vp = 0;
        if (n == ln && w32_netvirt_vport(ntohs(f.sin_port), &k, &vp) && k == 1 && vp == 3568) {
            int same = 1; for (int j = 0; j < ln; j++) if (b[j] != toupper((unsigned char)line[j])) same = 0;
            good += same;
        }
    }
    printf("join: %d of 50 answered in order, from the host (copy 1, port 3568)\n", good); fflush(stdout);
    return good >= 48 ? 0 : 1;
}
