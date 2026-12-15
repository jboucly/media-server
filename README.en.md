# media-server

🇫🇷 [Version française](README.md)

Self-hosted media server for movies, series and music, with downloads protected by a VPN, remote listening through Plexamp, and automatic weekly music discoveries.

The whole stack lives in a single [docker-compose.yml](docker-compose.yml) and runs inside a **Proxmox LXC container**.

## Contents

- [Architecture](#architecture)
- [Services](#services)
- [Music flow](#music-flow)
- [Storage](#storage)
- [Requirements](#requirements)
- [Installation](#installation)
- [Configuration](#configuration)
- [Useful commands](#useful-commands)
- [Monitoring scripts](#monitoring-scripts)
- [Troubleshooting](#troubleshooting)

## Architecture

```mermaid
flowchart LR
    subgraph EXT["Internet"]
        MULLVAD["Mullvad VPN<br/>(Switzerland)"]
        CF["Cloudflare Tunnel"]
        LB["ListenBrainz"]
        PLEXAMP["Plexamp<br/>(remote)"]
    end

    subgraph LAN["Local network"]
        BROWSER["Browser<br/>+ Web Scrobbler extension"]
        CLIENTS["Plex clients<br/>(LAN)"]
    end

    subgraph LXC["Proxmox LXC (Docker host)"]
        subgraph VPN["gluetun network (everything goes through the VPN)"]
            GLUETUN["gluetun<br/>:8080 :5030 :6881"]
            QBIT["qbittorrent"]
            SLSKD["slskd<br/>(Soulseek)"]
        end

        subgraph HOSTNET["Host network"]
            PLEX["plex<br/>:32400"]
        end

        subgraph ARR["*arr stack"]
            PROWLARR["prowlarr<br/>:9696"]
            SONARR["sonarr<br/>:8989"]
            RADARR["radarr<br/>:7878"]
            LIDARR["lidarr<br/>:8686"]
        end

        subgraph MUSIC["Music on demand"]
            PICKARR["pickarr<br/>:8090"]
            DISCOVERR["discoverr<br/>:8091"]
            MS["multi-scrobbler<br/>:9078"]
        end

        CLOUDFLARED["cloudflared"]
        STORAGE[("/mnt/media<br/>/mnt/donnees/Musiques")]
    end

    QBIT --- GLUETUN
    SLSKD --- GLUETUN
    GLUETUN ==>|WireGuard| MULLVAD

    PROWLARR -->|indexers| SONARR & RADARR & LIDARR
    SONARR & RADARR & LIDARR -->|send torrents| QBIT

    PICKARR -->|audio search| SLSKD
    PICKARR -->|library scan| PLEX
    DISCOVERR -->|weekly picks| PICKARR
    DISCOVERR -->|playlist| PLEX
    DISCOVERR -->|recommendations| LB

    MS -->|reads plays| PLEX
    BROWSER -->|webhook| MS
    MS -->|scrobbles| LB

    QBIT & SLSKD & PICKARR & SONARR & RADARR & LIDARR --> STORAGE
    PLEX --> STORAGE

    CLIENTS --> PLEX
    PLEXAMP --> CF --> CLOUDFLARED --> PLEX
```

Three network choices shape the stack:

- **qbittorrent** and **slskd** have no network of their own (`network_mode: "service:gluetun"`). All their traffic leaves through the Mullvad WireGuard tunnel, and their ports are published **on the gluetun service**. To add or change one of their ports, edit gluetun.
- **plex** uses the host network (`network_mode: host`), which LAN discovery requires. It therefore has no `ports:`, and the other containers reach it through `host.docker.internal:32400`.
- Remote access (Plexamp) goes through **cloudflared** (Cloudflare Tunnel): no port is opened on the router.

## Services

| Service | Role | Port | Behind the VPN |
| --- | --- | --- | --- |
| [gluetun](https://github.com/qdm12/gluetun) | Mullvad VPN client (WireGuard, Swiss servers) | publishes 8080, 5030, 6881 | — |
| [qbittorrent](https://www.qbittorrent.org/) | Torrent client | 8080 (via gluetun) | ✅ |
| [slskd](https://github.com/slskd/slskd) | Soulseek client | 5030 (via gluetun) | ✅ |
| [plex](https://www.plex.tv/) | Media server (movies, series, music for Plexamp) | 32400 (host network) | ❌ |
| [cloudflared](https://github.com/cloudflare/cloudflared) | Cloudflare tunnel for remote access to Plex | — | ❌ |
| [prowlarr](https://prowlarr.com/) | Indexer and tracker management | 9696 | ❌ |
| [sonarr](https://sonarr.tv/) | Series | 8989 | ❌ |
| [radarr](https://radarr.video/) | Movies | 7878 | ❌ |
| [lidarr](https://lidarr.audio/) | Music and discographies | 8686 | ❌ |
| [pickarr](https://gitlab.com/dhmetha/pickarr) | Spotify / YouTube / SoundCloud link → tagged file in the Plex library | 8090 | ❌ |
| [discoverr](https://github.com/jboucly/discoverr) | Weekly discoveries based on ListenBrainz | 8091 | ❌ |
| [multi-scrobbler](https://github.com/FoxxMD/multi-scrobbler) | Sends plays (Plex and browser) to ListenBrainz | 9078 | ❌ |

The web interfaces are reachable at `http://<LXC-IP>:<port>`.

## Music flow

```mermaid
flowchart TD
    LINK["Spotify / YouTube / SoundCloud link"] --> PICKARR["pickarr"]
    PICKARR -->|1. tries first| SLSKD["slskd (Soulseek)"]
    PICKARR -->|2. otherwise| YTDLP["yt-dlp"]
    SLSKD & YTDLP --> LIB["Musiques/pickarr"]
    LIB -->|scan| PLEX["Plex / Plexamp"]

    PLEX -->|plays| MS["multi-scrobbler"]
    WS["Web Scrobbler<br/>(SoundCloud in the browser)"] -->|webhook| MS
    MS --> LB["ListenBrainz"]

    LB -->|recommendations| DISCOVERR["discoverr<br/>(weekly)"]
    DISCOVERR -->|"picks (subfolder=Decouvertes)"| PICKARR
    PICKARR --> DISC["Musiques/pickarr/Decouvertes"]
    DISCOVERR -->|playlist| PLEX
    DISCOVERR -->|cleans up unliked tracks| DISC
```

1. **pickarr** turns a link into a tagged file. It looks for the audio on Soulseek (slskd), falls back to yt-dlp, and triggers a Plex scan. Everything lands in a single folder, `Musiques/pickarr`.
2. **multi-scrobbler** sends to ListenBrainz:
   - the Plex plays of the `PLEX_TOKEN` account (music libraries only);
   - plays made in the browser (SoundCloud for example), received from the [Web Scrobbler](https://web-scrobbler.com/) extension. In the extension, add a webhook (Accounts → Add Webhook) with the URL `http://<LXC-IP>:9078/api/webscrobbler`.
3. **discoverr** fetches the ListenBrainz recommendations every week, downloads them through pickarr into `Musiques/pickarr/Decouvertes`, builds a Plex playlist from them, and deletes the previous week's unliked tracks.

> [!IMPORTANT]
> The discoverr variables must stay consistent with each other: `PICKARR_LIBRARY_SUBDIR=pickarr`, `PICKARR_SUBFOLDER=Decouvertes`, `DISCOVERY_SUBDIR=pickarr/Decouvertes` and `ALLOW_DELETE_IN_PICKARR_LIBRARY=true`. Without the last one, the weekly cleanup deletes nothing. The cleanup never deletes outside `DISCOVERY_SUBDIR`.

## Storage

| Path in the LXC | Mounted in the containers | Content |
| --- | --- | --- |
| `/mnt/media` | `/media` | Movies, series, downloads (`downloads/`) |
| `/mnt/donnees/Musiques` | `/media/Musiques` (`/music` for pickarr and discoverr) | Music library |
| `/opt/appdata/<service>` | depends on the service | Configuration of slskd, pickarr, discoverr, multi-scrobbler |
| Docker volumes `<service>_config` | `/config` | Configuration of plex, qbittorrent and the *arr stack |

Rules to follow:

- `/mnt/media` is mounted at the **same path** (`/media`) in every container, so download and import paths match between qBittorrent and the *arr apps.
- slskd's `downloads` and `incomplete` folders are on the same volume, so slskd renames files instead of copying them.
- Services running as `user: "1000:1000"` (slskd, pickarr, discoverr, multi-scrobbler) need their `/opt/appdata/<service>` folder to be owned by UID 1000.

## Requirements

**Proxmox side (LXC configuration)**

- `nesting` and `keyctl` features enabled (needed for Docker inside an LXC).
- `/dev/net/tun` passed through to the container (needed by gluetun).
- Host storage mounted in the LXC at `/mnt/media` and `/mnt/donnees/Musiques`, owned by UID/GID 1000 **as seen from the LXC**. Watch the UID shift if the LXC is unprivileged.

**LXC side**

- Docker and Docker Compose.
- Logged in to `ghcr.io` (`docker login ghcr.io`): the pickarr and discoverr images are private GHCR packages.

**Accounts**

- Mullvad (WireGuard key), Cloudflare (tunnel), Plex, Soulseek and ListenBrainz.

## Installation

```bash
git clone <repo-url> media-server
cd media-server

cp .env.example .env          # then fill in the secrets
docker compose config         # checks the file and the variable interpolation
docker compose up -d
```

On discoverr's first start, dry-run mode is on (`DISCOVERR_DRY_RUN=true`): nothing is downloaded or deleted until it is turned off in its interface.

## Configuration

All variables are listed in [.env.example](.env.example).

| Variable | Used by | Description |
| --- | --- | --- |
| `MULLVAD_WIREGUARD_PRIVATE_KEY`, `MULLVAD_WIREGUARD_ADDRESS` | gluetun | Mullvad WireGuard key and address |
| `CLOUDFLARE_TUNNEL_TOKEN` | cloudflared | Tunnel token (configured from the Cloudflare dashboard) |
| `PLEX_CLAIM` | plex | Server claim token (first start) |
| `PLEX_TOKEN` | pickarr, discoverr, multi-scrobbler | Plex API access token |
| `SLSKD_SLSK_USERNAME`, `SLSKD_SLSK_PASSWORD` | slskd | Soulseek account |
| `SLSKD_WEB_USERNAME`, `SLSKD_WEB_PASSWORD` | slskd | Web interface login |
| `SLSKD_API_KEY` | slskd, pickarr | Shared API key (16 characters minimum) |
| `PICKARR_PASSWORD`, `PICKARR_API_KEY` | pickarr, discoverr | Interface password and API key |
| `DISCOGS_TOKEN` | pickarr | Genres through Discogs |
| `LISTENBRAINZ_TOKEN`, `LISTENBRAINZ_USER` | discoverr, multi-scrobbler | ListenBrainz account |
| `MULTI_SCROBBLER_ADMIN_SETUP_PW` | multi-scrobbler | Admin password |
| `DISCOVERR_PASSWORD`, `DISCOVERR_API_KEY` | discoverr | Interface password and key for scripts |
| `DISCOVERR_DRY_RUN` | discoverr | Dry-run mode on first start |

The `mullvad_wireguard_macos_ch_zrh/` folder (raw Mullvad configs) and the `.env` file are ignored by git.

## Useful commands

```bash
docker compose up -d <service>       # (re)creates a service after a change
docker compose logs -f <service>     # follows a service's logs
docker compose pull && docker compose up -d   # updates all images
docker exec gluetun wget -qO- https://am.i.mullvad.net/connected   # checks that the VPN is up
```

## Monitoring scripts

The [scripts/](scripts/) folder holds scripts to install **on the Proxmox host or the relevant machines**, not in the Docker stack. Each file states at the top where to put it. The Discord webhook URLs must be filled in by hand.

| Script | Role |
| --- | --- |
| [uptime-health-disk.sh](scripts/uptime-health-disk.sh) | Discord alerts for disk health (smartd) |
| [uptime-nas.sh](scripts/uptime-nas.sh) | Discord alerts for the ZFS pool (ZED): degraded disk, errors, end of scrub, resilver |
| [uptime-save-vm.sh](scripts/uptime-save-vm.sh) | Discord report of Proxmox backups (vzdump hook) |
| [update-caddy-interne-nextcloud.sh](scripts/update-caddy-interne-nextcloud.sh) | Weekly update of caddy-interne (systemd service and timer) |

## Troubleshooting

For VPN, permission or device errors, check the LXC configuration on the Proxmox side before changing the compose file.

| Symptom | Lead |
| --- | --- |
| gluetun does not start (`/dev/net/tun`) | The TUN device is not passed through to the LXC |
| qbittorrent or slskd do not start | They wait for gluetun to be `healthy`: check `docker compose logs gluetun` |
| Permission errors on `/media` or `/opt/appdata` | Owner differs from UID 1000 as seen from the LXC (unprivileged LXC) |
| pickarr or discoverr: `pull access denied` | The LXC is not logged in to `ghcr.io` |
| Plex unreachable from a container | Use `host.docker.internal:32400` with `extra_hosts: host-gateway` |
| discoverr's cleanup deletes nothing | `ALLOW_DELETE_IN_PICKARR_LIBRARY` is not `true`, or dry-run mode is on |
