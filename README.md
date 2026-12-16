# openwrt-rickroll

An OpenWrt package (plus LuCI app) that broadcasts a few open, isolated decoy Wi-Fi
networks with rotating names. Anyone who joins is shown a captive-portal page that
plays a video you supply.

> **Status: v0.1, a personal project that works on one router.** See
> [What has been tested](#what-has-been-tested) for exactly what that means, and
> [Known limitations](#known-limitations) before you install it.

## What's in the repo

| Path | What |
|---|---|
| `rickroll/` | Core package: init script, UCI config, apply/rotate/render/status scripts, DHCP hook, portal template, default name list |
| `luci-app-rickroll/` | LuCI settings page (Services -> Rickroll) |
| `tests/` | `run.sh`: stub-based test harness. `luci-view.test.js`: LuCI page logic under Node. `real-range.sh`: video handler test against a real uhttpd |

## What has been tested

**Hardware and software.** Everything below was run on one router: a **Zyxel EX5700-T0
(Telenor variant)**, `aarch64_cortex-a53`, target `mediatek/filogic`, **OpenWrt 25.12.5**, with
the decoy on `radio0` (2.4 GHz). Both packages are architecture independent (`noarch`) and the
logic is plain `sh`/`ucode`, so other OpenWrt 25.12 (apk-based) devices should work, but no other
device has been tried. Not tested: 5 GHz or 6 GHz decoys, OpenWrt before 25.12 (opkg), other
targets, other routers, other firewall setups than stock fw4.

**On that router:** install, enable, disable, uninstall, purge and reinstall; rotating names with
the radio staying up; the LuCI page (status, settings, name list, video upload, Rotate now);
client isolation inside one decoy SSID and between different decoy SSIDs (checked with pings
and a packet capture); the firewall lockdown of the decoy zone; the decoy not affecting the LAN.

**Client devices:**

| Client | Result |
|---|---|
| Android (GrapheneOS phone) | Joins, the system's "sign in to network" sheet opens the portal, the video plays. Note: Firefox on that phone could not open local addresses at all (Android's local-network protection), which is unrelated to this package. |
| Windows 11 laptop | Joins, the tray shows "Action needed / no internet - Open browser and connect", the portal opens, the video plays. |
| iOS, iPadOS, macOS | **Not tested** (no such devices). The video handler answers byte-range requests because Safari needs them, and that part is tested against a real uhttpd, but the real captive sheets have not been seen. |

**Automated tests** (no router needed) cover the logic: see [Tests](#tests).

## Known limitations

* **Rotation restarts the radio.** Every network on the same radio drops for a few seconds at each
  rotation, including any non-decoy SSID there (an IoT or guest network, say). Use a longer interval,
  or put the decoys on a radio of their own.
* **Flash writes.** See [Flash wear](#flash-wear): the package itself writes nothing to flash
  while idle or during RAM-only rotations, but `wifi reload` on the tested router writes about
  1 MB each time, which adds up at short intervals.
* **After a reboot** the names on air are the last *committed* ones until the next rotation.
* **The portal needs working DNS upstream**, since phones find it through DNS. Without upstream
  DNS, guests join but see no sign-in pop-up.
* **HTTPS to anywhere is refused**, on purpose: guests get no internet. A phone's HTTPS probes fail
  and it falls back on the plain-HTTP ones, which is what triggers the sign-in page.
* **`portal_hostname` resolves on the LAN as well** (dnsmasq is shared). It is optional and empty by default.
* **Boot log noise.** At boot, uhttpd may log `Invalid directory /tmp/rickroll/www` once, because
  the web root lives in RAM and is created a moment after uhttpd first reads its config. The
  portal's interface coming up reloads uhttpd and it works from then on. Harmless.
* **Firewall leftovers.** After uninstalling, empty `*_rickroll` chains may stay in the nft
  ruleset until the firewall is restarted or the router reboots. They have no rules in them.
* **The decoy is a /24** (`192.168.253.0/24` by default), the DHCP pool is within it, and one
  decoy bridge is supported.
* Only a single video, MP4 or WebM, is served.

## Settings

The LuCI page (Services -> Rickroll) is deliberately small:

| Setting | UCI option | Default |
|---|---|---|
| Enable | `enabled` | off |
| Number of networks (1-8) | `ssid_count` | 3 |
| Rotate names every | `rotate_interval` (minutes: 0 = never, 5, 10, 15, 30, 60, 120, 240 or 1440) | 15 |
| Video file (path, or upload) | `media_path` | none |
| Radio | `radio` | `radio0` |
| Wi-Fi name list | `/etc/rickroll/names.txt` | see file |

Everything is saved by **Save & Apply**, including the name list and an uploaded video (an upload
replaces `/etc/luci-uploads/rickroll.mp4`; only one video is kept). **Rotate now**, a button
under the name list, saves the list and rotates immediately. Plus a small read-only status block
with the networks currently on air. Everything else lives only in `/etc/config/rickroll`,
with defaults that work: name order (`ssid_order`: `random` or `listed`), client isolation
(`isolate`), per-network client cap (`max_clients`), whether rotation also writes to flash
(`rotate_persist`, default 0), the decoy network's address and DHCP range (`ipaddr`,
`dhcp_start`, `dhcp_limit`, `leasetime`, `advertise_portal`, `portal_port`), an optional friendly
portal name (`portal_hostname`, e.g. `free.wifi`; empty by default), the portal page wording
(`portal_title`, `portal_text`, `portal_button`) and logging (`log_visitors`, `log_hostnames`).

`portal_hostname` adds one dnsmasq `address=/name/<router ip>` entry. dnsmasq is shared with the
LAN, so the name also resolves there; the package records the entry it added and removes only
that one, and refuses to apply if the name is already defined by something else.

### Validation: bad settings never reach the router config

`apply` checks the **whole** configuration before it changes any network, wireless, DHCP,
firewall or web-server setting. If anything is wrong it logs why (`logread -e rickroll`), exits,
and leaves whatever was working exactly as it was (same networks on air, same cron line, no
service reload). Checked:

* `ipaddr`: four plain numbers 0-255, a usable unicast address (not `0.x`, `127.x`, multicast,
  or the `.0` / `.255` of its /24).
* **Subnet overlap**: the decoy /24 must not share any address with a network the router already
  uses, whether it is configured (`/etc/config/network`, with `ipaddr/prefix` or `netmask`) or
  just live (`ip -4 addr`: a DHCP uplink, a VPN, ...). The router address must not be inside
  that network and no other interface's **gateway or DNS server** may lie inside the decoy /24.
* **DHCP pool**: `dhcp_start` >= 1, `dhcp_limit` >= 1, `dhcp_start + dhcp_limit - 1` <= 254, and
  the pool must not contain the router's own address.
* `leasetime`: seconds, a number with `s`/`m`/`h`/`d`/`w`, or `infinite`; at least 2 minutes (dnsmasq's minimum).
* `rotate_interval`: one of the values the LuCI page offers (0, 5, 10, 15, 30, 60, 120, 240, 1440).
* `portal_port` 1024-65535, `ssid_count` 1-8, `ssid_order`, `isolate`, `rotate_persist`,
  `advertise_portal` (0 or 1), `max_clients`, the radio name, `portal_hostname`.
* The video file (below).
* Existing sections that this package did not create are never overwritten.

`rotate` re-checks the few values it uses and does nothing if they are invalid.

### Locking

`apply` (including removal), the scheduled rotation and **Rotate now** share one lock
(`/tmp/rickroll.lock`, a directory holding the owner's pid). They run one after another, never
at the same time: a second operation waits up to 3 minutes and then gives up with a log line
instead of racing the first over the staged config and the radio. A lock left by a crashed
process is detected and taken over.

## The video

The package ships **no media**, and this repository contains none (`.gitignore` blocks common
video extensions, and the Makefiles never reference one). Upload an MP4 you have the right to
use in the LuCI page, or set `media_path` in `/etc/config/rickroll` to a file already on the
router (a USB stick works).

Because every guest on the decoy network can fetch this file, it is vetted by **what it is**,
not by its name. `apply` (and the status page) accept `media_path` only if:

* it is an absolute path with no control characters;
* after following symbolic links it is a **regular, readable, non-empty file** (not a directory,
  device or pipe);
* the resolved real path is not in a system location (`/etc` apart from `/etc/luci-uploads`,
  `/root`, `/rom`, `/overlay`, `/proc`, `/sys`, `/dev`, `/boot`), so a link to the router's config
  or password file is refused;
* its **contents** are an MP4/QuickTime (`ftyp` header) or WebM (EBML header) video. A text file
  renamed to `.mp4` is refused; a real video without an extension is fine.

The uhttpd video handler checks again on every request that the file is still a regular file at
the recorded real path with the recorded type. A path that does not exist yet is not an error
(the portal page then says there is no video); a path that exists but fails the checks makes
`apply` refuse, with the reason in the log.

## Wi-Fi name list

`/etc/rickroll/names.txt` holds one name per line (32 bytes at most). Names can contain a
simple placeholder:

| Write | Result |
|---|---|
| `#` | one random digit, 0-9 |
| `Free WiFi ###` | `Free WiFi 417` (a fresh number every time the name is picked) |
| `\#` | a literal `#` |

There are no comment lines, since `#` is meaningful in a name. The shipped names are
jokes and puns; none imitates a real network, company or authority. Keep it that way (see [Responsible use](#responsible-use-and-privacy)).

## How it works

No captive-portal daemon is involved (openNDS was tried and dropped, see below). Everything
uses what a stock OpenWrt already runs:

1. `/etc/config/rickroll` is the single source of truth.
2. `/usr/libexec/rickroll/apply` validates it, then turns it into `rickroll*` sections in
   `network`, `wireless`, `dhcp`, `firewall` and `uhttpd`, commits them, and reloads only what
   changed. It never overwrites a section it didn't create, and aborts with a syslog message if
   one exists. `enabled 0` or uninstalling removes everything it added, including the files under
   `/tmp/rickroll`.
3. The decoy networks are open, client-isolated SSIDs on their own bridge (`br-rickroll`,
   `192.168.253.1/24`). The existing dnsmasq hands out leases and answers DNS as normal; DHCP
   option 114 also tells modern phones where the portal is. `isolate 1` sets both hostapd's
   `ap_isolate` (clients of one SSID cannot reach each other) and the bridge-port `isolated`
   flag (clients of *different* decoy SSIDs sharing the bridge cannot reach each other either;
   the router's own address, which serves the portal, stays reachable).
4. A firewall `redirect` sends **all** TCP port 80 arriving from the decoy zone to a dedicated
   uhttpd instance on `<ipaddr>:2080`, whatever address was requested. The decoy zone otherwise
   rejects everything except DHCP, DNS and that port, so guests reach neither the LAN, the
   router's own services nor the internet.
5. That uhttpd serves the portal page at `/` and answers every other URL with
   `302 -> http://192.168.253.1/`. That is what the phones' connectivity probes
   (`generate_204`, `hotspot-detect.html`, `connecttest.txt`, ...) see, so they conclude they
   are behind a captive portal and pop up the sign-in page.
6. The video is served at `/video` by a small ucode handler (`media.uc`, via
   `uhttpd-mod-ucode`). uhttpd's own file handler ignores `Range` requests and does not pass
   that header to CGI scripts, and iOS Safari will not play a `<video>` without 206 responses.
7. `rotate` picks SSIDs from `/etc/rickroll/names.txt` and is run by a cron line the package
   manages (`# rickroll-managed`). To avoid wearing the flash, a rotation does **not** commit
   the new names: netifd applies staged uci changes on reload, so `rotate` stages them, reloads
   the radio, checks via `ubus` that the names are on air, then reverts the staged change
   (nothing is written to `/etc/config/wireless`; the current names are kept in
   `/tmp/rickroll/running`). If the check fails it commits as a fallback and logs it;
   `rotate_persist 1` always commits. After a reboot, or any other wifi/network reload, the names
   are the last *committed* ones until the next rotation. `apply` still commits (one write per
   settings change).

### Why not openNDS?

It would have worked, but: a bare `apk add opennds` (10.3.1) auto-starts it, enables it at
boot, defaults its gateway to `br-lan` and adds nft rules that redirect port 80 on the *main*
LAN, and also blocks IPv6 routing. Because this package ships disabled, a hard dependency on it
would have affected everyone's LAN even with the switch off, and uninstalling it leaves its nft
tables behind. The saving was about 0.7 MB flash and a couple of MB RAM, which is not the
reason; safety was.

## Flash wear

Measured on the tested router (ext4 overlay, `/sys/fs/ext4/<dev>/lifetime_write_kbytes` read
before and after; the numbers are what the whole system wrote, not only this package):

| Case | Written to flash |
|---|---|
| Enabled and idle, 5 minutes | 0 KiB |
| 10 rotations, default RAM-only mode | 11,776 KiB (about 1.2 MB each) |
| 10 rotations with `rotate_persist 1` | 13,136 KiB (about 1.3 MB each) |
| A plain `wifi reload radio0`, no package involved | about 1,068 KiB |

So almost all of the cost is the router's own `wifi reload`, which writes roughly 1 MB every time
whatever the package does; avoiding the commit of the SSID names saves only the last ~0.1 MB. At the
default 15 minutes (96 rotations a day) that is about 1.1 MB x 96 = 105 MB a day, or **about 38 GB
a year**. Whether that matters depends on your flash; at 60 minutes it is about 9.6 GB a year, and
with `rotate_interval 0` the package writes nothing at all while running. The measurement was done
once, on one router and one filesystem, and other devices (UBI, different overlay) will differ.

## Responsible use and privacy

**Responsible use.** The decoy exists to play a joke video to people who join an open network
*you* are offering. Treat it accordingly:

* Run it on your own premises. Operating extra access points can be regulated where you live.
* The default names are jokes. Do not use names that imitate a real company, venue, ISP or
  authority, and do not use it to mislead people about who is running the network.
* The portal text ("Your connection requires verification.", editable) is deliberately
  deceptive in the way a joke is; the page has no form, asks for no password or personal data,
  and never will. Do not turn it into one.
* Guests get no internet, no access to your LAN and no access to the router's own services.

**What the page and the package actually do and log.**

* The portal page is static HTML with one button that plays the video. No forms, no cookies, no
  scripts that call out, no external requests, no analytics.
* The package itself **never logs or stores a guest's IP address or MAC address.** For each new
  DHCP lease on the decoy network it writes one syslog line, `New device connected`, and
  adds 1 to a counter in RAM (`/tmp/rickroll/visits`) that the LuCI status shows. With
  `log_hostnames 1` (off by default) that line contains the device's self-reported **host name**
  (for example `Device: Alices-phone`), which can identify a person; `log_visitors 0` turns the lines
  and the counter off.
* **OpenWrt itself keeps some of this data, and the package does not change that:** dnsmasq's
  lease file `/tmp/dhcp.leases` (in RAM; cleared at reboot) lists each guest's MAC, IP and host
  name, and depending on your system's log settings hostapd or dnsmasq may log association events
  or DNS queries (`logdhcp`, `logqueries`; both are off by default). On the tested router a check
  of the system log found only the access points' own MAC addresses, no guest addresses.
* Nothing is sent anywhere outside the router.

## Tests

```sh
tests/run.sh                 # needs bash and Python 3 (or PYTHON=/path/to/python)
SH=dash tests/run.sh         # run the package scripts under a stricter shell
node tests/luci-view.test.js # the LuCI page logic; needs only Node.js
```

`tests/run.sh` runs the real, unmodified scripts in a throw-away fake root filesystem. It
rewrites their absolute paths into the sandbox and puts stubs first on `PATH`: a small `uci`
clone (`tests/stubs/uci.py`, which reads and writes real UCI files and tracks staged versus
committed changes), plus fake `logger`, `wifi`, `ubus`, `ip`, `pidof`, `netstat`, `jshn.sh` and
`/etc/init.d/*` that record what was called. It covers enabling, no-op re-applies, setting
changes, rotation and the `#` placeholder (including that rotation leaves the committed
config untouched, and falls back to a commit if netifd does not take the staged names),
teardown and re-enable, refusing to overwrite foreign config (also leftovers of an older
hand-built setup), removal never touching a hand-built dnsmasq setup, cross-SSID bridge
isolation, `portal_hostname`, the visitor hook, status JSON and page rendering. Regression tests
for the validation and safety behaviour cover: malformed and overlapping addresses (configured
and live), gateway/DNS conflicts, DHCP pool boundaries, lease times, rotation intervals,
ports and switches, "an invalid change leaves the working setup untouched", the video rules
(symlinks, non-video content with a video name, system locations, directories, pipes,
unusual names, accepted odd-but-valid files), lock behaviour (busy, stale, waiting,
simultaneous runs, release on error) and removal leaving nothing behind in `/tmp`.
The suite currently has **1,029 assertions**.

The tests contain no machine-specific paths; they need `bash`, a POSIX `sh`, `python3` (or
`PYTHON=...`) and standard tools. Symbolic-link and named-pipe cases are skipped where the
platform cannot create them. It runs a few minutes on Linux (each fake `uci` call is a Python
start-up, so it is much slower on Windows). To mimic the router, run it with BusyBox's shell and applets:

```sh
mkdir bb; for a in awk sed grep tr cut sort head tail wc cmp md5sum basename dirname cat date uniq readlink; do
  ln -s "$(command -v busybox)" bb/$a; done
PATH="$PWD/bb:$PATH" SH="busybox sh" tests/run.sh
```

What it **cannot** tell you: how the real `uci`, `procd`, `netifd`, `fw4`, `uhttpd` and LuCI
behave. The stubs only model what the scripts rely on, so a green run means the logic is
self-consistent; the router tests above are what show it works there.

### Real-stack checks

`tests/real-range.sh` exercises `media.uc` against a real uhttpd (full download and md5, `0-1`,
open-ended, suffix, clamped, 416, multi-range and garbage fall back to 200, HEAD, 405, six
parallel downloads, missing file, and refusal of a replaced, linked or non-video file). It needs
`uhttpd`, `uhttpd-mod-ucode`, `ucode`, `ucode-mod-fs` and `curl`, so run it inside an OpenWrt
rootfs (e.g. a container of the official `openwrt/rootfs` image with those installed):
`sh tests/real-range.sh /path/to/media.uc`.
Keep `uhttpd`, `ucode` and `uhttpd-mod-ucode` at matching versions; a mismatch makes uhttpd
fail with "Unable to open ucode handler: Bad address".

## Installing

The packages are not in any feed yet; install the two `.apk` files you built (see below):

```sh
apk update
apk upgrade uhttpd uhttpd-mod-ubus     # keep these at the same version as the plugin below
apk add --allow-untrusted ./rickroll-0.1.0-r2.apk ./luci-app-rickroll-0.1.0-r3.apk
```

`--allow-untrusted` is needed because the local packages are unsigned. The package depends on
`uhttpd-mod-ucode` (video byte ranges). **apk does not enforce that `uhttpd` and
`uhttpd-mod-ucode` are the same version, and a mismatch makes the video handler fail to load**
("Unable to open ucode handler: Bad address"), so upgrade `uhttpd` first as above.

It installs disabled. Enable it in LuCI (Services -> Rickroll) or with
`uci set rickroll.main.enabled=1; uci commit rickroll`. If `apply` refuses, `logread -e rickroll`
says why.

## Uninstalling

`apk del luci-app-rickroll rickroll` removes everything the package created: the decoy
networks, bridge, firewall zone, web instance, DHCP entries, cron line and the files under
`/tmp/rickroll`. It deliberately keeps what you put there:

* `/etc/config/rickroll` and `/etc/rickroll/names.txt`, if you changed them (apk keeps modified
  config files; unmodified defaults are removed). Reinstalling resumes where you were, so with
  `enabled 1` the decoy comes back immediately.
* Your video. The package never deletes it; it lives wherever `media_path` points
  (normally `/etc/luci-uploads/`).

For a full purge afterwards: `rm -f /etc/config/rickroll /etc/rickroll/names.txt`, and delete
the video yourself if you want it gone. (See also the note about empty firewall chains under
[Known limitations](#known-limitations).)

## Building

With an OpenWrt SDK (25.12 or newer, apk-based) and this repo added as a feed:

```sh
echo "src-link rickroll /path/to/openwrt-rickroll" >> feeds.conf
./scripts/feeds update rickroll && ./scripts/feeds install -a -p rickroll
make package/rickroll/compile package/luci-app-rickroll/compile
```

Both packages are `noarch`, so any target's SDK produces the same files. Built and checked
with the 25.12.5 `mediatek/filogic` SDK. Notes: the SDK may insist on `ncurses` (only needed for
`menuconfig`); and if you copy the package directories into `package/` instead of using a
`src-link` feed, the built package's `origin` field is `feeds/base/...` rather than an absolute
path on your build machine. The Makefile installs the script files with the executable bit,
and git stores it for the scripts that are run directly.

## Migrating from a hand-built setup

If you already have a hand-built setup, `apply` refuses to run rather than overlap with it. It
refuses when it finds any of: a section with one of its own ids that it did not create, an old
`wifi-iface` attached to a network called `rickroll`, another firewall zone named `rickroll`,
or openNDS configured for `br-rickroll`. Remove the old network, wireless, firewall, dhcp and
uhttpd entries (and any openNDS portal you only had for this), the old scripts and the old cron
line, then enable the package.

Back up first, and note that a stock `sysupgrade -b` does **not** include custom files outside
`/etc/config` and the other usual places (an extra `/etc/*.txt`, a hotplug script, `/srv`, the
video): archive those separately with `tar`.

## Open questions / TODO

* Untested: iOS / iPadOS / macOS captive sheets, 5/6 GHz decoys, other routers and targets,
  OpenWrt versions other than 25.12.5.
* Needs more time on the router: how it behaves over weeks (a soak test is in progress).
* The flash-write numbers are from one router; measure yours with
  `/sys/fs/ext4/<dev>/lifetime_write_kbytes` before relying on a short interval.
* The decoy shares its radio with whatever else is on it; see [Known limitations](#known-limitations).
* Ideas for later, only if wanted: active schedule, autoplay, custom portal template.

## License

The Unlicense (public domain): do whatever you want. See `LICENSE`. This covers the code only; the
video you play is your own responsibility.
