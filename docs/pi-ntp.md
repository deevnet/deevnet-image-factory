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
- The console, [`deevnet-ntp-appliance`](https://github.com/deevnet/deevnet-ntp-appliance)
  (ADR-0059): a read-only HTTPS page and API with 30 days of the server's history. It starts once
  `certs.yml` has given it its site certificate; the card carries none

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
   chroot); apt throttled across the core router (`APT_DL_LIMIT`, INC-0005). It also installs the console:
   release `PI_NTP_APPLIANCE_VERSION`, which must be staged on the Builder first
   (`make -C ../deevnet-ntp-appliance stage VERSION=<it>`) and matches its published sha256,
   with the units rendered from the mgmt collection's `ntp_appliance` role in the sibling checkout
   (its commit is recorded in the build output), so the image and the role install the same thing
4. **pi-compress-image-ntp**: compress with xz

Output: `raspios-bookworm-mobile-pi-ntp.img.xz`. Write it to a card registered in the MicroSD
Registry.

## Boot Configuration

| Setting | Purpose |
|---|---|
| `enable_uart=1` | UART on for the GPS |
| `dtoverlay=disable-bt` | Gives the full PL011 UART (`ttyAMA0`) to the GPS instead of Bluetooth |
| `dtoverlay=pps-gpio,gpiopin=18,pull=down` | The PPS edge on GPIO18 as `/dev/pps0`. The pull-down keeps a wire loose at the GPS end from floating: left dangling, it picks up mains hum, and chrony keeps that noise selected as the pulse. The Pi's pull-down is weak, so the console also counts the edges and turns red on noise |
| `cmdline.txt`: no `console=serial0,…` | The GPS owns the UART; no login console on it |

## chrony

`/etc/chrony/conf.d/gps-pps.conf`:

```
refclock SHM 0 refid NMEA offset 0.223 delay 0.2 noselect
refclock PPS /dev/pps0 lock NMEA refid PPS
maxclockerror 10
makestep 1 3
rtcsync
allow 10.0.0.0/8
allow 172.16.0.0/12
allow 192.168.0.0/16
```

`/etc/chrony/sources.d/nist.sources`: the four NIST servers, as fallback and for the time at boot
(a Pi has no RTC). The distribution's `pool` line is commented out.

**The pulse is not `prefer`.** chrony keeps a preferred source selected for as long as its error
bound stays under 3 s, and a pulse that stops grows its bound by only about 2 µs a second: it would
coast for weeks, never falling back to NIST. Without `prefer`, chrony takes the source with the
smaller bound, which is the live pulse (about 1 µs) over NIST (about 20 ms). `maxclockerror 10`
says the Pi's crystal may wander 10 ppm unwatched, so a stopped pulse's bound grows about 20 µs a
second (measured: about 10 µs), and NIST takes over after about 70 minutes: 72 measured on
2026-12-18, with gpsd stopped. The coasting clock was then 0.11 ms from NIST, so for that hour it
kept better time than NIST over the internet would have. A larger `maxclockerror` would fall back
sooner, but would advertise a larger error to every client all the time. The console turns red
within a minute either way.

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

The console waits for its certificate. From the Builder, with the host in the inventory's
`ntp_appliances` group, `ansible-playbook playbooks/certs.yml --limit <host>` in the mgmt
collection issues it, and the console then answers at `https://stratum1.<site>.deevnet.net`.
A newer console is installed by the mgmt collection's `site.yml` (`--tags ntp-appliance`), with
no reflash.

**If the GPS is lost** (antenna unplugged, no fix): PPS stops, chrony falls back to NIST and
serves stratum 2. It returns to PPS by itself once the fix is back.
