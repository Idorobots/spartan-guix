CC ?= cc
EPIPHANY_CC ?= e-gcc
PKG_CONFIG ?= pkg-config
BSP = $(dir $(EPIPHANY_HDF))

.PHONY: all clean
all: host device.elf

host: host.c
	$(CC) -O2 -Wall -Wextra host.c -o $@ $$($(PKG_CONFIG) --cflags --libs epiphany-hal)

device.elf: device.c
	$(EPIPHANY_CC) -O2 -g -T "$(BSP)internal.ldf" \
		-Wl,--section-start=.mailbox=0x6000 device.c -o $@ -le-lib

clean:
	rm -f host device.elf
