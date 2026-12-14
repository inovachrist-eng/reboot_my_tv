CROSS_COMPILE ?= arm-none-eabi-
CC      := $(CROSS_COMPILE)gcc
OBJCOPY := $(CROSS_COMPILE)objcopy
OBJDUMP := $(CROSS_COMPILE)objdump
SIZE    := $(CROSS_COMPILE)size

CFLAGS := -mcpu=cortex-a53 -marm -O2 -Wall -Wextra -Werror \
          -ffreestanding -nostdlib -fno-builtin -fno-stack-protector \
          -fno-pic -fno-pie -fno-asynchronous-unwind-tables
LDFLAGS := -T trampoline.ld -nostdlib -Wl,--build-id=none

.PHONY: all clean

all: trampoline.bin

start.o: start.S
	$(CC) $(CFLAGS) -c -o $@ $<

main.o: main.c font8x16.h
	$(CC) $(CFLAGS) -c -o $@ $<

trampoline.elf: start.o main.o trampoline.ld
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ start.o main.o
	$(SIZE) $@

trampoline.bin: trampoline.elf
	$(OBJCOPY) -O binary $< $@
	@sz=$$(stat -c%s $@); echo "trampoline.bin: $$sz bytes"; test $$sz -le 8192

clean:
	rm -f start.o main.o trampoline.elf trampoline.bin
