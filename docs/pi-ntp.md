# Pi Stratum 1 NTP Image Build

A Raspberry Pi (3 or 4, wired Ethernet) whose clock follows a GPS receiver's pulse-per-second
(PPS) signal to within microseconds of UTC, serving NTP on the LAN. It is the
[Stratum 1 NTP](https://docs.deevnet.net/docs/roadmap/stratum1/) project's server: built first in
the mobile lab on a borrowed Pi 4, then moved to the home site, where the core router prefers it
and keeps NIST as a fallback.

## Overview

The `pi-ntp` target builds a Raspberry Pi OS Bookworm (arm64) image with:

- The automation user (`a_autoprov`), from the shared Packer step
- The full UART (`ttyAMA0`) for the GPS: Bluetooth disabled, serial console removed
- `pps-gpio` on GPIO18 → `/dev/pps0`, timestamped by the kernel
- `gpsd` reading the GPS's NMEA sentences from the UART into shared memory
- `chrony` with the PPS as its reference, the NMEA time only numbering the seconds, NIST as fallback
- NTP served to private addresses (10/8, 172.16/12, 192.168/16)

The same card works in any Pi 3 or 4, so moving the server to a cheaper Pi is a card swap.

## Hardware

Built for the **Adafruit Ultimate GPS** breakout with an external active antenna (u.FL to SMA),
which needs a view of the sky. Its CR1220 cell keeps the almanac for fast restarts; it is not
needed for accuracy.

| GPS breakout | Pi header | Pi function |
|---|---|---|
| VIN | pin 1 | 3.3 V |
| GND | pin 6 | Ground |
| TX | pin 10 | GPIO15, UART RXD |
| RX | pin 8 | GPIO14, UART TXD |
| PPS | pin 12 | GPIO18 |

All 3.3 V logic: no level shifting.

## Build Process

```bash
make pi-ntp PI_NTP_HOSTNAME=dv02rpi004p01
```

`PI_NTP_HOSTNAME` is the Pi's inventory name, written to `/etc/hostname` and `/etc/hosts`. Left
empty, the image keeps Raspberry Pi OS's default, `raspberrypi`.

1. **pi-bookworm-image-ntp**: base Bookworm image with the automation user (shared Packer step)
2. **pi-resize-image-ntp**: expand the image to 8 GB
3. **pi-ntp-config**: `ansible/playbooks/pi-ntp-config.yml` against the mounted image (offline
   chroot); apt throttled across the core router (`APT_DL_LIMIT`, INC-0005)
4. **pi-compress-image-ntp**: compress with xz

Output: `raspios-bookworm-mobile-pi-ntp.img.xz`. Write it to a card registered in the MicroSD
Registry.

## Boot Configuration

| Setting | Purpose |
|---|---|
| `enable_uart=1` | UART on for the GPS |
| `dtoverlay=disable-bt` | Gives the full PL011 UART (`ttyAMA0`) to the GPS instead of Bluetooth |
| `dtoverlay=pps-gpio,gpiopin=18` | The PPS edge on GPIO18 as `/dev/pps0` |
| `cmdline.txt`: no `console=serial0,…` | The GPS owns the UART; no login console on it |

## chrony

`/etc/chrony/conf.d/gps-pps.conf`:

```
refclock SHM 0 refid NMEA offset 0.223 delay 0.2 noselect
refclock PPS /dev/pps0 lock NMEA refid PPS prefer
makestep 1 3
rtcsync
allow 10.0.0.0/8
allow 172.16.0.0/12
allow 192.168.0.0/16
```

`/etc/chrony/sources.d/nist.sources`: the four NIST servers, as fallback and for the time at boot
(a Pi has no RTC). The distribution's `pool` line is commented out.

**The NMEA offset** is 0.223 s, measured on the Adafruit Ultimate GPS (2026-12-17: NMEA's offset
in `chronyc sourcestats` every 5 minutes for two hours). For another GPS, or to re-check: the new
offset is the current one plus NMEA's median offset in `chronyc sourcestats` (0.3 s and −77 ms gave
0.223 s); NMEA should then read within a few ms. chrony needs it within half a second to number
the pulses.

## First Boot Checks

```bash
cgps -s                    # a 3D fix (needs the antenna's sky view; minutes on a cold start)
sudo ppstest /dev/pps0     # one "assert" a second
chronyc sources            # #* PPS selected, #? or #- NMEA, NIST servers listed
chronyc sourcestats        # PPS std dev a few µs
chronyc tracking           # stratum 1, reference PPS, RMS offset a few µs after an hour
```

From another host: `chronyd -Q 'server <pi-address> iburst'` answers, stratum 1.

**If the GPS is lost** (antenna unplugged, no fix): PPS stops, chrony falls back to NIST and
serves stratum 2. It returns to PPS by itself once the fix is back.
