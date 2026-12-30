# Periscope on the Mac: the server, and the tests that need no NeXT.
#
#   make            build/periscoped
#   make test       the tests
#
# The client for NeXTSTEP is built there, with Makefile.nextstep.
CFLAGS = -O2 -Wall -Wextra -Wno-unused-parameter
SAN    = -g -fsanitize=address,undefined
CORE   = core/proto.c core/proto.h
PIXELS = server/pixels.c server/pixels.h

all: build/periscoped

build:
	mkdir -p build

# The page's script goes into the program as a string.
build/page.h: server/page.js | build
	python3 -c 'import json,sys; print("#define PAGE_JS", json.dumps(open(sys.argv[1]).read()))' server/page.js > $@

build/periscoped: server/main.m build/page.h $(PIXELS) $(CORE)
	clang $(CFLAGS) -fobjc-arc -include build/page.h -o $@ server/main.m server/pixels.c core/proto.c \
	    -framework Cocoa -framework WebKit -framework QuartzCore -lcompression

test: all build/test_proto build/test_pixels
	build/test_proto
	build/test_pixels
	python3 tests/test_server.py

build/test_proto: tests/test_proto.c $(CORE) | build
	clang $(CFLAGS) $(SAN) -std=c89 -Wno-deprecated-non-prototype -o $@ tests/test_proto.c core/proto.c

build/test_pixels: tests/test_pixels.c $(PIXELS) $(CORE) | build
	clang $(CFLAGS) $(SAN) -o $@ tests/test_pixels.c server/pixels.c core/proto.c -lcompression

clean:
	rm -rf build
