# openwrt-rickroll

An OpenWrt package (plus LuCI app) that broadcasts a few open, isolated decoy Wi-Fi
networks with rotating names. Anyone who joins is shown a captive-portal page that
plays a video you supply.

> **Status: v0.1, a personal project that works on one router.** See
> [What has been tested](#what-has-been-tested) for exactly what that means, and
> [Known limitations](#known-limitations) before you install it.

## Supported platforms

* **OpenWrt 25.12** (apk packages) with firewall4 (nftables). Only **25.12.5** has been tested.
  24.10 and older use opkg: not built, packaged or tested.
* **Any target.** Both packages are `noarch`. They have run on real hardware on one router only:
  a Zyxel EX5700-T0 (Telenor variant), `mediatek/filogic`.
* **A radio that can run several access points**, one per decoy network. Tested on 2.4 GHz only.
* **Clients** tested: Android and Windows 11. iOS, iPadOS and macOS are untested.
* **Dependencies**, installed by `apk`: `firewall4`, `uhttpd`, `uhttpd-mod-ucode`, `ucode`,
  `ucode-mod-fs`, `jsonfilter`, and `luci-base` for the LuCI app. It also relies on the stock
  dnsmasq for DHCP and DNS.

## What's in the repo

| Path | What |
|---|---|
| `rickroll/` | Core package: init script, boot-time isolation guard, UCI config, apply/rotate/render/status scripts, DHCP hook, portal template, default name list |
| `luci-app-rickroll/` | LuCI settings page (Services -> Rickroll) |
| `tests/` | `run.sh`: stub-based test harness. `luci-view.test.js`, `portal.test.js`: LuCI and portal page logic under Node. `real-range.sh`: video handler test against a real uhttpd. `real-firewall.sh`: what a guest can reach, with a real fw4 ruleset |
| `.github/workflows/ci.yml` | Tests, package build with checksums, draft releases |

## What has been tested

Two different things, kept apart here: what has run **on real hardware**, and what has only been
tested **locally** since.

### On real hardware: `rickroll` 0.1.0-r1 with `luci-app-rickroll` 0.1.0-r2

One router: a **Zyxel EX5700-T0 (Telenor variant)**, `aarch64_cortex-a53`, target
`mediatek/filogic`, **OpenWrt 25.12.5**, overlay on a USB stick (extroot), decoy on `radio0`
(2.4 GHz). No other device has been tried. Not tested: 5 GHz or 6 GHz decoys, OpenWrt before
25.12 (opkg), other targets, other routers, other firewall setups than stock fw4.

With those versions: install, enable, disable, uninstall, purge and reinstall; rotating names
with the radio staying up; the LuCI page (status, settings, name list, video upload, Rotate
now); client isolation inside one decoy SSID and between different decoy SSIDs (checked with
pings and a packet capture); the firewall lockdown of the decoy zone; the decoy not affecting
the LAN.

| Client | Result |
|---|---|
| Android (GrapheneOS phone) | Joins, the system's "sign in to network" sheet opens the portal, the video plays. Note: Firefox on that phone could not open local addresses at all (Android's local-network protection), which is unrelated to this package. |
| Windows 11 laptop | Joins, the tray shows "Action needed / no internet - Open browser and connect", the portal opens, the video plays. |
| iOS, iPadOS, macOS | **Not tested** (no such devices). The video handler answers byte-range requests because Safari needs them, and that part is tested against a real uhttpd, but the real captive sheets have not been seen. |

### The current versions: `rickroll` 0.1.0-r5 with `luci-app-rickroll` 0.1.0-r5, local tests only

**These have not been installed on the router, and no phone or laptop has joined a network they
set up.** They change how `apply`, rotation, uploads, the portal page, the firewall rules and
activation and removal work. They have been tested with:

* the [stub test suite](#tests) and the Node tests;
* the built packages in an OpenWrt 25.12.5 x86_64 container with real `uci`, `apk`, `procd`,
  `rpcd`, `uhttpd` and BusyBox: install and upgrade (also from the versions that ran on
  hardware), `apply`, `portal_hostname`, refusal with
  other pending changes, reload failures, the lock, removal with a failing and a working
  teardown, and the permissions the LuCI page uses;
* the real `fw4` ruleset in Linux network namespaces, for what a guest can reach.

Not covered by any of that: a radio (rotation against a real netifd and hostapd), and the LuCI
page in a browser.

## Known limitations

* **Rotation restarts the radio.** Every network on the same radio drops for a few seconds at each
  rotation, including any non-decoy SSID there (an IoT or guest network, say). Use a longer interval,
  or put the decoys on a radio of their own.
* **Storage writes.** See [Flash wear](#flash-wear): the package itself writes nothing to storage
  while idle or during RAM-only rotations, but each `wifi reload` on the tested router wrote about
  1 MB, which adds up at short intervals.
* **Names fall back after other reloads.** RAM-only names exist in netifd's memory. After a reboot,
  or any network or wireless reload from elsewhere, the last *committed* names are on air until the
  next rotation.
* **Guests can look up names of your LAN devices.** They use the router's own dnsmasq, which
  answers for local names (`laptop.lan`) too. They cannot connect to those addresses.
* **The portal needs working DNS upstream**, since phones find it through DNS. Without upstream
  DNS, guests join but see no sign-in pop-up.
* **HTTPS to anywhere is refused**, on purpose: guests get no internet. A phone's HTTPS probes fail
  and it falls back on the plain-HTTP ones, which is what triggers the sign-in page.
* **Isolation is checked at points in time, not continuously.** `apply`, every scheduled or
  manual rotation and the boot sequence check it (see [Isolation](#isolation-it-fails-closed)).
  The restrictions on guests are loaded with every firewall load, but stopping the firewall
  removes them, and nothing reacts until the next check; with `rotate_interval 0` that is the next
  `apply` or reboot.
* **Uncommitted `uci` changes block it.** While `network`, `wireless`, `dhcp`, `firewall` or
  `uhttpd` has a pending change that rickroll did not make, it will not apply *or remove*
  anything (and with a pending `wireless` change it will not rotate). Commit or revert the change.
  LuCI's own "unsaved changes" are kept per browser session and do not count.
* **Not every failure is visible.** A failed `uci` write, commit or reload command is reported
  and retried, but some OpenWrt init scripts return success even if the service then fails to
  start. (`fw4 reload` is one: it succeeds even when the ruleset does not load, so the package
  runs `fw4 check` first and inspects the loaded ruleset afterwards.)
* **A failed teardown cannot stop `apk`.** See [Uninstalling](#uninstalling).
* **A firmware upgrade drops the package but keeps its Wi-Fi settings.** Disable rickroll before
  upgrading OpenWrt; see [Upgrading](#upgrading).
* **The packages are unsigned** and are not in any OpenWrt feed.
* **The portal port.** `apply` refuses a `portal_port` another service uses. A service installed
  later that listens on every address, and starts before the decoy interface is up, could take
  the port; guests' web requests would then reach that service. The next `apply` (every boot)
  logs a refusal.
* **`portal_hostname` resolves on the LAN as well** (dnsmasq is shared). It is optional and empty by default.
* **Boot log noise.** At boot, uhttpd may log `Invalid directory /tmp/rickroll/www` once, because
  the web root lives in RAM and is created a moment after uhttpd first reads its config. The
  portal's interface coming up reloads uhttpd and it works from then on. Harmless.
* **Firewall leftovers.** After uninstalling, empty `rickroll` chains may stay in the nft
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

**Save** and **Save & Apply** check every field; if one is invalid, neither the settings nor the
name list are saved (a chosen video may already have been uploaded; the video in use is not
touched). Otherwise:

* The **name list** is a plain file and is stored on either button. It is not part of LuCI's
  pending changes, so LuCI's revert or rollback does not undo it.
* A chosen **video** is uploaded on either button, under a new name in `/etc/luci-uploads`, and
  checked by the router before its path is accepted. A failed or refused upload is deleted and
  the video in use is not touched. The previous video is kept until the next replacement, so a
  rolled-back change still has its file.
* Everything else is staged by **Save** and takes effect on **Save & Apply**. If the router then
  refuses the configuration (below), the previous setup keeps running and the status block shows
  why under "Last problem".

The status block keeps what was asked for apart from what is the case: **Setting** is the saved
on/off switch, **State** is what the router is really doing (running, stopped, not running,
still broadcasting although disabled, broadcasting without firewall isolation, or unknown), and
**Broadcasting** lists the decoy networks netifd has on air, whatever the settings say by now.

**Rotate now**, under the name list, changes the names immediately using what is already saved;
it does not save your edits. It reports failure if the radio does not end up with the new names.

Everything else lives only in
`/etc/config/rickroll`, with defaults that work: name order (`ssid_order`: `random` or
`listed`), client isolation (`isolate`), per-network client cap (`max_clients`), whether
rotation also writes to storage (`rotate_persist`, default 0), the decoy network's address and
DHCP range (`ipaddr`, `dhcp_start`, `dhcp_limit`, `leasetime`, `advertise_portal`,
`portal_port`), an optional friendly portal name (`portal_hostname`, e.g. `free.wifi`; empty by
default), the portal page wording (`portal_title`, `portal_text`, `portal_button`) and logging
(`log_visitors`, `log_hostnames`).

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
* `portal_port` 1024-65535 and not used (running, or configured in uhttpd or dropbear) by
  another service.
* `ssid_count` 1-8, `ssid_order`, `isolate`, `rotate_persist`, `advertise_portal` (0 or 1),
  `max_clients`, the radio name, `portal_hostname`.
* The video file (below).

`enabled` itself must be `0` or `1`. A config that cannot be read, or any other value, is
refused; it is never taken to mean "disabled" and never tears anything down. `rotate` re-checks
the few values it uses.

### What it will and will not touch

* Only its own sections are changed or removed: `rickroll*` sections with a `rickroll_managed`
  marker. Firewall sections cannot carry a marker (fw4 warns about unknown options), so they
  count as its own only if another of its sections has one and their type, name and source are
  exactly what the package writes.
* It adds one file, `/etc/nftables.d/rickroll.nft` (below). A file of that name that it did not
  write is left alone, and `apply` refuses.
* It never commits, reverts or activates uncommitted `uci` changes made by someone else; it
  refuses instead. While disabled, with nothing installed, it changes nothing at all.
* A run is recorded as applied only if every `uci` write, commit and reload succeeded. Otherwise
  it says so, the status shows it, and the next run does it again.
* The portal page and video being served are replaced only by a run that succeeded. A failed
  change leaves the previous ones in place. (After a reboot there is nothing in RAM to keep, so
  the current settings' page is served even if that run fails.)

### Isolation: it fails closed

The decoy SSIDs are open to anyone, so they are only useful to a guest if the firewall keeps
that guest away from everything else.

* **What guests may do** is set by two small chains of the package's own, in
  `/etc/nftables.d/rickroll.nft`, which fw4 loads into its table every time: DHCP, DNS and the
  portal (through port 80) on the router, and nothing forwarded anywhere. In nftables a reject in
  any chain is final, so no other rule can widen this: not an earlier global accept, another zone,
  an extra rule in the zone `rickroll` or a port forward. (This also means such rules cannot be used
  to let guests reach something on purpose.)
* **Activation.** Before SSIDs are added, the *loaded* firewall ruleset must show those chains as
  written, and `br-rickroll` in the zone `rickroll` and no other, rejecting by default, with no
  forwarding and no rule in the zone letting it through to another network. The first activation
  therefore sets up the network and firewall, checks, and only then adds the wireless interfaces.
  If the firewall does not load, nothing is broadcast.
* **Lost later.** If `apply` or a rotation finds the isolation gone, it drops all traffic of
  `br-rickroll` with a small nft table of its own (`inet rickroll_block`), which needs no `uci`
  change. `apply` also takes the SSIDs off air and only brings them back once the check passes.
  A rotation refuses to reload the radio, and checks this before anything else, so bad settings, a
  disabled package or a pending edit do not skip it.
* **Boot.** `/etc/init.d/rickroll-guard` runs after the firewall and before the network starts,
  and blocks the decoy traffic if configured SSIDs would come up without isolation.
* **Disabling and uninstalling.** The SSIDs are removed first. The firewall zone, the network and
  the restriction chains stay until netifd confirms that no decoy network is on air; if it cannot (the radio reload fails,
  netifd does not answer), the teardown stops there and says so.

The check reads fw4's ruleset, so a router with another firewall will never activate. A
forwarding or an accept rule from the zone `rickroll` to another network counts as missing
isolation, and so does adding the decoy interface to a second zone (for example with "assign
firewall zone" in LuCI): the restriction chains would still hold, but the setup is not what the
package meant it to be.

### Locking

`apply` (including removal), the scheduled rotation and **Rotate now** share one `flock` lock
(`/tmp/rickroll.flock`). They run one after another, never at the same time: a second operation
waits (up to 3 minutes; 10 seconds for Rotate now) and then gives up with a message. The kernel
releases the lock when its holder ends, however it ends, so there is no stale lock to clean up.
`flock` needs no extra package: it is part of stock OpenWrt's BusyBox, and procd's own service
scripts use it (checked on 24.10 and 25.12 images).

## The video

The package ships **no media**, and this repository contains none (`.gitignore` blocks common
video extensions, and the Makefiles never reference one). Upload an MP4 or WebM you have the right
to use in the LuCI page, or set `media_path` in `/etc/config/rickroll` to a file already on the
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
the recorded real path with the recorded type. The portal page requests the video only after the
visitor presses the button. A path that does not exist yet is not an error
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
   rejects everything except DHCP and DNS, so guests reach neither the LAN, the router's other
   services nor the internet. No rule opens port 2080 itself: fw4 accepts the redirected
   connections on its own, and a direct connection to the port is refused.
5. That uhttpd serves the portal page at `/` and answers every other URL with
   `302 -> http://192.168.253.1/`. That is what the phones' connectivity probes
   (`generate_204`, `hotspot-detect.html`, `connecttest.txt`, ...) see, so they conclude they
   are behind a captive portal and pop up the sign-in page.
6. The video is served at `/video` by a small ucode handler (`media.uc`, via
   `uhttpd-mod-ucode`). uhttpd's own file handler ignores `Range` requests and does not pass
   that header to CGI scripts, and iOS Safari will not play a `<video>` without 206 responses.
7. `rotate` picks SSIDs from `/etc/rickroll/names.txt` and is run by a cron line the package
   manages (`# rickroll-managed`). To spare the storage, a rotation does **not** commit the new
   names: netifd applies staged uci changes on reload, so `rotate` stages the name of every decoy
   network, reloads the radio, checks via `ubus` that netifd has them on air, then reverts the
   staged changes (nothing is written to `/etc/config/wireless`). If netifd did not pick them up
   it commits as a fallback and logs it; `rotate_persist 1` always commits. If the radio is not up,
   or the reload fails, it reports failure. `apply` still commits (one write per settings change).

### Why not openNDS?

It would have worked, but: a bare `apk add opennds` (10.3.1) auto-starts it, enables it at
boot, defaults its gateway to `br-lan` and adds nft rules that redirect port 80 on the *main*
LAN, and also blocks IPv6 routing. Because this package ships disabled, a hard dependency on it
would have affected everyone's LAN even with the switch off, and uninstalling it leaves its nft
tables behind. The saving was about 0.7 MB flash and a couple of MB RAM, which is not the
reason; safety was.

## Flash wear

Measured on the tested router with 0.1.0-r1. **Its overlay is an ext4 USB stick (extroot), not the
router's internal NAND**, which has not been measured. `/sys/fs/ext4/<dev>/lifetime_write_kbytes`
was read before and after; the numbers are what the whole system wrote, not only this package:

| Case | Written |
|---|---|
| Enabled and idle, 5 minutes | 0 KiB |
| 10 rotations, default RAM-only mode | 11,776 KiB (about 1.2 MB each) |
| 10 rotations with `rotate_persist 1` | 13,136 KiB (about 1.3 MB each) |
| A plain `wifi reload radio0`, no package involved | about 1,068 KiB |

So almost all of the cost is the router's own `wifi reload`, which wrote roughly 1 MB every time
whatever the package did; avoiding the commit of the SSID names saves only the last ~0.1 MB. At the
default 15 minutes (96 rotations a day) that is about 1.1 MB x 96 = 105 MB a day, or **about 38 GB
a year**. Whether that matters depends on your storage; at 60 minutes it is about 9.6 GB a year, and
with `rotate_interval 0` the package writes nothing at all while running. The measurement was done
once, on one router and one filesystem. An internal UBIFS overlay, which compresses and wears
differently, may well give other figures.

## Responsible use and privacy

**Responsible use.** The decoy exists to play a joke video to people who join an open network
*you* are offering. Treat it accordingly:

* Run it on your own premises. Operating extra access points can be regulated where you live.
* The default names are jokes. Do not use names that imitate a real company, venue, ISP or
  authority, and do not use it to mislead people about who is running the network.
* The portal text ("Your connection requires verification.", editable) is deliberately
  deceptive in the way a joke is; the page has no form, asks for no password or personal data,
  and never will. Do not turn it into one.
* Guests get no internet, no access to your LAN, and of the router only DHCP, DNS and the portal.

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
* **Guests' DNS lookups do leave the router.** dnsmasq forwards them to your upstream resolver
  like anyone else's (from the router's address, over whatever route the router uses, a VPN
  included). Phones look up connectivity-check hosts and whatever their apps want, so that
  resolver sees those names.
* The package has no telemetry and sends nothing of its own anywhere.

## Tests

```sh
tests/run.sh                 # Linux: bash, flock, Python 3 (or PYTHON=/path/to/python)
SH=dash tests/run.sh         # run the package scripts under a stricter shell
node tests/luci-view.test.js # the LuCI page logic; needs only Node.js
node tests/portal.test.js    # the portal page's script
```

`tests/run.sh` runs the real, unmodified scripts in a throw-away fake root filesystem. It
rewrites their absolute paths into the sandbox and puts stubs first on `PATH`: a small `uci`
clone (`tests/stubs/uci.py`, which reads and writes real UCI files and tracks staged versus
committed changes), plus fake `logger`, `wifi`, `ubus`, `jsonfilter`, `ip`, `nft`, `fw4`,
`pidof`, `netstat`, `jshn.sh` and `/etc/init.d/*` that record what was called. They model what is
on air and what firewall ruleset is loaded, and note any moment a decoy SSID is on air without
isolation. Failures of `uci`, the reloads and the
radio can be injected. It covers enabling, no-op re-applies, setting
changes, rotation and the `#` placeholder (including that rotation leaves the committed
config untouched, and falls back to a commit if netifd does not take the staged names),
teardown and re-enable, refusing to overwrite foreign config (also leftovers of an older
hand-built setup), removal never touching a hand-built dnsmasq setup, cross-SSID bridge
isolation, `portal_hostname`, the visitor hook, status JSON and page rendering. Regression tests
for the validation and safety behaviour cover: the validation list above; other people's pending
changes surviving untouched; failed writes, commits and reloads, and their retry; a failed
teardown during uninstall; `enabled` values; firewall ownership and upgrade; the portal port;
rotation against what is really on air; video rules and replacement; the lock (busy, killed
holder, waiting, many contenders) and removal leaving nothing behind; a firewall that does not
load, at activation and later; teardown order; requested versus actual status; the guest
restriction chains; every early exit of `rotate`; and the portal being served after a failed
change.
The suite currently has **1,483 assertions**.

The tests contain no machine-specific paths; they need `bash`, a POSIX `sh`, `flock`, `python3`
(or `PYTHON=...`) and standard tools, so run them on Linux (Git Bash on Windows has no `flock`).
Symbolic-link and named-pipe cases are skipped where the platform cannot create them. A run takes
roughly 10 to 20 minutes (each fake `uci` call is a Python start-up). To mimic the router, run it with BusyBox's shell and applets:

```sh
mkdir bb; for a in awk sed grep tr cut sort head tail wc cmp md5sum basename dirname cat date uniq readlink; do
  ln -s "$(command -v busybox)" bb/$a; done
PATH="$PWD/bb:$PATH" SH="busybox sh" tests/run.sh
```

What it **cannot** tell you: how the real `uci`, `procd`, `netifd`, `fw4`, `uhttpd` and LuCI
behave. The stubs only model what the scripts rely on, so a green run means the logic is
self-consistent, not that it works on a router.

### Real-stack checks

`tests/real-range.sh` exercises `media.uc` against a real uhttpd (full download and md5, `0-1`,
open-ended, suffix, clamped, 416, multi-range and garbage fall back to 200, HEAD, 405, six
parallel downloads, missing file, and refusal of a replaced, linked or non-video file). It needs
`uhttpd`, `uhttpd-mod-ucode`, `ucode`, `ucode-mod-fs` and `curl`, so run it inside an OpenWrt
rootfs (e.g. a container of the official `openwrt/rootfs` image with those installed):
`sh tests/real-range.sh /path/to/media.uc`.
Keep `uhttpd`, `ucode` and `uhttpd-mod-ucode` at matching versions; a mismatch makes uhttpd
fail with "Unable to open ucode handler: Bad address".

`tests/real-firewall.sh` checks what a guest can reach: it loads a `fw4 print` ruleset and the
restriction file from an OpenWrt system with rickroll applied into a throw-away network namespace,
and connects from a guest namespace to ports on the router and a LAN host. It then adds rules that
would let a guest past the zone, and finally removes the restriction chains as a control. Needs
root; see the comment at its top.

## Installing

You need two files, `rickroll-<version>.apk` and `luci-app-rickroll-<version>.apk` (the LuCI page
is optional). Download them together with `SHA256SUMS` from this repository's Releases page, if
there is a release for the version you want, or [build them](#building). They are unsigned and
not in any OpenWrt feed.

On your computer, check the downloads and copy them to the router (`-O` because OpenWrt's SSH
server has no SFTP):

```sh
sha256sum -c SHA256SUMS
scp -O rickroll-*.apk luci-app-rickroll-*.apk root@192.168.1.1:/tmp/
```

Then on the router:

```sh
apk update
apk upgrade uhttpd uhttpd-mod-ubus     # keep these at the same version as the plugin below
cd /tmp
apk add --allow-untrusted ./rickroll-0.1.0-r5.apk ./luci-app-rickroll-0.1.0-r5.apk
apk list -I uhttpd uhttpd-mod-ucode    # must show the same version for both
```

**apk does not enforce that `uhttpd` and `uhttpd-mod-ucode` (the video handler) are the same
version, and a mismatch makes the handler fail to load** ("Unable to open ucode handler: Bad
address"), hence the upgrade first and the check afterwards.

It installs disabled. Choose a video and enable it in LuCI (Services -> Rickroll), or set
`media_path` and run `uci set rickroll.main.enabled=1; uci commit rickroll; /etc/init.d/rickroll reload`.
If `apply` refuses, `logread -e rickroll` says why.

## Upgrading

**A newer version of this package:** copy the new files to the router as above and `apk add` them
the same way. Your settings and name list are kept (apk may put the new defaults next to them as
`*.apk-new`, which you can delete). The configuration is applied again once: the decoy networks
go off air and come back, and anything else on that radio drops for a moment.

To go back to an older version, disable rickroll first, then install the older files. A direct
downgrade does not run the newer version's removal steps.

**OpenWrt itself (firmware upgrade):** disable rickroll first. An upgrade keeps `/etc/config`,
your name list included, but not packages you installed yourself, so the new firmware would
broadcast the open networks without this package's checks. Afterwards, install it again and
enable it.

## Uninstalling

Disabling it removes everything it added to the router's configuration and leaves it installed:
switch it off in LuCI, or run
`uci set rickroll.main.enabled=0; uci commit rickroll; /etc/init.d/rickroll reload`. To remove the
packages:

```sh
apk del luci-app-rickroll rickroll
```

That removes everything the package created: the decoy networks, bridge, firewall zone and
restriction file, web instance, DHCP entries, cron line and the files under `/tmp/rickroll`. It
deliberately keeps what you put there:

* `/etc/config/rickroll` and `/etc/rickroll/names.txt`, if you changed them (apk keeps modified
  config files; unmodified defaults are removed). Reinstalling resumes where you were, so with
  `enabled 1` the decoy comes back immediately.
* Your video. The package never deletes it; it lives wherever `media_path` points
  (normally `/etc/luci-uploads/`).

`apk` also removes dependencies that nothing else needs, which can include `uhttpd-mod-ucode`. A
later reinstall fetches it from the feed again; check the version pairing as under
[Installing](#installing).

**If the teardown fails** (other uncommitted changes, a failed commit or reload, SSIDs that
cannot be confirmed off air), the package's pre-removal script reports `TEARDOWN FAILED` and apk
prints an `ERROR`, but **apk removes the package anyway and still exits 0**. The decoy is then
still configured, so the script first copies what is needed to `/etc/rickroll/teardown`. Fix the
cause (`logread -e rickroll`), then run `sh /etc/rickroll/teardown/apply remove`.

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

Both packages are `noarch`, so any target's SDK produces the same contents. Built and checked
with the 25.12.5 `mediatek/filogic` SDK. Notes: the SDK may insist on `ncurses` (only needed for
`menuconfig`); and if you copy the package directories into `package/` instead of using a
`src-link` feed, the built package's `origin` field is `feeds/base/...` rather than an absolute
path on your build machine. The Makefile installs the script files with the executable bit,
and git stores it for the scripts that are run directly.

### Automated builds and releases

GitHub Actions ([ci.yml](.github/workflows/ci.yml)) runs the tests under bash and dash and builds
both packages with the OpenWrt 25.12.5 SDK on every push to `master`; the run's `packages`
artifact holds the two files and their `SHA256SUMS`. Pushing a tag `v<version>-r<release>` that
matches both Makefiles (for example `v0.1.0-r5`) also creates a **draft** release with those
files. Nothing is published until someone publishes the draft.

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

* The current versions still need to run on the router, with real clients.
* Untested: iOS / iPadOS / macOS captive sheets, 5/6 GHz decoys, other routers and targets,
  OpenWrt versions other than 25.12.5.
* Needs more time on the router: how it behaves over weeks (a soak test of 0.1.0-r1 is in progress).
* The flash-write numbers are from one router; measure yours with
  `/sys/fs/ext4/<dev>/lifetime_write_kbytes` before relying on a short interval.
* The decoy shares its radio with whatever else is on it; see [Known limitations](#known-limitations).
* Ideas for later, only if wanted: active schedule, autoplay, custom portal template.

## License

The Unlicense (public domain): do whatever you want. See `LICENSE`. This covers the code only; the
video you play is your own responsibility.
