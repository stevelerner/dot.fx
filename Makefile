CC      ?= cc
CFLAGS  ?= -std=c99 -O2 -Wall -Wextra -Werror
CFLAGS  += -Icore
ARCHFLAGS = -arch arm64 -mmacosx-version-min=14.0
LDLIBS  += -lm

DOTPIPE   = dotpipe/dotpipe
MKTESTIMG = tools/mktestimg

all: $(DOTPIPE)

$(MKTESTIMG): tools/mktestimg.c
	$(CC) $(CFLAGS) $(ARCHFLAGS) -o $@ $<

testimgs/bars.ppm: $(MKTESTIMG)
	mkdir -p testimgs
	./$(MKTESTIMG) testimgs

$(DOTPIPE): dotpipe/dotpipe.c core/metal_fx.m core/matte.m core/fx_common.m core/fx_crt.m core/fx_vhs.m core/fx_stream.m core/dot.h core/glitch.h core/swarm.h core/fx_hash.h core/metal_fx.h core/matte.h core/fx_common.h core/fx_crt.h core/fx_vhs.h core/fx_stream.h
	$(CC) $(CFLAGS) $(ARCHFLAGS) -o $@ dotpipe/dotpipe.c core/metal_fx.m core/matte.m core/fx_common.m core/fx_crt.m core/fx_vhs.m core/fx_stream.m $(LDLIBS) -framework Metal -framework Foundation -framework Vision -framework CoreVideo

# The archived frei0r plugin method builds separately:
#   make -f archive/frei0r/Makefile

.PHONY: all testimgs clean
testimgs: testimgs/bars.ppm

clean:
	rm -f $(DOTPIPE) $(MKTESTIMG)
