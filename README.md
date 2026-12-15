# media-server

🇬🇧 [English version](README.en.md)

Serveur multimédia auto-hébergé : films, séries et musique, avec téléchargements protégés par VPN, écoute à distance via Plexamp et découvertes musicales hebdomadaires automatiques.

Toute la stack tient dans un seul [docker-compose.yml](docker-compose.yml) et tourne dans un **conteneur LXC Proxmox**.

## Sommaire

- [Architecture](#architecture)
- [Services](#services)
- [Flux musical](#flux-musical)
- [Stockage](#stockage)
- [Prérequis](#prérequis)
- [Installation](#installation)
- [Configuration](#configuration)
- [Commandes utiles](#commandes-utiles)
- [Scripts de supervision](#scripts-de-supervision)
- [Dépannage](#dépannage)

## Architecture

```mermaid
flowchart LR
    subgraph EXT["Internet"]
        MULLVAD["Mullvad VPN<br/>(Suisse)"]
        CF["Cloudflare Tunnel"]
        LB["ListenBrainz"]
        PLEXAMP["Plexamp<br/>(à distance)"]
    end

    subgraph LAN["Réseau local"]
        BROWSER["Navigateur<br/>+ extension Web Scrobbler"]
        CLIENTS["Clients Plex<br/>(LAN)"]
    end

    subgraph LXC["LXC Proxmox (hôte Docker)"]
        subgraph VPN["Réseau de gluetun (tout passe par le VPN)"]
            GLUETUN["gluetun<br/>:8080 :5030 :6881"]
            QBIT["qbittorrent"]
            SLSKD["slskd<br/>(Soulseek)"]
        end

        subgraph HOSTNET["Réseau de l'hôte"]
            PLEX["plex<br/>:32400"]
        end

        subgraph ARR["Stack *arr"]
            PROWLARR["prowlarr<br/>:9696"]
            SONARR["sonarr<br/>:8989"]
            RADARR["radarr<br/>:7878"]
            LIDARR["lidarr<br/>:8686"]
        end

        subgraph MUSIC["Musique à la demande"]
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

    PROWLARR -->|indexeurs| SONARR & RADARR & LIDARR
    SONARR & RADARR & LIDARR -->|envoie les torrents| QBIT

    PICKARR -->|recherche audio| SLSKD
    PICKARR -->|scan de bibliothèque| PLEX
    DISCOVERR -->|picks de la semaine| PICKARR
    DISCOVERR -->|playlist| PLEX
    DISCOVERR -->|recommandations| LB

    MS -->|lit les écoutes| PLEX
    BROWSER -->|webhook| MS
    MS -->|scrobbles| LB

    QBIT & SLSKD & PICKARR & SONARR & RADARR & LIDARR --> STORAGE
    PLEX --> STORAGE

    CLIENTS --> PLEX
    PLEXAMP --> CF --> CLOUDFLARED --> PLEX
```

Trois choix de réseau structurent la stack :

- **qbittorrent** et **slskd** n'ont pas de réseau propre (`network_mode: "service:gluetun"`). Tout leur trafic sort par le tunnel WireGuard de Mullvad, et leurs ports sont publiés **sur le service gluetun**. Pour ajouter ou modifier un de leurs ports, il faut éditer gluetun.
- **plex** utilise le réseau de l'hôte (`network_mode: host`), indispensable pour la découverte sur le LAN. Il n'a donc pas de `ports:` et les autres conteneurs le joignent via `host.docker.internal:32400`.
- L'accès distant (Plexamp) passe par **cloudflared** (Cloudflare Tunnel) : aucun port n'est ouvert sur la box.

## Services

| Service | Rôle | Port | Derrière le VPN |
| --- | --- | --- | --- |
| [gluetun](https://github.com/qdm12/gluetun) | Client VPN Mullvad (WireGuard, serveurs en Suisse) | publie 8080, 5030, 6881 | — |
| [qbittorrent](https://www.qbittorrent.org/) | Client torrent | 8080 (via gluetun) | ✅ |
| [slskd](https://github.com/slskd/slskd) | Client Soulseek | 5030 (via gluetun) | ✅ |
| [plex](https://www.plex.tv/) | Serveur multimédia (films, séries, musique pour Plexamp) | 32400 (réseau hôte) | ❌ |
| [cloudflared](https://github.com/cloudflare/cloudflared) | Tunnel Cloudflare pour l'accès distant à Plex | — | ❌ |
| [prowlarr](https://prowlarr.com/) | Gestion des indexeurs et trackers | 9696 | ❌ |
| [sonarr](https://sonarr.tv/) | Séries | 8989 | ❌ |
| [radarr](https://radarr.video/) | Films | 7878 | ❌ |
| [lidarr](https://lidarr.audio/) | Musique et discographies | 8686 | ❌ |
| [pickarr](https://gitlab.com/dhmetha/pickarr) | Lien Spotify / YouTube / SoundCloud → fichier tagué dans la bibliothèque Plex | 8090 | ❌ |
| [discoverr](https://github.com/jboucly/discoverr) | « Découvertes de la semaine » à partir de ListenBrainz | 8091 | ❌ |
| [multi-scrobbler](https://github.com/FoxxMD/multi-scrobbler) | Envoie les écoutes (Plex et navigateur) à ListenBrainz | 9078 | ❌ |

Les interfaces web sont accessibles sur `http://<IP-du-LXC>:<port>`.

## Flux musical

```mermaid
flowchart TD
    LINK["Lien Spotify / YouTube / SoundCloud"] --> PICKARR["pickarr"]
    PICKARR -->|1. cherche d'abord| SLSKD["slskd (Soulseek)"]
    PICKARR -->|2. sinon| YTDLP["yt-dlp"]
    SLSKD & YTDLP --> LIB["Musiques/pickarr"]
    LIB -->|scan| PLEX["Plex / Plexamp"]

    PLEX -->|écoutes| MS["multi-scrobbler"]
    WS["Web Scrobbler<br/>(SoundCloud dans le navigateur)"] -->|webhook| MS
    MS --> LB["ListenBrainz"]

    LB -->|recommandations| DISCOVERR["discoverr<br/>(chaque semaine)"]
    DISCOVERR -->|"picks (subfolder=Decouvertes)"| PICKARR
    PICKARR --> DISC["Musiques/pickarr/Decouvertes"]
    DISCOVERR -->|playlist| PLEX
    DISCOVERR -->|ménage des titres non aimés| DISC
```

1. **pickarr** transforme un lien en fichier tagué. Il cherche l'audio sur Soulseek (slskd), puis se rabat sur yt-dlp, et déclenche un scan Plex. Tout atterrit dans un seul dossier, `Musiques/pickarr`.
2. **multi-scrobbler** envoie à ListenBrainz :
   - les écoutes Plex du compte du `PLEX_TOKEN` (bibliothèques musicales uniquement) ;
   - les écoutes faites dans le navigateur (SoundCloud par exemple), reçues de l'extension [Web Scrobbler](https://web-scrobbler.com/). Dans l'extension, ajouter un webhook (Accounts → Add Webhook) avec l'URL `http://<IP-du-LXC>:9078/api/webscrobbler`.
3. **discoverr** récupère chaque semaine les recommandations ListenBrainz, les télécharge via pickarr dans `Musiques/pickarr/Decouvertes`, en fait une playlist Plex et supprime les titres non aimés de la semaine précédente.

> [!IMPORTANT]
> Les variables de discoverr doivent rester cohérentes entre elles : `PICKARR_LIBRARY_SUBDIR=pickarr`, `PICKARR_SUBFOLDER=Decouvertes`, `DISCOVERY_SUBDIR=pickarr/Decouvertes` et `ALLOW_DELETE_IN_PICKARR_LIBRARY=true`. Sans cette dernière, le ménage hebdomadaire ne supprime rien. Le ménage ne supprime jamais en dehors de `DISCOVERY_SUBDIR`.

## Stockage

| Chemin dans le LXC | Monté dans les conteneurs | Contenu |
| --- | --- | --- |
| `/mnt/media` | `/media` | Films, séries, téléchargements (`downloads/`) |
| `/mnt/donnees/Musiques` | `/media/Musiques` (`/music` pour pickarr et discoverr) | Bibliothèque musicale |
| `/opt/appdata/<service>` | selon le service | Configuration de slskd, pickarr, discoverr, multi-scrobbler |
| volumes Docker `<service>_config` | `/config` | Configuration de plex, qbittorrent et de la stack *arr |

Règles à respecter :

- `/mnt/media` est monté au **même chemin** (`/media`) dans tous les conteneurs, pour que les chemins de téléchargement et d'import correspondent entre qBittorrent et les *arr.
- Les dossiers `downloads` et `incomplete` de slskd sont sur le même volume, pour que slskd renomme les fichiers au lieu de les copier.
- Les services lancés en `user: "1000:1000"` (slskd, pickarr, discoverr, multi-scrobbler) ont besoin que leur dossier `/opt/appdata/<service>` appartienne à l'UID 1000.

## Prérequis

**Côté Proxmox (configuration du LXC)**

- Fonctionnalités `nesting` et `keyctl` activées (nécessaires à Docker dans un LXC).
- `/dev/net/tun` transmis au conteneur (nécessaire à gluetun).
- Stockage de l'hôte monté dans le LXC sur `/mnt/media` et `/mnt/donnees/Musiques`, appartenant à l'UID/GID 1000 **vus depuis le LXC**. Attention au décalage d'UID si le LXC est non privilégié.

**Côté LXC**

- Docker et Docker Compose.
- Connexion à `ghcr.io` (`docker login ghcr.io`) : les images de pickarr et discoverr sont des packages GHCR privés.

**Comptes**

- Mullvad (clé WireGuard), Cloudflare (tunnel), Plex, Soulseek et ListenBrainz.

## Installation

```bash
git clone <url-du-repo> media-server
cd media-server

cp .env.example .env          # puis remplir les secrets
docker compose config         # vérifie le fichier et l'interpolation des variables
docker compose up -d
```

Au premier démarrage de discoverr, le mode simulation est actif (`DISCOVERR_DRY_RUN=true`) : rien n'est téléchargé ni supprimé tant qu'il n'est pas désactivé dans son interface.

## Configuration

Toutes les variables sont listées dans [.env.example](.env.example).

| Variable | Utilisée par | Description |
| --- | --- | --- |
| `MULLVAD_WIREGUARD_PRIVATE_KEY`, `MULLVAD_WIREGUARD_ADDRESS` | gluetun | Clé et adresse WireGuard Mullvad |
| `CLOUDFLARE_TUNNEL_TOKEN` | cloudflared | Jeton du tunnel (configuré depuis le tableau de bord Cloudflare) |
| `PLEX_CLAIM` | plex | Jeton de réclamation du serveur (premier démarrage) |
| `PLEX_TOKEN` | pickarr, discoverr, multi-scrobbler | Jeton d'accès à l'API Plex |
| `SLSKD_SLSK_USERNAME`, `SLSKD_SLSK_PASSWORD` | slskd | Compte Soulseek |
| `SLSKD_WEB_USERNAME`, `SLSKD_WEB_PASSWORD` | slskd | Accès à l'interface web |
| `SLSKD_API_KEY` | slskd, pickarr | Clé d'API partagée (16 caractères minimum) |
| `PICKARR_PASSWORD`, `PICKARR_API_KEY` | pickarr, discoverr | Mot de passe de l'interface et clé d'API |
| `DISCOGS_TOKEN` | pickarr | Genres via Discogs |
| `LISTENBRAINZ_TOKEN`, `LISTENBRAINZ_USER` | discoverr, multi-scrobbler | Compte ListenBrainz |
| `MULTI_SCROBBLER_ADMIN_SETUP_PW` | multi-scrobbler | Mot de passe d'administration |
| `DISCOVERR_PASSWORD`, `DISCOVERR_API_KEY` | discoverr | Mot de passe de l'interface et clé pour les scripts |
| `DISCOVERR_DRY_RUN` | discoverr | Mode simulation au premier démarrage |

Le dossier `mullvad_wireguard_macos_ch_zrh/` (configurations Mullvad brutes) et le fichier `.env` sont ignorés par git.

## Commandes utiles

```bash
docker compose up -d <service>       # (re)crée un service après modification
docker compose logs -f <service>     # suit les logs d'un service
docker compose pull && docker compose up -d   # met à jour toutes les images
docker exec gluetun wget -qO- https://am.i.mullvad.net/connected   # vérifie que le VPN est actif
```

## Scripts de supervision

Le dossier [scripts/](scripts/) contient des scripts à installer **sur l'hôte Proxmox ou les machines concernées**, pas dans la stack Docker. Chaque fichier indique en tête le chemin où le placer. Les URL de webhook Discord sont à renseigner à la main.

| Script | Rôle |
| --- | --- |
| [uptime-health-disk.sh](scripts/uptime-health-disk.sh) | Alertes Discord de santé des disques (smartd) |
| [uptime-nas.sh](scripts/uptime-nas.sh) | Alertes Discord du pool ZFS (ZED) : disque dégradé, erreurs, fin de scrub, reconstruction |
| [uptime-save-vm.sh](scripts/uptime-save-vm.sh) | Rapport Discord des sauvegardes Proxmox (hook vzdump) |
| [update-caddy-interne-nextcloud.sh](scripts/update-caddy-interne-nextcloud.sh) | Mise à jour hebdomadaire de caddy-interne (service et timer systemd) |

## Dépannage

Pour les erreurs de VPN, de permissions ou de périphérique, vérifier d'abord la configuration du LXC côté Proxmox avant de modifier le compose.

| Symptôme | Piste |
| --- | --- |
| gluetun ne démarre pas (`/dev/net/tun`) | Le périphérique TUN n'est pas transmis au LXC |
| qbittorrent ou slskd ne démarrent pas | Ils attendent que gluetun soit `healthy` : vérifier `docker compose logs gluetun` |
| Erreurs de permission sur `/media` ou `/opt/appdata` | Propriétaire différent de l'UID 1000 vu depuis le LXC (LXC non privilégié) |
| pickarr ou discoverr : `pull access denied` | Le LXC n'est pas connecté à `ghcr.io` |
| Plex introuvable depuis un conteneur | Utiliser `host.docker.internal:32400` avec `extra_hosts: host-gateway` |
| Le ménage de discoverr ne supprime rien | `ALLOW_DELETE_IN_PICKARR_LIBRARY` n'est pas à `true`, ou le mode simulation est actif |
