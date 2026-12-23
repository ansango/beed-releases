# beed.

**Your personal bookmarks & RSS reader, self-hosted.**

[Website & Downloads](https://beed-app.ansango.com) · [Latest Release](https://github.com/ansango/beed-releases/releases/latest) · [Container Image (`ghcr.io`)](https://github.com/users/ansango/packages/container/package/beed)

**beed.** is a self-hosted personal bookmarks manager and RSS reader packed into a single static Go binary (`CGO_ENABLED=0`) with an embedded SvelteKit SPA, pure-Go SQLite + FTS5 full-text search, and local offline asset caching. Zero cloud lock-in, zero trackers, and zero external CDN calls.

> This is the public distribution repository for **beed.** (releases, desktop/Android installers, checksums, and the Linux/LXC installer script). The source repository is private.

## Highlights

- **Bookmarks & Readability Reader** — Save links, archive readable articles locally, organize in nested folders, tag, and search everything instantly with SQLite FTS5.
- **RSS & Atom Reader** — Follow feeds with background polling, unread counters, OPML import/export, and live SSE updates.
- **Offline Translation & TTS** — Translate articles locally in the browser using single-thread Bergamot WASM (no cloud APIs) and listen with built-in Text-to-Speech.
- **Customizable Workspace** — Modular home dashboard, 100% tweakcn/shadcn themes (7 built-in presets + CSS import/export), and 10 locally bundled Iconify icon families.
- **Native Clients** — Thin server-only Wails v3 desktop apps (macOS & Debian) and a native Kotlin Android app with Share Sheet (`ACTION_SEND`) support.

## Download Clients & Binaries

Grab the latest installers and binaries from [beed-app.ansango.com](https://beed-app.ansango.com) or [GitHub Releases](https://github.com/ansango/beed-releases/releases/latest):

| Platform | Artifact | Install |
| --- | --- | --- |
| **macOS (Apple Silicon)** | `beed-v*-macos-arm64.zip` | Unzip and move `beed.app` to `/Applications`. If Gatekeeper blocks the ad-hoc signature, run `xattr -cr /Applications/beed.app`. |
| **Debian / Ubuntu (`amd64`)** | `beed_*_amd64.deb` | `sudo apt install ./beed_*_amd64.deb` |
| **Android** | `beed-v*.apk` | Download and install the signed APK on your device. |
| **Server Binaries** | `beed-v*-{linux,darwin}-{amd64,arm64}` | Run directly or use the Linux/LXC installer below. |

### Verify Checksums

Every release includes a `beed-v*-checksums.txt` manifest:

```bash
sha256sum -c --ignore-missing beed-v*-checksums.txt
```

## Deploy with Docker

Multi-arch images (`linux/amd64`, `linux/arm64`) are published to GitHub Container Registry (`ghcr.io/ansango/beed:latest`).

```yaml
# docker-compose.yml
services:
  beed:
    image: ghcr.io/ansango/beed:latest
    container_name: beed
    restart: unless-stopped
    ports:
      - "${PORT:-8080}:8080"
    environment:
      DATA_DIR: /data
      PORT: "8080"
      # Set SECURE_COOKIE=1 when serving behind an HTTPS reverse proxy:
      # SECURE_COOKIE: "1"
    volumes:
      - beed-data:/data

volumes:
  beed-data:
    driver: local
```

Start the container:

```bash
docker compose up -d
```

Open `http://localhost:8080` to create your single-user owner account.

> **SQLite WAL durability:** Always mount `/data` on a local Docker named volume (like `beed-data`) or a local filesystem (ext4, ZFS, LVM-thin). Never mount `/data` over NFS, SMB/CIFS, AFP, WebDAV, or 9P — `beed` refuses network filesystems at startup to protect SQLite WAL.

## Deploy on Baremetal Linux / Proxmox LXC

Install (or upgrade) the static Linux binary (`amd64` / `arm64`), verify its SHA-256 checksum, create `/var/lib/beed` + `/etc/beed/beed.env`, and enable the `systemd` service in one command:

```bash
curl -fsSL https://raw.githubusercontent.com/ansango/beed-releases/main/install.sh | sudo bash
```

Optional overrides on first install (re-running the command upgrades the binary without overwriting `/etc/beed/beed.env` or your data):

```bash
curl -fsSL https://raw.githubusercontent.com/ansango/beed-releases/main/install.sh \
  | sudo PORT=8080 DATA_DIR=/var/lib/beed SECURE_COOKIE=1 bash
```

## Serving Behind HTTPS (Nginx Proxy Manager, Caddy, Traefik)

When exposing `beed` over HTTPS through a reverse proxy, set `SECURE_COOKIE=1` so the `beed_session` cookie is marked `Secure` (transmitted only over HTTPS). Do **not** enable `SECURE_COOKIE=1` if you access `beed` over plain `http://`, as browsers will ignore the session cookie.

- **Docker:** set `SECURE_COOKIE: "1"` under `environment:` in `docker-compose.yml` and run `docker compose up -d`.
- **Linux / Proxmox LXC (first install):** pass `SECURE_COOKIE=1` to `install.sh` (as shown above).
- **Linux / Proxmox LXC (existing install):** edit `/etc/beed/beed.env` and restart the service:
  ```bash
  sudo sed -i 's/^SECURE_COOKIE=.*/SECURE_COOKIE=1/' /etc/beed/beed.env
  sudo systemctl restart beed
  ```
- **Nginx / Nginx Proxy Manager:** add the following to your proxy's *Advanced* configuration so live SSE updates (`/api/events`) stream immediately without buffering:
  ```nginx
  proxy_buffering off;
  proxy_read_timeout 3600s;
  ```
