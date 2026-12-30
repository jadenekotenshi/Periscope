/* link.c -- see link.h */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <errno.h>
#include <libc.h>
#include <fcntl.h>
#include <netdb.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <netinet/in_systm.h>
#include <netinet/tcp.h>
#include "../core/proto.h"
#include "link.h"

#define PATIENCE 10     /* seconds for the server to answer; the system's own is over a minute */

int link_open(const char *where, const char **why)
{
    struct sockaddr_in a;
    struct sockaddr_in peer;
    struct hostent *h;
    struct timeval tv;
    fd_set set;
    char host[256], *colon;
    int port = PS_PORT, fd, on = 1, n = sizeof peer;

    strncpy(host, where, sizeof host - 1);
    host[sizeof host - 1] = '\0';
    colon = strrchr(host, ':');
    if (colon) {
        *colon = '\0';
        port = atoi(colon + 1);
    }
    memset((char *)&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons(port);
    if (isdigit(host[0])) a.sin_addr.s_addr = inet_addr(host);
    else {
        h = host[0] ? gethostbyname(host) : NULL;
        if (!h) {
            *why = "There is no such host.";
            return -1;
        }
        memcpy((char *)&a.sin_addr, h->h_addr, sizeof a.sin_addr);
    }
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        *why = "The system has no socket left.";
        return -1;
    }
    ioctl(fd, FIONBIO, (char *)&on);
    if (connect(fd, (struct sockaddr *)&a, sizeof a) < 0 && errno == EINPROGRESS) {
        FD_ZERO(&set);
        FD_SET(fd, &set);
        tv.tv_sec = PATIENCE;
        tv.tv_usec = 0;
        select(fd + 1, NULL, &set, NULL, &tv);
    }
    if (getpeername(fd, (struct sockaddr *)&peer, &n) < 0) {
        close(fd);
        *why = "The server does not answer there.";
        return -1;
    }
    on = 0;
    ioctl(fd, FIONBIO, (char *)&on);
    on = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (char *)&on, sizeof on);
    return fd;
}

int link_text(int fd, int type, const unsigned char *head, int nhead, const char *text, int length)
{
    char *b = (char *)malloc(PS_HEADER + nhead + length), *p = b;
    int n = PS_HEADER + nhead + length, k = 0;

    if (!b) return 0;
    ps_header((unsigned char *)b, type, (long)(nhead + length));
    if (nhead) memcpy(b + PS_HEADER, (char *)head, nhead);
    if (length) memcpy(b + PS_HEADER + nhead, text, length);
    while (n > 0) {
        k = write(fd, p, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) break;
        p += k;
        n -= k;
    }
    free(b);
    return n == 0;
}

int link_send(int fd, int type, const unsigned char *body, int length)
{
    return link_text(fd, type, body, length, "", 0);
}
