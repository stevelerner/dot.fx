CC      ?= cc
CFLAGS  ?= -std=c99 -O2 -Wall -Wextra -Werror
CFLAGS  += -Icore
ARCHFLAGS = -arch arm64 -mmacosx-version-min=14.0
LDLIBS  += -lm

DOTPIPE   = dotpipe/dotpipe
DOTPIPE_SAN = dotpipe/dotpipe-san
MKTESTIMG = tools/mktestimg
SRCS = dotpipe/dotpipe.c dotpipe/look_presets.c core/metal_fx.m core/matte.m core/fx_common.m core/fx_crt.m core/fx_vhs.m core/fx_stream.m
HDRS = dotpipe/look_presets.h core/dot.h core/glitch.h core/swarm.h core/fx_hash.h core/metal_fx.h core/matte.h core/fx_common.h core/fx_crt.h core/fx_vhs.h core/fx_stream.h core/look.h core/look_params.h core/crt.h core/vhs.h core/bluenoise64.h
MSL = core/metal_fx.metal core/fx_crt.metal core/fx_stream.metal core/fx_vhs.metal core/matte.metal

all: $(DOTPIPE)

$(MKTESTIMG): tools/mktestimg.c
	$(CC) $(CFLAGS) $(ARCHFLAGS) -o $@ $<

testimgs/bars.ppm: $(MKTESTIMG)
	mkdir -p testimgs
	./$(MKTESTIMG) testimgs

$(DOTPIPE): $(SRCS) $(HDRS) $(MSL)
	$(CC) $(CFLAGS) $(ARCHFLAGS) -o $@ $(SRCS) $(LDLIBS) -framework Metal -framework Foundation -framework Vision -framework CoreVideo

$(DOTPIPE_SAN): $(SRCS) $(HDRS) $(MSL)
	$(CC) -std=c99 -O1 -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all -Wall -Wextra -Werror -Icore $(ARCHFLAGS) -o $@ $(SRCS) $(LDLIBS) -framework Metal -framework Foundation -framework Vision -framework CoreVideo

.PHONY: all testimgs clean sanitize
testimgs: testimgs/bars.ppm

sanitize: $(DOTPIPE_SAN)

clean:
	rm -f $(DOTPIPE) $(MKTESTIMG)
	rm -rf $(DOTPIPE_SAN) $(DOTPIPE_SAN).dSYM
