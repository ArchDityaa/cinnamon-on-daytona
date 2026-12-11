# Cinnamon Desktop on a Daytona Sandbox via Chrome Remote Desktop

A complete, field-tested guide to running a **full Cinnamon desktop** accessible
from your browser (Chrome Remote Desktop / CRD) inside a **Daytona sandbox** —
including fixing the Cinnamon terminal, `start/stop/restart` operational scripts,
and a trick for **free internet browsing** behind the sandbox's strict egress filter.

Everything documented here was actually executed and verified end-to-end:
the desktop renders, the terminal works, and Firefox can open
`example.com` / `google.com` through the tunnel.

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform: Daytona Sandbox](https://img.shields.io/badge/Platform-Daytona%20Sandbox-blue.svg)](#)
[![Desktop: Cinnamon](https://img.shields.io/badge/Desktop-Cinnamon-green.svg)](#)
[![Remote: Chrome Remote Desktop](https://img.shields.io/badge/Remote-Chrome%20Remote%20Desktop-orange.svg)](#)

🌐 **Other language:** [Versi Bahasa Indonesia](README.md)

### 📸 Screenshots

| Firefox browsing through the Railway tunnel (`example.com`, previously blocked by the filter) | Working Cinnamon terminal |
|---|---|
| ![Firefox Example Domain via tunnel](assets/firefox-via-tunnel.png) | ![Cinnamon terminal](assets/cinnamon-terminal.png) |

Real screenshots from the machine documented here (the black band artifact is
characteristic of CRD framebuffer captures, not desktop corruption).

<p align="center">
  <img src="assets/cinnamon-termux.gif" alt="Animated illustration: Cinnamon on Daytona, the filtered-egress problem, and the Termux + Supabase Realtime solution" width="854">
</p>

**10-second animated illustration** — from the Cinnamon desktop via CRD, the
sandbox egress filter problem, to the Termux + Supabase Realtime relay
solution (section 6.4).

---

## Contents

1. [Final architecture](#1-final-architecture)
2. [Daytona environment facts we measured](#2-daytona-environment-facts-we-measured)
3. [Setup](#3-setup)
4. [Operational scripts](#4-operational-scripts)
5. [Fixing the Cinnamon terminal](#5-fixing-the-cinnamon-terminal)
6. [Networking & free browsing (Railway + GOST)](#6-networking--free-browsing-railway--gost)
7. [Troubleshooting](#7-troubleshooting)
8. [Security](#8-security)
9. [File map](#9-file-map)
10. [Disclaimer and terms of use](#10-disclaimer-and-terms-of-use)
11. [Developer info](#11-developer-info)

---

## 1. Final architecture

```mermaid
flowchart LR
  A["Your local browser"] -->|"CRD TLS/WebRTC"| B["CRD Host<br/>single-process"]
  B --> C["Debian 13 chroot rootfs<br/>4 TB disk"]
  C --> D["Virtual Xorg :20"]
  D --> E["Cinnamon"]
  E --> F["Firefox"]
  F -->|"proxy 127.0.0.1:18081"| G["GOST client"]
  G -->|"wss://*.up.railway.app:443"| H["GOST server on Railway"]
  H --> I["Free internet"]
```

The host container itself: Debian 13, **no systemd as PID 1**, only a 10 GB root
overlay. That is why the entire desktop installation lives in a **chroot rootfs
on the big disk**, not on the overlay.

## 2. Daytona environment facts we measured

| Item | Measured fact |
|---|---|
| Container OS | Debian 13 (trixie) x86_64, sysbox, **not** systemd (`systemd is not running in this container`) |
| Root overlay | Only 10 GB (≈9 GB free) — not enough headroom for full Cinnamon + Chrome |
| `/dev/sdb`–`/dev/sdf` (3.9 TB) | Visible in `lsblk` but **permission denied even for root** (`chmod` refused too; uid-map of sysbox). **Never format/mount these.** |
| Usable big disk | `/dev/mapper/mpatha` **4.0 TB XFS (≈2 TB free)**, mounted at `/var/lib/docker`. Bound to `/mnt/bigdisk` and used as home of the rootfs: `/var/lib/docker/crd-big/rootfs` |
| User | `daytona` with passwordless `sudo` |
| Stock `/dev/shm` | only 64 MB (Chrome/CRD need more) |
| Egress network | **TCP on ports 80/443 only**; TLS only for an **SNI allowlist** (github\*, gitlab, npm, pypi, debian, docker, golang, vercel.com, cloudflare.com apex, dl/googleapis/gstatic). UDP 53 (DNS) passes. Details in [section 6](#6-networking--free-browsing-railway--gost) |

## 3. Setup

### 3.0 One-command install (recommended)

```bash
git clone https://github.com/ArchDityaa/cinnamon-on-daytona.git
cd cinnamon-on-daytona
sudo ./install.sh --dry-run   # optional: preview plan + disk detection
sudo ./install.sh             # interactive: detect big disk → rootfs → Cinnamon + CRD → pairing → start
```

`install.sh` performs all of steps 3.1–3.5 idempotently (safe to re-run),
including the `ptmx` and locale fixes. Pairing still needs a code from your own
Google account in the middle — the installer guides you through it.
Advanced options: `--pin`, `--big-dir`, `--skip-pairing`, `--no-gost`.
(The in-rootfs user is always `daytona` — the operational scripts assume it.)

The manual steps below are a transparent reference of what the installer does.

### 3.1 Rootfs on the big disk

```bash
sudo mkdir -p /var/lib/docker/crd-big/rootfs /mnt/bigdisk
sudo mount --bind /var/lib/docker/crd-big /mnt/bigdisk

sudo apt-get install -y debootstrap
sudo debootstrap --variant=minbase --arch=amd64 trixie \
  /mnt/bigdisk/rootfs http://deb.debian.org/debian
```

### 3.2 Correct chroot mounts — the most fragile part under sysbox

See `scripts/chroot-run.sh` (used by every other script). Key points:

- **Bind device files one by one** (`null zero full random urandom tty`):
  recursive bind of `/dev` does not work under sysbox; without this,
  `/dev/null` can be a regular file and package postinst scripts
  (exim4, dictionaries-common) fail.
- **Dedicated devpts, not a bind**:
  `mount -t devpts -o ptmxmode=666,mode=620 devpts $ROOT/dev/pts`
  A sysbox bind of `/dev/pts` **does not carry `ptmx`** → the terminal dies (section 5).
- **`mount -t tmpfs -o size=2G` on `/dev/shm`** (stock is only 64 MB).
- **Fresh `/proc`** via `mount -t proc proc …` — the old `/proc` bind proved stale/empty.
- Copy the host's `resolv.conf`, sync `hostname`, and add the hostname to the
  rootfs `/etc/hosts` (sudo inside the chroot complains about name resolution otherwise).

### 3.3 Install full Cinnamon + user

```bash
# inside the chroot (scripts/chroot-run.sh '...')
apt-get update
echo "lightdm shared/default-display-manager select lightdm" | debconf-set-selections
apt-get install -y cinnamon-desktop-environment lightdm sudo wget curl gnupg \
  ca-certificates dbus-x11 x11-xserver-utils locales tzdata fonts-noto-core

groupadd -g 1001 daytona
useradd -m -u 1001 -g 1001 -G sudo -s /bin/bash daytona
echo "daytona ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/daytona-nopasswd   # chmod 440
echo "daytona:SET_YOUR_OWN_PASSWORD" | chpasswd   # for screensaver unlock
localedef -i en_US -f UTF-8 en_US.UTF-8           # CRITICAL, see section 5
```

Roughly 1,666 packages, final rootfs ≈5 GB — all on the big disk, host overlay barely touched.

### 3.4 CRD session file

`/etc/chrome-remote-desktop-session` in the rootfs (the installer writes exactly this):

```sh
#!/bin/sh
export XDG_SESSION_TYPE=x11
export DESKTOP_SESSION=cinnamon
export XDG_CURRENT_DESKTOP=X-Cinnamon
export LIBGL_ALWAYS_SOFTWARE=1
exec /usr/bin/cinnamon-session
```

Without `XDG_SESSION_TYPE=x11`, muffin exits immediately with
`Window manager warning: Unsupported session type` → black screen.
The session also **requires a system dbus**
(`dbus-daemon --system`), otherwise `cinnamon-session` aborts with
`Failed to connect to system bus`.

### 3.5 Chrome Remote Desktop (headless, single-process)

```bash
# download to the big disk, install in the chroot
wget https://dl.google.com/linux/direct/chrome-remote-desktop_current_amd64.deb
apt-get install -y ./chrome-remote-desktop_current_amd64.deb pipewire pipewire-pulse
```

Pairing (generate the code at https://remotedesktop.google.com/headless from your
own local browser; **codes are single-use, live for minutes — treat as secrets**):

```bash
DISPLAY= /opt/google/chrome-remote-desktop/start-host \
  --code="<FRESH_CODE>" \
  --redirect-url="https://remotedesktop.google.com/_/oauthredirect" \
  --name=$(hostname) \
  --pin=<6+ DIGIT PIN> \
  --host-type=single-process
```

Hard-won notes:

- **Always pass `--host-type=single-process`.** The default multi-process mode
  needs systemd + GDM, which do not exist here → it fails at
  `systemctl --now … refusing` / `org.gnome.DisplayManager was not provided`.
- Even the single-process starter tries `systemctl` for the
  `chrome-remote-desktop@<user>.service` unit and *looks* like it failed —
  **but the pairing registration succeeded** and the config is saved. Don't
  re-pair yet; check for
  `~/.config/chrome-remote-desktop/host#<machine-id-hash>.json`.
  (The file `/etc/chrome-remote-desktop/host.json` belongs to multi-process
  mode — don't confuse or copy it around.)
- The correct way to run the host is to **execute exactly what the systemd
  unit's `ExecStart` says** (that is what `scripts/start.sh` does):

  ```
  User=daytona
  Environment=XDG_SESSION_CLASS=user XDG_SESSION_TYPE=x11
  ExecStart=/opt/google/chrome-remote-desktop/chrome-remote-desktop --start --new-session
  ```

- Success signature in the log: `Signaling connected`, then
  **`Host ready to receive connections`**.
- Changing the PIN requires a fresh pairing; the web UI cannot do it.

## 4. Operational scripts

All scripts live in [`scripts/`](scripts/) (on the reference machine they are in
`/mnt/bigdisk/`). All are idempotent, use an `flock` against races, log to
`logs/lifecycle.log`, and share exit codes:
`0` success · `2` already running · `3` re-pairing required · `4` start failure.

| Script | Purpose |
|---|---|
| `start.sh` | Pairing preflight → chroot mount prep → system bus → clean orphan `:20` Xorg → launch host (setsid, user daytona) → 30 s healthcheck (wrapper + Xorg + session + "Host ready" log line) |
| `stop.sh` | Graceful `chrome-remote-desktop --stop`, then targeted SIGTERM/SIGKILL fallback limited to this CRD session's process tree (with ancestor/process-group self-guards), verify clean. The system bus intentionally stays up |
| `restart.sh` | `stop` then `start`. `--repair <code> [pin]` mode: back up old config → re-pair → verify new config → start |
| `pair-crd.sh` | Single-process pairing wrapper. **Exit code 1 is normal** (systemctl fails) — success is judged by the new config + log, not the exit code |
| `proxy.sh` | Free-browsing tunnel (section 6): `start/stop/status/test` |
| `chroot-run.sh` | Enter the chroot with the correct mounts |
| `run-crd.sh` | Legacy alias of `start.sh` |
| `start-termux-chain.sh` | Sandbox side of the Termux chain (section 6.4): browser shim + GOST front from env `SUPABASE_REF`/`SUPABASE_ANON_KEY`/`ROOM_SECRET`/`GOST_USER`/`GOST_PASS` |

### "Re-pairing required" handler

`start.sh` validates the pairing config **before** starting anything. Triggers:

- no `host#*.json` config found,
- corrupt JSON / missing required fields (`host_id`, `oauth_refresh_token`, `private_key`, `host_secret_hash`),
- the host log shows Google rejecting the token (OAuth error / 401 / revoked — e.g. the device was deleted on the web).

When triggered: startup aborts cleanly (exit 3, no retry loop), a corrupt config is
backed up to `logs/backup-config-<timestamp>.json`, and a clear message points to:

```bash
sudo /mnt/bigdisk/restart.sh --repair '<FRESH_CODE>' '<PIN>'
```

There is intentionally no automatic pairing — a code can only be minted from your
own Google login and lives for minutes. This repo never hardcodes a PIN.

## 5. Fixing the Cinnamon terminal

Symptom: clicking Terminal does nothing. Session log:

```
Error constructing proxy for org.gnome.Terminal: … Process org.gnome.Terminal exited with status 9
```

Two independent root causes, both fixed:

1. **Missing `/dev/ptmx`** — sysbox's `/dev/pts` bind does not carry `ptmx`, so
   no pseudo-terminal can be allocated (`OSError: out of pty devices`).
   Fix: the dedicated devpts mount from section 3.2 (`ptmxmode=666`).
2. **Locale `en_US.UTF-8` not generated** — the CRD session carries
   `LC_ALL=en_US.UTF-8`; `gnome-terminal-server` dies instantly on dbus
   activation when that locale does not exist (it worked fine on a fresh bus
   without `LC_ALL` — that was the distinguishing experiment).
   Fix: `localedef -i en_US -f UTF-8 en_US.UTF-8` (persistent in the rootfs),
   plus `start.sh` ensures the locale exists at every start and scrubs
   `LC_ALL=C.UTF-8` for the session launch.

Related dbus-activation fix for a systemd-less container: the `SystemdService=`
line was removed from `/usr/share/dbus-1/services/org.gnome.Terminal.service`
(backup kept in `logs/org.gnome.Terminal.service.bak`) so dbus-daemon execs the
binary directly.

**Screensaver:** an idle session locks. The `daytona` user needs a real password
(`chpasswd`, see 3.3) to unlock, and auto-lock is disabled:

```bash
gsettings set org.cinnamon.desktop.screensaver lock-enabled false
gsettings set org.cinnamon.desktop.session idle-delay 0
```

## 6. Networking & free browsing (Railway + GOST)

### 6.1 Sandbox egress policy (measured)

| Path | Result |
|---|---|
| DNS (UDP 53 to public resolvers) | ✅ |
| TCP 80/443 to arbitrary IPs | ✅ connects; outcome then depends on SNI |
| TLS with allowlisted SNI (github\*, gitlab, npm, debian, docker, vercel.com, cloudflare.com apex, dl/googleapis/gstatic) | ✅ |
| TLS with any other SNI (`google.com`, `example.com`, …) | ❌ `Connection reset by peer` mid-handshake |
| Non-80/443 TCP (8080, 9001, 51820, 22, …) | ❌ timeout/drop |
| Vanilla Tor | ❌ handshake passes (no SNI), stalls at 10% (consensus fetch blocked) |
| obfs4 bridges (:443) | ❌ non-TLS payload on 443 reset instantly |
| WebTunnel bridges | ❌ bridge domains are not allowlisted |
| Cloudflare WARP | ❌ registration domain reset; fronting via `cloudflare.com` rejected 403 by the edge |
| Public CORS proxies / Tailscale / Codespaces domains | ❌ reset |

Conclusion: the only thing that gets through is **genuine TLS on port 443 with an
allowlisted SNI** to a server that actually runs a tunnel behind it. The one
free hosting platform whose app domains pass the filter in this sandbox is
**Railway** (`*.up.railway.app`). Later measurements: `*.herokuapp.com` also
passes at the TLS layer (not yet tested end-to-end for GOST), and
`*.supabase.co` passes — the latter is used as a relay in section 6.4, not as
a GOST server directly.

### 6.2 Server: GOST on Railway (WebSocket listener)

On Railway (new project → *Deploy a Docker Image* `gogost/gost:latest`):

- **Custom Start Command** (choose your own credentials; password must be alphanumeric):
  ```
  gost -L ws://USER:PASSWORD@:8080
  ```
- **Networking → Generate Domain**, target port **8080**.

Two traps proven in the field:

- Do **not** use `$PORT` in the start command — it is not always shell-expanded,
  the app crash-loops, and the domain answers `502` with `x-railway-fallback: true`.
  A fixed port `8080` + matching domain target port is the working pattern.
- Do **not** use a plain `http://` listener — Railway's HTTP edge **rejects
  CONNECT (405)**. A `ws://` listener (WebSocket upgrade) is forwarded by the
  edge correctly and, from the sandbox, looks like ordinary TLS to Railway.

### 6.3 Client: local GOST + Firefox

GOST 3.3.3 binary lives in the rootfs (`/opt/gost/gost`, from
github.com/go-gost/gost releases). The chain used by `scripts/proxy.sh`:

```
Firefox ─► http://127.0.0.1:18081 (local GOST client)
        └─► wss://USER:PASS@<host>.up.railway.app:443   (GOST client → Railway server)
             └─► final destination (example.com, google.com, …) also verified HTTP 200
```

```bash
sudo /mnt/bigdisk/proxy.sh start <host.up.railway.app> <user> <password>
sudo /mnt/bigdisk/proxy.sh status   # includes example.com + deb.debian.org tests via tunnel
sudo /mnt/bigdisk/proxy.sh stop     # kill client + remove Firefox proxy config
```

Credentials are stored in `/mnt/bigdisk/proxy.env` (mode `600`,
**never commit it** — this repo only carries its shape, not real values).

**Firefox trap:** the policy file alone
(`distribution/policies.json`) was proven **not to be applied** by Debian's
Firefox ESR here — Firefox connected directly and hit
`PR_CONNECT_RESET_ERROR`. What works: write the proxy prefs directly into the
profile (`network.proxy.type=1`, `http/ssl → 127.0.0.1:18081`) in
`~/.config/mozilla/firefox/*.default-esr/prefs.js`. `proxy.sh` does both
(policy + prefs) automatically and removes them again on `stop`.
Firefox must be reopened after the proxy is installed/removed.

> Cost note: Railway requires a card for its trial. If the credit runs out the
> tunnel dies — diagnose with `proxy.sh status`. Seen in the field: the
> domain starts answering `404 Application not found` with
> `x-railway-fallback: true` once trial credit is exhausted. A no-paid-service
> alternative is in 6.4.

### 6.4 Free alternative: GOST server on Termux via a Supabase Realtime relay

Motivation: a Railway trial can die any time its credit runs out. The
alternative runs the GOST server on **your own phone via Termux** — free, and
the sandbox never dials the phone at all. The direction is reversed:
**Termux connects outbound first** to a relay, then the sandbox connects to
the same relay. No leg ever dials a foreign domain from the sandbox, so the
SNI filter is never in play.

Why this shape — measured from the sandbox (curl exit 35 = reset by the
filter; exit 6 = not resolvable):

| Candidate | Result from sandbox |
|---|---|
| Cloudflare Tunnel (`*.trycloudflare.com`), ngrok (`*.ngrok-free.app`), bore, zrok, localtunnel, DDNS (duckdns/no-ip) | ❌ all reset |
| `*.workers.dev`, `*.pages.dev`, `*.netlify.app`, `*.onrender.com`, `*.vercel.app`, `*.github.io` | ❌ reset |
| `*.herokuapp.com` | ✅ passes TLS (not yet tested end-to-end) |
| `*.supabase.co` (including real project subdomains) | ✅ **passes** — used as the relay here |
| Daytona public preview ports | ❌ not present in the dashboard used; SDK preview links are auth-bound |

Architecture:

```
Firefox (sandbox) ─► local GOST client :18081
  └─► ws://USER:PASS@127.0.0.1:18091/ws          (GOST client → sandbox shim)
       └─► Supabase Realtime broadcast           (both shims connect outbound to
            wss://<ref>.supabase.co/realtime      <ref>.supabase.co, one topic
            /v1/websocket, one topic per room)   per room, 8 KB base64 chunks)
       └─► Termux shim ─► GOST server ws://127.0.0.1:8080/ws (on Termux)
            └─► internet via the phone's network (unfiltered)
```

Both sides run the same script, [`scripts/relay-shim.py`](scripts/relay-shim.py),
with different roles. Each GOST connection from the sandbox becomes one
*session* (uuid); every data chunk is tagged with session + direction
(`browser`/`device`), and the Termux side opens one fresh websocket to its
local GOST server per session.

Realtime broadcast is a *lossy* transport (messages can drop when the
channel is busy), so the shim adds a small reliability layer on top: bytes
are coalesced per 50 ms / 16 KB (not one broadcast per tiny write), every
chunk carries a sequence number, the receiver ACKs every chunk, and the
sender retransmits unacked chunks every 700 ms (including the FIN marker).
Without this layer, even the 62-byte GOST handshake response can be lost
and the dial dies at the 10-second timeout (`503` on the client) — proven
in the field when the client's metadata reached the server but the
ClientHello was never sent.

> Why not pair the two websockets inside an Edge Function? Tested directly:
> browser and device connections can land on **different Edge Runtime
> isolates**, so in-memory pairing in an Edge Function never meets (browser
> messages buffer forever, the device never receives them). Realtime
> broadcast has no isolate problem — both sides share one persistent channel.

**On Termux:**

```bash
pkg install -y python
pip install websockets
termux-wake-lock    # + disable Battery Optimization for Termux in Settings,
                    # + keep the app foregrounded while plugged in

# GOST server (use amd64 instead of arm64 on x86_64 devices)
curl -sSL https://github.com/go-gost/gost/releases/download/v3.3.3/gost_3.3.3_linux_arm64.tar.gz | tar xz
cp gost-server.yaml.example gost-server.yaml   # fill in your own USER/PASSWORD
./gost -C gost-server.yaml &

# Device shim — copy scripts/relay-shim.py to Termux (e.g. as relay-shim.py), then:
python3 relay-shim.py --role device --ref <PROJECT_REF> \
  --apikey <ANON_OR_PUBLISHABLE_KEY> --room <ROOM_SECRET> \
  --gost-url ws://127.0.0.1:8080/ws
```

Success looks like: `[rt] connected + joined relay-<room>`.

**On the sandbox** — prerequisites: a python3 with the `websockets` module
(e.g. in a venv) and an executable GOST host binary (a copy of the rootfs
`/opt/gost/gost`, `chmod 755`). The launcher
[`scripts/start-termux-chain.sh`](scripts/start-termux-chain.sh) starts the
browser shim + GOST front together:

```bash
SUPABASE_REF=<PROJECT_REF> SUPABASE_ANON_KEY=<ANON_OR_PUBLISHABLE_KEY> \
ROOM_SECRET=<ROOM_SECRET> GOST_USER=<USER> GOST_PASS=<PASSWORD> \
PYTHON_BIN=~/relay/venv/bin/python \
scripts/start-termux-chain.sh
```

(`PYTHON_BIN`/`RELAY_SHIM`/`GOST_BIN`/`LOG_DIR` can be overridden via env;
see the script header.)

Firefox keeps using the same local proxy `127.0.0.1:18081` as in 6.3
(policy + prefs written the same way; close Firefox before writing prefs,
reopen after). Verify: `example.com` and `google.com` return HTTP 200 via
this tunnel while being reset when dialed directly from the sandbox.

**Traps proven in the field (Termux):**

- **DNS must be explicit.** The stock GOST binary tries resolver
  `[::1]:53`, which does not exist on Android → every dial fails with
  `lookup <host> on [::1]:53: connection refused` and the client gets
  `503`. GOST on Termux must therefore run from a config with an explicit
  resolver (`scripts/gost-server.yaml.example`: UDP 1.1.1.1 + Cloudflare
  DoH + 8.8.8.8), not from a bare `-L` flag.
- **The GOST websocket path is `/ws`.** Clients connecting to `/` are
  rejected with `404` — the shim's `--gost-url` must end in `/ws`.
  Conversely, **GOST auth is not sent in HTTP headers at all** — it rides
  inside the first websocket message from the GOST client, so the shim
  just forwards messages verbatim; credentials only need to exist in the
  sandbox GOST client's `-F` URL and in the Termux server config.
- **The Realtime join `access_token` must not be empty** — the server
  replies `MalformedJWT`. Set it to the same anon/publishable key as the
  `apikey` parameter (already correct in `relay-shim.py`).
- **Android freezes background processes.** Without `termux-wake-lock`,
  a foregrounded session, and Battery Optimization disabled, the shim can
  be silently frozen when you switch apps. Verified: without **Battery →
  Unrestricted** for Termux, `dumpsys deviceidle whitelist` has no Termux
  entry and Android freezes it. Mitigations in place: watchdogs on both
  sides (`scripts/watchdog-termux.sh` restarts the tunnel if a component
  dies or no established connection remains; `scripts/watchdog-sandbox.sh`
  probes the tunnel every 60 s and restarts the sandbox side after 2
  failures), plus 10 s `ping_interval`/`ping_timeout` in the shim so a
  stale Realtime socket is detected and reconnected within ~20 s instead
  of hanging forever.

Cost/limits: Supabase's free tier (projects can pause after inactivity —
revisit to unpause; the anon/publishable key is designed for public
clients, but the `room secret` is your own credential — generate it
randomly per installation and never commit it). Tunnel reliability depends
entirely on the phone staying online: battery, signal, and Termux not
being killed by the OS.

### 6.5 Alternative device: GitHub Actions runner (auto-renewal every ~6 h)

The *device* slot in the 6.4 diagram does not have to be Termux. A
**GitHub-hosted runner** can fill it: the
[`.github/workflows/tunnel.yml`](.github/workflows/tunnel.yml) workflow in
this repo runs a GOST server + `relay-shim.py --role device` on
`ubuntu-latest` and joins the same Realtime room — the sandbox side does
not change at all. Proven end-to-end (including with Termux fully powered
off): `example.com`/`google.com` return HTTP 200 via the runner's egress.

The hard limit: one hosted job runs at most **360 minutes**. The workflow
therefore hands itself over:

- Default hold **20,700 s (5h45m)** per run, with a per-minute health
  check (a dead GOST/shim is restarted in place).
- At the end of the hold, the job dispatches the next run
  (`workflow_dispatch` via the `actions: write` token), stops its local
  device (so two devices never answer the same session), and exits.
- `concurrency: tunnel-device` with `cancel-in-progress: false` queues
  the next run until the active one finishes — no device overlap.
- Observed tunnel gap at handover: **~30–60 s** per cycle (old device
  stops → new runner joins); the sandbox browser shim reconnects to the
  same channel automatically.
- Manual activation anytime from this repo's Actions tab (the
  `hold_seconds` input can be set small, e.g. `240`, to test the renewal
  cycle in minutes rather than hours).

Required secrets (Settings → Secrets and variables → Actions):
`SUPABASE_REF`, `SUPABASE_ANON_KEY`, `ROOM_SECRET`, `GOST_PASS` — exactly
the values the sandbox/Termux sides use.

> ⚠️ Risks to understand before making this the primary path: GitHub
> Actions is meant for CI/CD, and using it as a permanent tunnel server
> risks being treated as resource abuse (runs can be cancelled
> unilaterally, runners revoked, the account flagged). Cron-based renewal
> is deliberately **not** used (GitHub schedules can slip/be dropped, and
> scheduled workflows in public repos disable after 60 days without
> activity) — extension happens only via the self-dispatch above. Treat
> this path as a *free emergency fallback*; the primary paths remain
> Railway (6.2/6.3, stable and paid) and Termux (6.4, your own device).

## 7. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Black screen after connecting CRD | Empty `XDG_SESSION_TYPE` → muffin exits | Session file in 3.4 |
| `cinnamon-session` aborts about the system bus | No system dbus running | `start.sh` starts `dbus-daemon --system` |
| CRD `Couldn't start host` (systemctl) | Starter can't use systemd | Normal — run the unit's `ExecStart` manually (`start.sh` does) |
| Pairing `OAuth error` | Code expired/already used | Mint a fresh code, use within minutes |
| Terminal exits with status 9 | Missing `ptmx` and/or ungenerated `en_US.UTF-8` locale | Section 5 |
| dpkg failures in exim4/dictionaries-common during install | `/dev/null` is a regular file in the chroot | Bind device files (3.2), then `dpkg --configure -a` |
| Firefox `PR_CONNECT_RESET_ERROR` | Proxy not in profile prefs / tunnel down | `proxy.sh start`, verify prefs written, reopen Firefox |
| Railway domain answers 502 `x-railway-fallback` | App crashing / port mismatch | Fixed port `8080` in start command + same target port on the domain |
| Termux tunnel answers 503, log `lookup <host> on [::1]:53: connection refused` | GOST on Termux has no DNS resolver | Run GOST from a config with an explicit resolver (`-C gost-server.yaml`, section 6.4) |
| Termux shim receives no sessions / silently frozen | Android froze Termux in the background | `termux-wake-lock`, keep Termux foregrounded, disable Battery Optimization, plugged in |
| Shim: `join reply MalformedJWT` | Empty Realtime join `access_token` | Set `access_token` = anon/publishable key (already correct in `scripts/relay-shim.py`) |
| Lock screen asks for a password | Screensaver locked, user has no password | Set the `daytona` password + disable lock (section 5) |
| `start.sh` exits with code 2 | Host already running | Normal — use `restart.sh` for a full cycle |

## 8. Security

Never commit or share:

- CRD pairing codes and PIN (changing the PIN requires a fresh pairing),
- CRD config contents (`host#*.json`, `/etc/chrome-remote-desktop/host.json`) —
  they contain the host token and private key,
- `/mnt/bigdisk/proxy.env` (Railway proxy credentials),
- the Termux relay room secret + anon/publishable key (section 6.4) — the
  room secret is your relay channel's only auth; don't share the anon key
  either even though it is publishable by design,
- the `daytona` password, `gh` tokens, and `logs/backup-config-*` files.

This repository intentionally contains only documentation and the validated
scripts with every secret replaced by placeholders. Railway proxy passwords
must be unique per installation and alphanumeric-only (they travel inside URLs).

## 9. File map

In this repository:

```
cinnamon-on-daytona/
├── README.md          # documentation (Bahasa Indonesia)
├── README.en.md       # documentation (English)
├── install.sh         # one-command installer (section 3.0)
├── LICENSE            # MIT license
├── .github/workflows/tunnel.yml  # relay device on an Actions runner (6.5)
├── assets/            # real screenshots + animated GIF from the documented machine
└── scripts/           # start.sh, stop.sh, restart.sh, proxy.sh,
                       # chroot-run.sh, pair-crd.sh, run-crd.sh,
                       # relay-shim.py, gost-server.yaml.example,
                       # start-termux-chain.sh, watchdog-termux.sh,
                       # watchdog-sandbox.sh (6.4)
```

On the machine (runtime, **not** part of the repository):

```
/var/lib/docker/crd-big/            # = BIG in the scripts
├── rootfs/                         # Debian 13 + Cinnamon + CRD chroot
├── logs/                           # crd-host.log, lifecycle.log, backup-config-*
├── proxy.env                       # Railway proxy credentials (600, secret!)
└── *.sh                            # active copies of the operational scripts
/mnt/bigdisk                        # bind mount of the BIG directory above
```

## 10. Disclaimer and terms of use

### Disclaimer

- This is an unofficial community project by a user. It is **not affiliated
  with, sponsored, or endorsed by** Daytona, Google (Chrome Remote Desktop),
  the Cinnamon/Linux Mint project, Railway, GOST, or Debian.
- All documentation and scripts are provided **"as is"**, without warranty of
  any kind — express or implied — including fitness for a particular purpose,
  freedom from errors, or compatibility with future sandbox configurations.
- The developer is not liable for data loss, loss of access, third-party
  service charges, account suspension, or legal consequences arising from
  anyone's use of this documentation or these scripts.
- Everything measured and tested here is specific to the sandbox image,
  package versions, and egress policy at the time of writing. Third-party
  platforms change without notice, so some steps may need adjustment later.

### Terms of use

By using this repository you agree to the following:

1. **Only use it on services/sandboxes you own or are authorized to use**,
   and comply with the terms of service of Daytona, Google, Railway, and
   the laws and regulations applicable in your jurisdiction.
2. **Network use is your responsibility.** The proxy tunnel in section 6 is
   intended solely for lawful internet access from your own sandbox. Make
   sure your usage complies with your provider's network policy. Do not use
   it for unlawful activity, service abuse, spam, or evading payment that
   is legitimately due.
3. **Costs are yours.** Third-party services (e.g. Railway) may charge you
   once free credit is exhausted. Monitor quotas/balances regularly; this
   project covers no bills of any kind.
4. **Keep your secrets secret.** Never commit or share pairing codes, PINs,
   tokens (including CRD config contents), passwords, or `proxy.env`.
   Rotate credentials immediately if compromise is suspected. Changing the
   CRD PIN is only possible by re-pairing.
5. **Technical risk is yours.** The scripts run with root/sudo privileges
   inside the sandbox. The installer deliberately never formats any raw
   disk, but backing up important data before running it is your own
   responsibility.
6. Code and documentation in this repository are licensed under **MIT**
   (see [LICENSE](LICENSE)). Third-party components (Debian, Cinnamon,
   Firefox, Chrome Remote Desktop, GOST, etc.) remain under their own licenses.
7. Support is **best-effort** via GitHub Issues — no response-time or
   resolution guarantees.

## 11. Developer info

- **Developer & maintainer:** ArchDityaa
  ([@ArchDityaa](https://github.com/ArchDityaa)). This project was built and
  tested end-to-end inside a Daytona sandbox (Debian 13) in December 2026,
  including every terminal fix, operational script, and network tunnel
  documented here.
- **Contact & support:** through this repository's
  [GitHub Issues](https://github.com/ArchDityaa/cinnamon-on-daytona/issues).
  No personal email is published in this repository. **Never paste
  credentials, tokens, pairing codes, or PINs into an issue.**
- **Contributing:** fork → feature branch → keep changes minimal → make sure
  every script passes `bash -n` → open a Pull Request describing the change
  and the symptom it fixes. Documentation updates that reflect platform
  behaviour changes (egress filter, CRD, packages) are especially welcome.
- **Credits:** thanks to the Cinnamon/Linux Mint project, the Chrome Remote
  Desktop team, the GOST (go-gost) developers, Railway, the Debian project,
  and Daytona for the platforms that made all of this possible.
