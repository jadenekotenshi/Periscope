# Periscope

A web browser for NeXTSTEP 3.3 and OPENSTEP 4.2 whose pages are drawn by WebKit on a Mac.

![Wikipedia on OPENSTEP 4.2](docs/openstep42.png)
![and on NeXTSTEP 3.3, in four greys](docs/nextstep33.png)

The window, buttons, scrollers, menus and pasteboard are the Application Kit's. The page is a picture, which the server
`periscoped` on the Mac keeps up to date over TCP, sending only what changed, in the pixels the NeXT's screen can show.
Nothing in it depends on a particular emulator.

## Use

On the Mac (needs Xcode's command line tools; nothing else is downloaded):

    make
    build/periscoped

In the NeXT machine, unpack `Periscope-0.1-NS33-NIHS.tar.gz` from the [releases page](https://github.com/jadenekotenshi/Periscope/releases) into `/LocalApps` or `~/Apps` and open it. The same
program serves both systems. It connects to 10.0.2.2, which is the Mac for an emulator with user networking;
Info > Server... changes that. It has code for NeXT, Intel, HP PA-RISC and SPARC. To build it yourself, on NeXTSTEP 3.3 with the Developer packages:

    make -f Makefile.nextstep fat

For a real machine or a bridged emulator, the server must wait on the network, and be told who may connect:

    build/periscoped --listen 0.0.0.0 --allow 192.168.1.20

**The connection is not encrypted**, passwords typed into pages included. Whoever may connect browses as this Mac: with
the cookies of earlier sessions, and with access to web servers on the Mac and its network. The Mac's files are not reachable.

Settings, with `dwrite Periscope NAME VALUE`: `Server` (host or host:port), `Home` (page to open at the start), `Pixels`
(1 four greys, 2 12-bit colour, 3 24-bit colour, 4 256 greys; 0, the default, asks the screen), `Verbose` (print key codes).

Keys: Command-l goes to the address, Command-[ and ] back and forward, Command-r and . reload and stop. Alternate with
the up and down arrows is Page Up and Page Down. A mouse wheel works if WheelMouse is running.

## Limits of this version

- One window, no tabs, bookmarks, downloads, uploads, printing, `prompt()` or sites that ask for a password in a panel.
- A list or frame that scrolls inside the page only scrolls with the keys, after a click in it, not with the scrollers.
- Dates and colours must be typed, as their pickers would open on the Mac.
- Video is shown as fast as pictures arrive, which is not fast. Sound comes out of the Mac.
- Characters that NeXT's fonts lack are lost in titles, menus and copied text, not in the page.
- Three WebKit methods that are not public are used if they are there: without them hidden pages slow down, and links do
  not react to the pointer.

## Tested

2026-12-29, in lemu PCs: NeXTSTEP 3.3 (four greys) and OPENSTEP 4.2 (24-bit, and 12-bit pixels on that screen). Holding
the scroller's arrow on a long Wikipedia page in 24 bits gave about 12 pictures a second. The
packaged app also ran in emulated machines on HPPA and SPARC (NeXTSTEP 3.3, 24 bits) and on m68k (NeXTSTEP 3.3 and OPENSTEP 4.2,
12 bits): page, typing, menu, question, scrolling, links, resizing, copy and paste, and Wikipedia.

lemu's NeXTstation Turbo loses its whole network under steady traffic, and the page then stops moving. It is a bug of lemu, not of
Periscope: a "clear complete" of the receive DMA took away an interrupt. [lemu PR 168](https://github.com/tenox7/lemu/pull/168) fixes it; without that,
only a restart of the emulated machine helps. HPPA and SPARC do not have it.

Not tried: real machines, a slow network, `--listen` with another machine.

`make test` runs the tests of the protocol, of the pictures, and of the server with a scripted client.

## Parts

    core/proto.h      the protocol, and why; core/proto.c is shared by both sides
    nextstep/         the client
    server/           main.m: WebKit and the connection; pixels.c: pictures; page.js: runs in the pages
    tests/, tools/    tests; the generator of the icon

## Licence

MIT, see [LICENSE](LICENSE).
