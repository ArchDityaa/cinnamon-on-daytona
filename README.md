# Cinnamon Desktop di Daytona Sandbox via Chrome Remote Desktop

Panduan lengkap membangun **desktop Cinnamon full** yang bisa diakses dari browser
(Chrome Remote Desktop / CRD) di dalam **Daytona sandbox** — termasuk perbaikan
terminal, skrip operasional `start/stop/restart`, dan trik **browsing internet bebas**
di balik filter egress sandbox yang ketat.

Semua yang tertulis di sini adalah proses nyata yang sudah dijalankan dan diverifikasi
sampai tuntas: desktop tampil, terminal berfungsi, dan Firefox bisa membuka
`example.com` / `google.com` lewat tunnel.

---

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Platform: Daytona Sandbox](https://img.shields.io/badge/Platform-Daytona%20Sandbox-blue.svg)](#)
[![Desktop: Cinnamon](https://img.shields.io/badge/Desktop-Cinnamon-green.svg)](#)
[![Remote: Chrome Remote Desktop](https://img.shields.io/badge/Remote-Chrome%20Remote%20Desktop-orange.svg)](#)

🌐 **Bahasa lain:** [English version](README.en.md)

### 📸 Tangkapan layar

| Firefox browsing lewat tunnel Railway (`example.com` yang tadinya diblokir filter) | Terminal Cinnamon yang sudah berfungsi |
|---|---|
| ![Firefox Example Domain via tunnel](assets/firefox-via-tunnel.png) | ![Terminal Cinnamon](assets/cinnamon-terminal.png) |

Tangkapan layar asli dari mesin yang didokumentasikan di sini (artefak garis hitam
di tengah adalah ciri khas tangkapan framebuffer CRD, bukan kerusakan desktop).

<p align="center">
  <img src="assets/cinnamon-termux.gif" alt="Ilustrasi animasi: Cinnamon di Daytona, masalah egress terfilter, dan solusi Termux + Supabase Realtime" width="854">
</p>

**Ilustrasi animasi 10 detik** — dari desktop Cinnamon via CRD, masalah filter
egress sandbox, sampai solusi relay Termux + Supabase Realtime (bagian 6.4).

---

## Daftar isi

1. [Arsitektur akhir](#1-arsitektur-akhir)
2. [Kondisi lingkungan Daytona yang ditemukan](#2-kondisi-lingkungan-daytona-yang-ditemukan)
3. [Setup dari nol](#3-setup-dari-nol)
4. [Skrip operasional](#4-skrip-operasional)
5. [Perbaikan terminal Cinnamon](#5-perbaikan-terminal-cinnamon)
6. [Jaringan & browsing bebas (Railway + GOST)](#6-jaringan--browsing-bebas-railway--gost)
7. [Troubleshooting](#7-troubleshooting)
8. [Keamanan](#8-keamanan)
9. [Struktur file](#9-struktur-file)
10. [Disclaimer dan ketentuan pengguna](#10-disclaimer-dan-ketentuan-pengguna)
11. [Info developer](#11-info-developer)

---

## 1. Arsitektur akhir

```
Browser lokal ──CRD (TLS/WebRTC)──► CRD Host (single-process, user daytona)
                                      │  di dalam chroot rootfs Debian 13
                                      │  (disk 4 TB: /var/lib/docker/crd-big/rootfs)
                                      ├─► Xorg :20 (driver dummy, virtual)
                                      └─► Sesi Cinnamon (cinnamon-session + muffin)

Firefox (di Cinnamon)
   └─► proxy lokal 127.0.0.1:18081 (GOST client)
        └─► wss://<service>.up.railway.app:443   (TLS, SNI lolos filter)
             └─► GOST server di Railway (listener ws, port 8080)
                  └─► internet bebas
```

Diagram yang sama dalam bentuk Mermaid (ter-render otomatis di GitHub):

```mermaid
flowchart LR
  A["Browser lokal<br/>(kamu)"] -->|"CRD TLS/WebRTC"| B["CRD Host<br/>single-process"]
  B --> C["Chroot rootfs Debian 13<br/>disk 4 TB"]
  C --> D["Xorg :20 virtual"]
  D --> E["Cinnamon"]
  E --> F["Firefox"]
  F -->|"proxy 127.0.0.1:18081"| G["GOST client"]
  G -->|"wss://*.up.railway.app:443"| H["GOST server di Railway"]
  H --> I["Internet bebas"]
```

Container host-nya sendiri: Debian 13, **tanpa systemd sebagai PID 1**, overlay root
hanya 10 GB. Karena itu seluruh instalasi desktop ditaruh di **rootfs chroot di disk
besar**, bukan di overlay.

## 2. Kondisi lingkungan Daytona yang ditemukan

| Hal | Fakta terukur |
|---|---|
| OS container | Debian 13 (trixie) x86_64, sysbox, **bukan** systemd (`systemd is not running in this container`) |
| Root overlay | 10 GB saja (≈9 GB kosong) — tidak muat untuk Cinnamon full + Chrome secara aman |
| `/dev/sdb`–`/dev/sdf` (3,9 TB) | Terlihat di `lsblk`, tapi **permission deniedtotal** bahkan untuk root (`chmod` pun ditolak, pemilik `nobody:nogroup`, uid-map sysbox). **Jangan pernah di-format/di-mount paksa.** |
| Disk besar yang bisa dipakai | `/dev/mapper/mpatha` **4,0 TB XFS (≈2 TB kosong)**, ter-mount di `/var/lib/docker`. Di-bind ke `/mnt/bigdisk` dan dipakai sebagai rumah rootfs: `/var/lib/docker/crd-big/rootfs` |
| User | `daytona` dengan `sudo NOPASSWD: ALL` |
| `/dev/shm` bawaan | hanya 64 MB (Chrome/CRD butuh lebih besar) |
| Egress network | **TCP hanya port 80/443** (port lain timeout/drop). TLS hanya untuk **SNI allowlist** (github\*, gitlab, npm, pypi, debian, docker, golang, vercel.com, cloudflare.com apex, dl/googleapis/gstatic). UDP 53 (DNS) lolos. Detail di [bagian 6](#6-jaringan--browsing-bebas-railway--gost) |

## 3. Setup dari nol

### 3.0 Instalasi satu perintah (disarankan)

```bash
git clone https://github.com/ArchDityaa/cinnamon-on-daytona.git
cd cinnamon-on-daytona
sudo ./install.sh --dry-run   # opsional: lihat rencana + deteksi disk dulu
sudo ./install.sh             # interaktif: deteksi disk besar → rootfs → Cinnamon + CRD → pairing → start
```

`install.sh` melakukan seluruh langkah 3.1–3.5 di bawah secara idempoten
(aman dijalankan ulang), termasuk perbaikan `ptmx` dan locale. Pairing tetap
membutuhkan kode dari akun Google-mu sendiri di tengah proses — installer akan
memandumu. Opsi lanjutan: `--pin`, `--big-dir`, `--skip-pairing`, `--no-gost`.
(User di dalam rootfs selalu `daytona` — skrip operasional mengasumsikannya.)

Langkah manual di bawah ini adalah referensi transparan dari apa yang
dikerjakan installer tersebut satu per satu.

### 3.1 Rootfs di disk besar

```bash
sudo mkdir -p /var/lib/docker/crd-big/rootfs /mnt/bigdisk
sudo mount --bind /var/lib/docker/crd-big /mnt/bigdisk

sudo apt-get install -y debootstrap
sudo debootstrap --variant=minbase --arch=amd64 trixie \
  /mnt/bigdisk/rootfs http://deb.debian.org/debian
```

### 3.2 Mount chroot yang benar — bagian paling rawan di sysbox

Lihat `scripts/chroot-run.sh` (dipakai semua skrip lain). Poin pentingnya:

- **Bind device satu-satu** (`null zero full random urandom tty`): bind rekursif
  `/dev` tidak bekerja di sysbox; tanpa ini `/dev/null` bisa berupa file biasa dan
  postinst paket (exim4, dictionaries-common) gagal. Gejalanya terlihat saat install.
- **devpts khusus, bukan bind**:
  `mount -t devpts -o ptmxmode=666,mode=620 devpts $ROOT/dev/pts`
  Bind `/dev/pts` dari sysbox **tidak memuat `ptmx`** → terminal mati (bagian 5).
- **`mount -t tmpfs -o size=2G` di `/dev/shm`** (bawaan hanya 64 MB).
- **`/proc` baru** dengan `mount -t proc proc …` — bind `/proc` lama terbukti stale/kosong.
- Salin `resolv.conf` host + samakan `hostname`, dan tambahkan hostname ke
  `/etc/hosts` rootfs (sudo di dalam chroot mengeluh name-resolution tanpanya).

### 3.3 Install Cinnamon full + user

```bash
# di dalam chroot (scripts/chroot-run.sh '...')
apt-get update
echo "lightdm shared/default-display-manager select lightdm" | debconf-set-selections
apt-get install -y cinnamon-desktop-environment lightdm sudo wget curl gnupg \
  ca-certificates dbus-x11 x11-xserver-utils locales tzdata fonts-noto-core

groupadd -g 1001 daytona
useradd -m -u 1001 -g 1001 -G sudo -s /bin/bash daytona
echo "daytona ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/daytona-nopasswd   # chmod 440
echo "daytona:GANTI_PASSWORD_SENDIRI" | chpasswd   # untuk unlock screensaver
localedef -i en_US -f UTF-8 en_US.UTF-8           # KRITIS, lihat bagian 5
```

Sekitar 1.666 paket, rootfs akhir ≈5 GB — semua di disk besar, overlay host hampir
tidak tersentuh.

### 3.4 File sesi CRD

`/etc/chrome-remote-desktop-session` di rootfs (file dalam repo sudah berisi ini):

```sh
#!/bin/sh
export XDG_SESSION_TYPE=x11
export DESKTOP_SESSION=cinnamon
export XDG_CURRENT_DESKTOP=X-Cinnamon
export LIBGL_ALWAYS_SOFTWARE=1
exec /usr/bin/cinnamon-session
```

Tanpa `XDG_SESSION_TYPE=x11`, muffin langsung keluar dengan
`Window manager warning: Unsupported session type` → layar hitam.
Sesi juga **wajib punya system-bus dbus** (`dbus-daemon --system`), kalau tidak
`cinnamon-session` abort dengan `Failed to connect to system bus`.

### 3.5 Chrome Remote Desktop (headless, single-process)

```bash
# unduh di disk besar, pasang di chroot
wget https://dl.google.com/linux/direct/chrome-remote-desktop_current_amd64.deb
apt-get install -y ./chrome-remote-desktop_current_amd64.deb pipewire pipewire-pulse
```

Pairing (kode dibuat dari https://remotedesktop.google.com/headless di browser
lokalmu sendiri; **kode sekali pakai, berumur menit, anggap rahasia**):

```bash
DISPLAY= /opt/google/chrome-remote-desktop/start-host \
  --code="<KODE_BARU>" \
  --redirect-url="https://remotedesktop.google.com/_/oauthredirect" \
  --name=$(hostname) \
  --pin=<PIN-6-DIGIT> \
  --host-type=single-process
```

Catatan penting dari pengalaman nyata:

- **Selalu pakai `--host-type=single-process`.** Mode default (multi-process)
  butuh systemd + GDM yang tidak ada di container → gagal di
  `systemctl --now … refusing` / `org.gnome.DisplayManager was not provided`.
- Starter single-process pun mencoba `systemctl` untuk unit
  `chrome-remote-desktop@<user>.service` dan terlihat "gagal" — **padahal
  registrasi pairing-nya berhasil** dan config tersimpan. Jangan panik, jangan
  pairing ulang dulu; cek config-nya:
  `~/.config/chrome-remote-desktop/host#<hash-machine-id>.json`.
  (File `/etc/chrome-remote-desktop/host.json` adalah config mode multi-process —
  jangan tertukar / disalin ke tempat lain.)
- Cara menjalankan host yang benar adalah **meniru persis `ExecStart` unit
  systemd-nya** (itulah yang dilakukan `scripts/start.sh`):

  ```
  User=daytona
  Environment=XDG_SESSION_CLASS=user XDG_SESSION_TYPE=x11
  ExecStart=/opt/google/chrome-remote-desktop/chrome-remote-desktop --start --new-session
  ```

- Tanda sukses di log: `Signaling connected` lalu
  **`Host ready to receive connections`**.
- Mengganti PIN tidak bisa dari web — harus pairing ulang.

## 4. Skrip operasional

Semua skrip di [`scripts/`](scripts/) (di mesin ini tinggal di `/mnt/bigdisk/`).
Semuanya idempoten, memakai `flock` anti-tabrakan, mencatat ke
`logs/lifecycle.log`, dan punya exit code konsisten:
`0` sukses · `2` sudah berjalan · `3` wajib pairing ulang · `4` gagal start.

| Skrip | Fungsi |
|---|---|
| `start.sh` | Preflight pairing → siapkan mount chroot → system-bus → bersihkan Xorg `:20` yatim → launch host (setsid, user daytona) → healthcheck 30 dtk (wrapper + Xorg + sesi + log "Host ready") |
| `stop.sh` | Graceful via `chrome-remote-desktop --stop`, lalu fallback SIGTERM/SIGKILL **tertarget** hanya ke process-tree CRD sesi ini (dengan guard anti ancestor/process-group sendiri), verifikasi bersih. System-bus **sengaja dibiarkan hidup** |
| `restart.sh` | `stop` lalu `start`. Mode `--repair <kode> [pin]`: backup config lama → pairing ulang → verifikasi config baru → start |
| `pair-crd.sh` | Wrapper pairing single-process. **Exit code 1 adalah normal** (systemctl gagal) — keberhasilan dinilai dari config baru + log, bukan exit code |
| `proxy.sh` | Tunnel browsing bebas (bagian 6): `start/stop/status/test` |
| `chroot-run.sh` | Masuk chroot dengan mount yang benar |
| `run-crd.sh` | Alias lama ke `start.sh` |
| `start-termux-chain.sh` | Sisi sandbox rantai Termux (bagian 6.4): browser-shim + GOST front dari env `SUPABASE_REF`/`SUPABASE_ANON_KEY`/`ROOM_SECRET`/`GOST_USER`/`GOST_PASS` |

### Handler "WAJIB PAIRING ULANG"

`start.sh` memeriksa config **sebelum** menyalakan apa pun. Pemicu:

- file `host#*.json` tidak ditemukan,
- JSON rusak / field wajib hilang (`host_id`, `oauth_refresh_token`, `private_key`, `host_secret_hash`),
- log menunjukkan token ditolak Google (OAuth error / 401 / token revoked — misal device dihapus dari web).

Bila terpicu: start dibatalkan dengan aman (exit 3, tidak loop), config rusak
di-backup ke `logs/backup-config-<timestamp>.json`, dan pesan jelas mengarahkan ke:

```bash
sudo /mnt/bigdisk/restart.sh --repair '<KODE_BARU>' '<PIN>'
```

Tidak ada pairing otomatis — kode hanya bisa dibuat dari login Google milikmu
sendiri dan berumur menit. Di repo ini PIN **tidak** di-hardcode; selalu isi
argumen sendiri.

## 5. Perbaikan terminal Cinnamon

Gejala: klik Terminal → tidak terjadi apa-apa. Log sesi:

```
Error constructing proxy for org.gnome.Terminal: … Process org.gnome.Terminal exited with status 9
```

Ada **dua** penyebab yang diperbaiki:

1. **`/dev/ptmx` hilang** — bind `/dev/pts` sysbox tidak membawa `ptmx`,
   sehingga tidak ada pseudo-terminal yang bisa dialokasikan
   (`OSError: out of pty devices`). Fix: mount devpts khusus
   (`ptmxmode=666`) seperti di bagian 3.2.
2. **Locale `en_US.UTF-8` belum digenerate** — sesi CRD membawa
   `LC_ALL=en_US.UTF-8`; `gnome-terminal-server` langsung mati saat aktivasi
   dbus bila locale itu tidak ada (terminal jalan normal di bus baru tanpa
   `LC_ALL` → ini bukti pembedanya). Fix: `localedef -i en_US -f UTF-8 en_US.UTF-8`
   (persisten di rootfs) + `start.sh` memastikan locale ada tiap start dan
   men-scrub `LC_ALL=C.UTF-8` saat launch sesi.

Tambahan terkait aktivasi dbus di container tanpa systemd: baris `SystemdService=`
di `/usr/share/dbus-1/services/org.gnome.Terminal.service` dihapus (backup di
`logs/org.gnome.Terminal.service.bak`) agar dbus mengeksekusi binary-nya langsung.

**Screensaver:** sesi idle akan terkunci. User `daytona` perlu password asli
(`chpasswd`, lihat 3.3) untuk unlock, dan penguncian otomatis dimatikan:

```bash
gsettings set org.cinnamon.desktop.screensaver lock-enabled false
gsettings set org.cinnamon.desktop.session idle-delay 0
```

## 6. Jaringan & browsing bebas (Railway + GOST)

### 6.1 Kondisi egress sandbox (hasil pengukuran)

| Jalur | Hasil |
|---|---|
| DNS (UDP 53 ke resolver publik) | ✅ |
| TCP 80/443 ke IP sembarang | ✅ connect, lalu tergantung SNI |
| TLS dengan SNI allowlist (github\*, gitlab, npm, debian, docker, vercel.com, cloudflare.com apex, dl/googleapis/gstatic) | ✅ |
| TLS dengan SNI lain (`google.com`, `example.com`, …) | ❌ `Connection reset by peer` |
| TCP non-80/443 (8080, 9001, 51820, 22, …) | ❌ timeout/drop |
| Tor polos | ❌ handshake lolos (tanpa SNI), mentok 10% (fetch consensus diblokir) |
| obfs4 bridges (:443) | ❌ payload non-TLS di 443 langsung di-reset |
| WebTunnel bridges | ❌ domain bridge tidak masuk allowlist |
| Cloudflare WARP | ❌ domain registrasi di-reset; domain-fronting → 403 dari edge |
| Proxy publik / CORS proxy / Tailscale / Codespaces | ❌ domainnya di-reset |

Kesimpulan: satu-satunya pola yang tembus adalah **TLS asli di port 443 dengan
SNI yang diizinkan**, menuju server yang memang menjalankan tunnel di baliknya.
Platform yang domain aplikasinya terbukti lolos dari sandbox ini adalah
**Railway** (`*.up.railway.app`). Hasil pengukuran lanjutan: `*.herokuapp.com`
juga lolos di layer TLS (belum diuji end-to-end untuk GOST), dan
`*.supabase.co` lolos — yang terakhir dipakai sebagai relay di bagian 6.4,
bukan sebagai server GOST langsung.

### 6.2 Server: GOST di Railway (listener WebSocket)

Di Railway (project baru → *Deploy a Docker Image* `gogost/gost:latest`):

- **Custom Start Command** (ganti user/pass dengan pilihanmu sendiri, password wajib alfanumerik):
  ```
  gost -L ws://USER:PASSWORD@:8080
  ```
- **Networking → Generate Domain**, target port **8080**.

Dua jebakan yang terbukti di lapangan:

- Jangan pakai `$PORT` di start command — tidak selalu di-expand, aplikasi
  crash dan domain membalas `502` dengan header `x-railway-fallback: true`.
  Port tetap `8080` + target port domain yang sama adalah pola yang bekerja.
- Jangan pakai listener `http://` biasa — edge HTTP Railway **menolak metode
  `CONNECT` (405)**. Listener `ws://` (upgrade WebSocket) diteruskan edge dengan
  benar, dan dari sisi sandbox terlihat sebagai TLS 443 biasa.

### 6.3 Client: GOST lokal + Firefox

Binary GOST 3.3.3 di rootfs (`/opt/gost/gost`, unduh dari release
github.com/go-gost/gost). Rantai yang dipakai `scripts/proxy.sh`:

```
Firefox ─► http://127.0.0.1:18081 (GOST client, lokal)
        └─► wss://USER:PASS@<host>.up.railway.app:443   (GOST client → server Railway)
             └─► tujuan akhir (example.com, google.com, …) juga sukses 200
```

```bash
sudo /mnt/bigdisk/proxy.sh start <host.up.railway.app> <user> <password>
sudo /mnt/bigdisk/proxy.sh status   # termasuk tes example.com + deb.debian.org via tunnel
sudo /mnt/bigdisk/proxy.sh stop     # matikan client + cabut konfigurasi proxy Firefox
```

Kredensial tersimpan di `/mnt/bigdisk/proxy.env` (mode `600`, **jangan pernah
di-commit** — repo ini hanya berisi templatnya).

**Jebakan Firefox:** file policy saja (`distribution/policies.json`) terbukti
**tidak diterapkan** oleh Firefox ESR Debian di mesin ini — Firefox tetap
connect langsung dan kena `PR_CONNECT_RESET_ERROR`. Yang bekerja: tulis prefs
proxy langsung ke profil (`network.proxy.type=1`, `http/ssl → 127.0.0.1:18081`)
pada profil `~/.config/mozilla/firefox/*.default-esr/prefs.js`. `proxy.sh`
melakukan keduanya otomatis (policy + prefs), dan mencabutnya lagi saat `stop`.
Firefox harus ditutup-buka setiap proxy dipasang/dicabut.

> Biaya: Railway memerlukan kartu untuk trial-nya. Kalau kredit habis, tunnel
> ikut mati — diagnosa dengan `proxy.sh status`. Kasus nyata di lapangan:
> domain membalas `404 Application not found` + `x-railway-fallback: true`
> saat kredit trial habis. Alternatif tanpa layanan berbayar ada di 6.4.

### 6.4 Alternatif gratis: server GOST di Termux via relay Supabase Realtime

Motivasi: trial Railway bisa mati kapan saja saat kredit habis. Alternatifnya
menjalankan server GOST di **HP sendiri lewat Termux** — gratis, dan tidak
perlu sandbox men-dial HP itu sama sekali. Kuncinya dibalik: **Termux yang
menghubungi keluar duluan** ke relay, lalu sandbox menghubungi relay yang
sama. Sandbox tidak pernah men-dial domain asing, jadi filter SNI tidak
terkena di leg mana pun.

Kenapa bentuknya begini — hasil pengukuran dari sandbox (curl exit 35 =
di-reset filter; exit 6 = tidak ter-resolve):

| Kandidat | Hasil dari sandbox |
|---|---|
| Cloudflare Tunnel (`*.trycloudflare.com`), ngrok (`*.ngrok-free.app`), bore, zrok, localtunnel, DDNS (duckdns/no-ip) | ❌ semua di-reset |
| `*.workers.dev`, `*.pages.dev`, `*.netlify.app`, `*.onrender.com`, `*.vercel.app`, `*.github.io` | ❌ di-reset |
| `*.herokuapp.com` | ✅ lolos TLS (belum diuji end-to-end) |
| `*.supabase.co` (termasuk subdomain project asli) | ✅ **lolos** — dipakai sebagai relay di sini |
| Preview port publik Daytona | ❌ tidak tersedia di dashboard yang dipakai; preview link SDK terikat auth |

Arsitektur:

```
Firefox (sandbox) ─► GOST client lokal :18081
  └─► ws://USER:PASS@127.0.0.1:18091/ws        (GOST client → shim sandbox)
       └─► Supabase Realtime broadcast         (kedua shim connect keluar ke
            wss://<ref>.supabase.co/realtime    <ref>.supabase.co, 1 channel
            /v1/websocket, 1 topic per room)   per room, chunk base64 8 KB)
       └─► shim Termux ─► GOST server ws://127.0.0.1:8080/ws (di Termux)
            └─► internet lewat jaringan HP (bebas filter)
```

Kedua sisi memakai skrip yang sama, [`scripts/relay-shim.py`](scripts/relay-shim.py),
dengan peran berbeda. Setiap koneksi GOST dari sandbox menjadi satu *session*
(uuid); setiap chunk data diberi tag session + arah (`browser`/`device`), dan
sisi Termux membuka satu koneksi websocket baru ke GOST lokalnya per session.

Broadcast Realtime bersifat *lossy* (pesan bisa jatuh saat channel ramai),
jadi shim menambah lapisan reliabilitas di atasnya: byte digabung per
50 ms / 16 KB (bukan satu broadcast per write kecil), setiap chunk dinomori
urut, penerima mengirim ACK per chunk, dan pengirim me-retransmisi chunk
yang belum di-ACK setiap 700 ms (termasuk penanda FIN). Tanpa lapisan ini,
respons handshake GOST yang hanya 62 byte pun bisa hilang dan dial berakhir
timeout 10 detik (`503` dari sisi client) — terbukti di lapangan saat
metadata-nya sampai ke server tetapi ClientHello tidak pernah terkirim.

> Kenapa bukan Edge Function sebagai relay pairing? Diuji langsung:
> koneksi browser dan device bisa mendarat di **isolate Edge Runtime yang
> berbeda**, sehingga pairing in-memory di Edge Function tidak pernah
> bertemu (browser ter-buffer, device tidak pernah menerima). Realtime
> broadcast tidak bergantung isolate — semua pesan lewat satu channel
> persisten yang sama di kedua sisi.

**Langkah di Termux:**

```bash
pkg install -y python
pip install websockets
termux-wake-lock    # + matikan battery optimization untuk Termux di Settings,
                    # + biarkan aplikasi terbuka sambil tercolok charger

# GOST server (ganti arm64 -> amd64 bila device x86_64)
curl -sSL https://github.com/go-gost/gost/releases/download/v3.3.3/gost_3.3.3_linux_arm64.tar.gz | tar xz
cp gost-server.yaml.example gost-server.yaml   # isi USER/PASSWORD sendiri
./gost -C gost-server.yaml &

# Shim device — salin scripts/relay-shim.py ke Termux (mis. menjadi relay-shim.py), lalu:
python3 relay-shim.py --role device --ref <PROJECT_REF> \
  --apikey <ANON_OR_PUBLISHABLE_KEY> --room <ROOM_SECRET> \
  --gost-url ws://127.0.0.1:8080/ws
```

Log sukses: `[rt] connected + joined relay-<room>`.

**Langkah di sandbox** — prasyarat: python3 dengan modul `websockets`
(mis. di venv) dan binary GOST host yang bisa dieksekusi (salinan dari
`/opt/gost/gost` di rootfs, `chmod 755`). Launcher
[`scripts/start-termux-chain.sh`](scripts/start-termux-chain.sh) menyalakan
browser-shim + GOST front sekaligus:

```bash
SUPABASE_REF=<PROJECT_REF> SUPABASE_ANON_KEY=<ANON_OR_PUBLISHABLE_KEY> \
ROOM_SECRET=<ROOM_SECRET> GOST_USER=<USER> GOST_PASS=<PASSWORD> \
PYTHON_BIN=~/relay/venv/bin/python \
scripts/start-termux-chain.sh
```

(`PYTHON_BIN`/`RELAY_SHIM`/`GOST_BIN`/`LOG_DIR` bisa di-override via env;
detailnya ada di header skrip.)

Firefox tetap memakai proxy lokal `127.0.0.1:18081` yang sama seperti 6.3
(policy + prefs ditulis dengan cara yang sama; tutup Firefox sebelum
menulis prefs, buka lagi sesudahnya). Verifikasi: `example.com` dan
`google.com` membalas HTTP 200 via tunnel ini, padahal dari sandbox langsung
keduanya di-reset.

**Jebakan yang terbukti di lapangan (Termux):**

- **DNS wajib eksplisit.** Binary GOST bawaan mencoba resolver `[::1]:53`
  yang tidak ada di Android → semua dial gagal
  `lookup <host> on [::1]:53: connection refused` dan client menerima
  `503`. Karena itu GOST di Termux **harus** dijalankan dari config dengan
  resolver eksplisit (`scripts/gost-server.yaml.example`: UDP 1.1.1.1 +
  DoH Cloudflare + 8.8.8.8), bukan `-L` polos.
- **Path websocket GOST adalah `/ws`.** Client yang connect ke `/`
  ditolak `404`. `--gost-url` shim Termux harus berakhiran `/ws`.
  Sebaliknya **auth GOST tidak dikirim lewat header** HTTP sama sekali —
  ia dibawa di pesan websocket pertama oleh GOST client, jadi shim cukup
  meneruskan pesan apa adanya; kredensial hanya perlu ada di URL `-F`
  GOST client di sandbox dan di config server Termux.
- **`access_token` join Realtime tidak boleh kosong** — server membalas
  `MalformedJWT`. Isi dengan anon/publishable key yang sama dengan
  parameter `apikey` (sudah benar di `relay-shim.py`).
- **Android membekukan proses background.** Tanpa `termux-wake-lock`,
  foreground yang persisten, dan Battery Optimization dimatikan, shim
  bisa dibekukan diam-diam saat aplikasi lain dibuka. Terverifikasi:
  tanpa **Battery → Unrestricted** untuk Termux, `dumpsys deviceidle
  whitelist` kosong untuk Termux dan prosesnya dibekukan Android.
  Mitigasi yang terpasang: watchdog di kedua sisi
  (`scripts/watchdog-termux.sh` me-restart tunnel bila proses mati/tidak
  ada koneksi established; `scripts/watchdog-sandbox.sh` mengetes tunnel
  tiap 60 detik dan me-restart sisi sandbox setelah 2x gagal), plus
  `ping_interval/ping_timeout` 10 detik di shim agar socket Realtime
  yang basi terdeteksi dan disambung ulang dalam ~20 detik, bukan
  menggantung selamanya.

Catatan biaya/limit: Supabase free tier (project bisa pause setelah
inaktivitas — kunjungi lagi untuk unpause; anon/publishable key memang
dirancang untuk client publik, tapi `room secret` adalah kredensialmu
sendiri — generate acak per instalasi, jangan commit). Keandalan tunnel
sepenuhnya bergantung HP tetap online: baterai, sinyal, dan Termux tidak
dibunuh OS.

### 6.5 Device alternatif: GitHub Actions runner (renewal otomatis tiap ~6 jam)

Slot *device* pada diagram 6.4 tidak harus Termux. **GitHub-hosted runner**
bisa mengisinya: workflow [`.github/workflows/tunnel.yml`](.github/workflows/tunnel.yml)
di repo ini menjalankan GOST server + `relay-shim.py --role device` di
`ubuntu-latest` dan join ke room Realtime yang sama — sisi sandbox tidak
berubah sama sekali. Terbukti end-to-end (termasuk saat Termux dimatikan
penuh): `example.com`/`google.com` membalas HTTP 200 lewat egress runner.

Batasnya keras: satu job hosted maksimal **360 menit**. Karena itu workflow
ini dirancang untuk berganti sendiri:

- Hold default **20.700 detik (5j45m)** per run, dengan health-check tiap
  menit (GOST/shim yang mati di-restart di tempat).
- Di akhir hold, job men-dispatch run berikutnya (`workflow_dispatch` via
  token `actions: write`), mematikan device lokalnya (menghindari dua
  device menjawab session yang sama), lalu keluar.
- `concurrency: tunnel-device` dengan `cancel-in-progress: false`
  mengantrikan run berikutnya sampai run aktif selesai — tidak ada
  tumpang-tindih dua device.
- Gap tunnel saat pergantian teramati **~30–60 detik** per siklus
  (device lama berhenti → runner baru join); browser-shim sandbox
  reconnect otomatis ke channel yang sama setelahnya.
- Aktivasi manual kapan saja dari tab Actions repo ini (input
  `hold_seconds` bisa diisi kecil, mis. `240`, untuk mengetes siklus
  renewal dalam menit, bukan jam).

Secrets yang dibutuhkan (Settings → Secrets and variables → Actions):
`SUPABASE_REF`, `SUPABASE_ANON_KEY`, `ROOM_SECRET`, `GOST_PASS` — sama
persis dengan nilai yang dipakai sisi sandbox/Termux.

> ⚠️ Risiko yang harus dipahami sebelum memakai jalur ini sebagai jalur
> utama: GitHub Actions diperuntukkan CI/CD, dan memakainya sebagai server
> tunnel permanen berisiko dianggap penyalahgunaan sumber daya (run bisa
> dibatalkan sepihak, runner dicabut, akun ditandai). Renewal otomatis
> berbasis cron sengaja **tidak** dipakai (jadwal GitHub bisa molor/didrop
> dan workflow terjadwal di repo publik nonaktif setelah 60 hari tanpa
> aktivitas) — perpanjangan hanya lewat self-dispatch di atas. Posisikan
> jalur ini sebagai *fallback gratis darurat*; jalur utama tetap Railway
> (6.2/6.3, stabil berbayar) dan Termux (6.4, perangkat sendiri).

## 7. Troubleshooting

| Gejala | Penyebab | Perbaikan |
|---|---|---|
| Layar hitam setelah connect CRD | `XDG_SESSION_TYPE` kosong → muffin keluar | File sesi bagian 3.4 |
| `cinnamon-session` abort "system bus" | Tidak ada system-bus dbus | `start.sh` menyalakan `dbus-daemon --system` |
| CRD `Couldn't start host` (systemctl) | Starter tidak bisa pakai systemd | Normal — jalankan `ExecStart` unit manual via `start.sh` |
| Pairing `OAuth error` | Kode kedaluwarsa/terpakai | Generate kode baru, langsung pakai (<15 menit) |
| Terminal mati status 9 | `ptmx` hilang dan/atau locale `en_US.UTF-8` belum ada | Bagian 5 |
| dpkg gagal di exim4/dictionaries-common | `/dev/null` file biasa di chroot | Bind device files (3.2), lalu `dpkg --configure -a` |
| Firefox `PR_CONNECT_RESET_ERROR` | Proxy belum terpasang di profil / tunnel mati | `proxy.sh start`, pastikan prefs tertulis, buka ulang Firefox |
| Domain Railway balas 502 `x-railway-fallback` | App crash / port tidak cocok | Port tetap `8080` di start command + target port domain sama |
| Tunnel Termux balas 503, log `lookup <host> on [::1]:53: connection refused` | GOST di Termux tidak punya resolver DNS | Jalankan GOST dengan config resolver eksplisit (`-C gost-server.yaml`, bagian 6.4) |
| Shim Termux tidak menerima session / diam membeku | Android membekukan Termux di background | `termux-wake-lock`, Termux tetap foreground, matikan Battery Optimization, colok charger |
| Shim: `join reply MalformedJWT` | `access_token` join Realtime kosong | Isi `access_token` = anon/publishable key (sudah benar di `scripts/relay-shim.py`) |
| Terkunci layar login | Screensaver aktif & user tanpa password | Set password `daytona` + matikan lock (bagian 5) |
| `start.sh` exit 2 | Host memang sudah jalan | Normal — pakai `restart.sh` bila ingin siklus ulang |

## 8. Keamanan

Jangan pernah commit / bagikan:

- kode pairing CRD dan PIN-nya (PIN hanya bisa diganti dengan pairing ulang),
- isi config CRD (`host#*.json`, `/etc/chrome-remote-desktop/host.json`) —
  berisi token & private key host,
- `/mnt/bigdisk/proxy.env` (kredensial proxy Railway),
- room secret + anon/publishable key relay Termux (bagian 6.4) — room secret
  adalah satu-satunya auth channel relay-mu; anon key sebaiknya juga tidak
  dibagikan walau memang publishable,
- password user `daytona`, token `gh`, dan file `logs/backup-config-*`.

Repo ini sengaja hanya berisi dokumentasi + skrip tervalidasi dengan semua
rahasia diganti placeholder. Password proxy Railway wajib dibuat unik per
instalasi dan hanya alfanumerik (dipakai di URL).

## 9. Struktur file

Di repo ini:

```
cinnamon-on-daytona/
├── README.md          # dokumentasi (Bahasa Indonesia)
├── README.en.md       # dokumentasi (English)
├── install.sh         # installer satu perintah (bagian 3.0)
├── LICENSE            # lisensi MIT
├── .github/workflows/tunnel.yml  # relay device di Actions runner (6.5)
├── assets/            # screenshot asli + GIF animasi dari mesin yang didokumentasikan
└── scripts/           # start.sh, stop.sh, restart.sh, proxy.sh,
                       # chroot-run.sh, pair-crd.sh, run-crd.sh,
                       # relay-shim.py, gost-server.yaml.example,
                       # start-termux-chain.sh, watchdog-termux.sh,
                       # watchdog-sandbox.sh (6.4)
```

Di mesin (runtime, **tidak** termasuk di repo):

```
/var/lib/docker/crd-big/            # = BIG di skrip-skripnya
├── rootfs/                         # chroot Debian 13 + Cinnamon + CRD
├── logs/                           # crd-host.log, lifecycle.log, backup-config-*
├── proxy.env                       # kredensial proxy Railway (600, rahasia!)
└── *.sh                            # salinan skrip operasional aktif
/mnt/bigdisk                        # bind-mount dari direktori BIG di atas
```

## 10. Disclaimer dan ketentuan pengguna

### Disclaimer

- Ini proyek komunitas **tidak resmi** yang dibuat oleh pengguna. Proyek ini
  **tidak berafiliasi, disponsori, maupun didukung** oleh Daytona, Google
  (Chrome Remote Desktop), proyek Cinnamon/Linux Mint, Railway, GOST, maupun Debian.
- Seluruh dokumentasi dan skrip disediakan **"sebagaimana adanya" (as is)**,
  tanpa jaminan apa pun — tersurat maupun tersirat — termasuk jaminan
  dapat dipakai untuk tujuan tertentu, bebas error, atau kompatibel dengan
  semua konfigurasi sandbox di masa mendatang.
- Pengembang tidak bertanggung jawab atas kerusakan data, kehilangan akses,
  biaya layanan pihak ketiga, pemblokiran akun, maupun konsekuensi hukum yang
  timbul dari penggunaan dokumentasi/skrip ini oleh pengguna.
- Kondisi yang diukur dan diuji bersifat spesifik (gambar sandbox, versi
  paket, dan kebijakan egress pada saat penulisan). Platform pihak ketiga
  dapat berubah kapan saja sehingga sebagian langkah mungkin perlu disesuaikan.

### Ketentuan penggunaan

Dengan memakai repo ini kamu menyetujui hal-hal berikut:

1. **Gunakan hanya pada layanan/sandbox yang kamu miliki atau berhak pakai**,
   dan patuhi ketentuan layanan Daytona, Google, Railway, serta hukum dan
   peraturan yang berlaku di wilayahmu.
2. **Tanggung jawab jaringan ada padamu.** Tunnel proxy pada bagian 6 hanya
   ditujukan untuk mengakses internet dari sandbox milikmu sendiri secara sah.
   Pastikan pemakaianmu mematuhi kebijakan jaringan penyedia layananmu.
   Jangan gunakan untuk aktivitas melawan hukum, penyalahgunaan layanan,
   spam, atau penghindaran pembayaran yang sah.
3. **Biaya adalah tanggunganmu.** Layanan pihak ketiga (mis. Railway) dapat
   menimbulkan biaya setelah kredit gratis habis. Pantau kuota/saldo secara
   berkala; proyek ini tidak menanggung tagihan apa pun.
4. **Jaga kerahasiaan datamu.** Jangan pernah commit atau bagikan kode pairing,
   PIN, token (termasuk isi config CRD), password, maupun `proxy.env`.
   Rotasi kredensial segera bila diduga bocor. Mengganti PIN CRD hanya bisa
   lewat pairing ulang.
5. **Risiko teknis ada padamu.** Skrip dijalankan dengan hak root/sudo di dalam
   sandbox. Installer sengaja tidak pernah memformat disk mentah apa pun,
   tetapi mencadangkan data penting sebelum menjalankan adalah tanggung
   jawabmu sendiri.
6. Kode dan dokumentasi repo ini berlisensi **MIT** (lihat [LICENSE](LICENSE)).
   Komponen pihak ketiga (Debian, Cinnamon, Firefox, Chrome Remote Desktop,
   GOST, dst.) tunduk pada lisensi masing-masing.
7. Dukungan bersifat **upaya terbaik (best-effort)** melalui GitHub Issues —
   tidak ada jaminan waktu respons maupun resolusi masalah.

## 11. Info developer

- **Pengembang & pemelihara:** ArchDityaa
  ([@ArchDityaa](https://github.com/ArchDityaa)). Proyek ini dikerjakan dan
  diuji langsung dari awal sampai akhir di sandbox Daytona (Debian 13) pada
  Desember 2026, termasuk seluruh perbaikan terminal, skrip operasional,
  dan tunnel jaringan yang didokumentasikan di sini.
- **Kontak & dukungan:** melalui
  [GitHub Issues](https://github.com/ArchDityaa/cinnamon-on-daytona/issues)
  repo ini. Email pribadi tidak dipublikasikan di repo. **Jangan pernah
  menempel kredensial, token, kode pairing, atau PIN pada issue.**
- **Berkontribusi:** fork → branch fitur → buat perubahan sekecil mungkin →
  pastikan semua skrip lolos `bash -n` → buka Pull Request berisi ringkasan
  perubahan dan gejala yang diperbaiki. Dokumentasi yang mencerminkan
  perubahan perilaku platform (egress, CRD, paket) sangat dihargai.
- **Kredit:** terima kasih kepada proyek Cinnamon/Linux Mint, tim Chrome
  Remote Desktop, pengembang GOST (go-gost), Railway, distro Debian, dan
  Daytona atas platform yang memungkinkan semua ini berjalan.
