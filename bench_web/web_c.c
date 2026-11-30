/* web_c.c -- the C reference for the Vylog HTTP benchmark.
 *
 * Deliberately the same shape as web_ka.vy: one thread, one connection at
 * a time, a fixed response, no request parsing beyond "recv says there is
 * something". The only thing being compared is how fast the loop can turn
 * accept -> recv -> send.
 *
 * Build:
 *   gcc -O2 -o bench_web/web_c.exe bench_web/web_c.c -lws2_32
 */
#include <winsock2.h>
#include <ws2tcpip.h>
#include <stdio.h>
#include <string.h>

/* Must match web_ka.vy byte for byte, otherwise the client's framing
 * check ("\r\n\r\nhi") would pass for one server and not the other. */
static const char RESP[] =
    "HTTP/1.1 200 OK\r\n"
    "Content-Length: 2\r\n"
    "Connection: keep-alive\r\n"
    "\r\n"
    "hi";
static const int RESP_LEN = (int)(sizeof(RESP) - 1);

int main(int argc, char **argv)
{
    int port = (argc > 1) ? atoi(argv[1]) : 8083;
    int conns = (argc > 2) ? atoi(argv[2]) : 4096;

    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        fprintf(stderr, "WSAStartup failed\n");
        return 1;
    }

    SOCKET srv = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (srv == INVALID_SOCKET) {
        fprintf(stderr, "socket failed %d\n", WSAGetLastError());
        return 1;
    }

    struct sockaddr_in sa;
    memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET;
    sa.sin_addr.s_addr = INADDR_ANY;
    sa.sin_port = htons((u_short)port);
    if (bind(srv, (struct sockaddr *)&sa, sizeof sa) == SOCKET_ERROR) {
        fprintf(stderr, "bind failed %d\n", WSAGetLastError());
        return 1;
    }
    if (listen(srv, 128) == SOCKET_ERROR) {
        fprintf(stderr, "listen failed %d\n", WSAGetLastError());
        return 1;
    }

    long long total = 0;
    char buf[8192];

    for (int w = 0; w < conns; w++) {
        SOCKET c = accept(srv, NULL, NULL);
        if (c == INVALID_SOCKET)
            continue;
        for (;;) {
            int n = recv(c, buf, (int)sizeof buf, 0);
            if (n <= 0)
                break;
            if (send(c, RESP, RESP_LEN, 0) == SOCKET_ERROR)
                break;
            total++;
        }
        closesocket(c);
    }

    printf("%lld\n", total);
    closesocket(srv);
    WSACleanup();
    return 0;
}
