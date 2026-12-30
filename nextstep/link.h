/* link.h -- the connection to the server: sockets, and putting messages together. */
#ifndef LINK_H
#define LINK_H

/* "host" or "host:port".  A connected socket, or -1 with a sentence for the user in *why. */
int  link_open(const char *where, const char **why);
/* 0 if the connection is lost. */
int  link_send(int fd, int type, const unsigned char *body, int length);
/* The same with a few bytes in front of the text. */
int  link_text(int fd, int type, const unsigned char *head, int nhead, const char *text, int length);

#endif
