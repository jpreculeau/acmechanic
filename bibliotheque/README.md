# 📚 Bibliothèque de services

Des scripts de maintenance **prêts à l'emploi**, tous bâtis sur le même moule (`lib/service.sh`). Les services Docker sont sauvegardés, mis à jour **seulement si le registre a du nouveau**, redémarrés puis contrôlés, et fournis avec un `docker-compose.yml` modèle.

## 🐳 Services Docker

| Service | Image | Sonde par défaut | Sauvegardé |
|---|---|---|---|
| [`jellyfin`](jellyfin/) | `jellyfin/jellyfin` | `:8096/health` | `config/ data/ plugins/` (hors métadonnées, trickplay, cache) |
| [`plex`](plex/) | `plexinc/pms-docker` | `:32400/identity` | `config/` (hors cache, métadonnées, logs) |
| [`audiobookshelf`](audiobookshelf/) | `advplyr/audiobookshelf` | `:13378/healthcheck` | `config/ metadata/` |
| [`arr`](arr/) | `linuxserver/{sonarr,radarr,prowlarr,lidarr}` | `:<port>/ping` | un dossier par service (hors logs, MediaCover) |
| [`cross-seed`](cross-seed/) | `crossseed/cross-seed` | `:2468/api/ping` | `config/` (+ contrôle des liens physiques, voir ci-dessous) |
| [`syncthing`](syncthing/) | `syncthing/syncthing` | `:8384/rest/noauth/health` | `config/` (clés, dossiers partagés) |
| [`vaultwarden`](vaultwarden/) | `vaultwarden/server` | `:8081/alive` | `data/` (hors cache d'icônes) |
| [`uptime-kuma`](uptime-kuma/) | `louislam/uptime-kuma` | `:3001` | `data/` |
| [`forgejo`](forgejo/) | `codeberg.org/forgejo/forgejo` | `:3000/api/healthz` | `data/` (hors logs, sessions, files d'attente) |
| [`portainer`](portainer/) | `portainer/portainer-ce` | `:9000/api/system/status` | `data/` |
| [`beszel`](beszel/) | `henrygd/beszel` + `beszel-agent` | `:8090` + bannière SSH de l'agent | `beszel_data/`, `beszel_agent_data/` |
| [`adguardhome`](adguardhome/) | `adguard/adguardhome` | `:3000/` (redirection 302 = sain) | `conf/` (via `sudo -n tar`, voir ci-dessous ; `work/` en option) |
| [`open-webui`](open-webui/) | `ghcr.io/open-webui/open-webui` | `:3080/health` | `data/` (hors cache, fichiers envoyés) |
| [`_modele`](_modele/) | à vous | à vous | à vous |

Images hors Docker Hub (Forgejo sur Codeberg, Open WebUI sur ghcr.io) : l'image est tirée à chaque passage et le conteneur n'est recréé que si elle a changé.

**AdGuard Home** (DNS du réseau, `network_mode: host`, port 53) :
- **Garde DNS** : tant que le conteneur n'a pas besoin d'être recréé, rien ne bouge. Sinon, la garde commune s'applique : un conteneur actif n'est **jamais** arrêté tant que l'image cible n'est pas en local (pull en échec = le DNS reste en service sur l'image actuelle). L'arrêt dure le temps de la sauvegarde et du redémarrage, pendant lesquels plus rien ne se résout.
- **Pendant cette coupure**, si l'hôte et Docker résolvent par ce conteneur, les pulls des autres services et la mise à jour des paquets du même passage peuvent échouer. Parade : un résolveur de l'hôte qui ne dépend pas de ce conteneur (second résolveur dans `/etc/resolv.conf`).
- **Redémarrage en échec** : le DNS reste coupé jusqu'à votre intervention (`docker compose up -d` dans le projet) ; ce service ne purge alors pas les images orphelines ; un nettoyage ultérieur du passage (autre service, `nettoyage`) peut les purger.
- **Sauvegarde** : `conf/` appartient à root et n'est lisible que par lui ; sans droits, `tar` saute les fichiers illisibles et rend quand même 0, d'où une archive vide sans erreur. Le service sauvegarde donc par `sudo -n tar` (`ADGUARDHOME_SUDO=oui`, défaut ; `non` si `conf/` vous appartient) ; si `sudo` demande un mot de passe, il s'arrête **avant** toute action. **Une règle sudoers qui autorise `tar` sans mot de passe équivaut à donner root** (`tar` lit et écrit n'importe où) ; elle doit aussi autoriser `true` (test de disponibilité). L'archive est écrite par votre compte, en `0600` (`lib/backup.sh`, pour tous les services) ; elle contient la configuration telle quelle (mot de passe haché compris) : gardez `BACKUP_ROOT` hors de portée des autres comptes.
- **Restauration** : à la main, `restore.sh` ne convient pas tel quel (`conf/` appartient à root). Conteneur arrêté (`docker compose down` dans le projet) : `sudo tar xzf <archive> -C <ADGUARDHOME_DONNEES>`, puis `docker compose up -d`.
- **`ADGUARDHOME_ELEMENTS`** : éléments sauvegardés (noms simples séparés par des espaces, validés ; défaut `conf`). `ADGUARDHOME_ELEMENTS="conf work"` ajoute `work/` : statistiques, journal des requêtes, baux DHCP si vous les utilisez, filtres (volumineux).
- **`ADGUARDHOME_URL`** : le **port** est celui choisi dans l'assistant d'installation (80 proposé ; 3000 avant l'assistant) et l'**adresse** celle d'écoute de l'interface : si elle n'écoute que sur une IP du réseau, `127.0.0.1` ne répond pas, mettez cette IP. Une sonde fausse fait échouer la vérification après chaque mise à jour. L'interface répond 302 (page de connexion, ou assistant avant la première configuration), accepté comme 200, 301, 401 et 403.
- **Sonde du compose** : un test DNS (`nslookup` de BusyBox, présent dans l'image) sur `127.0.0.1:53`, indépendant du port web. Un conteneur `unhealthy` est recréé à chaque passage, donc avec coupure DNS : si AdGuard n'écoute que sur une IP du réseau, adaptez-la.

**cross-seed et liens physiques** (`linkDirs` de `config.js`, `matchMode: "flexible"`) : avant la mise à jour du conteneur, chaque `dataDir` et le dossier d'arrivée de qBittorrent doivent avoir un `linkDir` sur le même système de fichiers — sinon point d'attention « hardlink impossible pour \<dossier\> : injection en échec » — et être montés dans le conteneur au même chemin que sur l'hôte (les chemins viennent de qBittorrent). Bilan : liens par tracker, liens orphelins (aucun torrent de qBittorrent ne pointe dessus). Rien n'est supprimé là ; le ménage des orphelins est **proposé** par `nettoyage`. Réglages : `CROSS_SEED_CONFIG` (`config.js` lu sur l'hôte, défaut `<CROSS_SEED_DONNEES>/config/config.js`), `CROSS_SEED_QBIT_URL` (API qBittorrent vue de l'hôte, identifiants compris ; défaut : l'entrée `qbittorrent:` de `torrentClients`), `CROSS_SEED_LIENS=non` pour désactiver ; `jq` requis pour l'API. Votre propre script cross-seed peut faire les mêmes contrôles : `source lib/xseed.sh` puis `xseed_controler <nom du conteneur>`. L'API est d'abord essayée sans identifiants (qBittorrent peut accepter l'hôte sans mot de passe) ; un refus des identifiants est mémorisé dans `~/.cache/acmechanic-qbit-refus` et le login n'est pas retenté tant que l'URL n'a pas changé (qBittorrent bannit l'hôte après quelques échecs, ce qui couperait aussi cross-seed) : après une correction côté qBittorrent, supprimez ce fichier. Seul un refus explicite des identifiants est mémorisé (pas un bannissement en cours ni une erreur passagère) ; le mot de passe est percent-encodé dans l'URL, comme dans `config.js`.

**Liens physiques : `liens.toml`** (source unique, `LIENS_CONFIG`, défaut `~/.config/liens/liens.toml`) : un dossier caché `.liens` par système de fichiers (un lien physique ne traverse jamais un système de fichiers), un sous-dossier par outil : `<racine>/xseed/<tracker>/` (liens de cross-seed, `linkDirs`) et `<racine>/<autre outil>/…` pour tout autre outil déclaré dans `[outils]` (par ex. `releases`). Le fichier liste les `[[disque]]` (`nom`, `racine`, `systeme`, `inodes_fiables` : `false` pour un montage SMB `noserverino`, dont les inodes sont inventés par le client) et, le temps d'une migration, les dossiers d'avant la convention (`[anciens]`, par outil) :

```toml
version = 1
[outils]
xseed = "xseed"
releases = "releases"
[[disque]]
nom = "Disque1"
racine = "/chemin/du/disque/.liens"
systeme = "xfs"
inodes_fiables = true
[anciens]
xseed = ["/chemin/du/disque/xseed-links"]
releases = ["/chemin/du/disque/ancien-dossier-releases"]
```

- **Lecture** : `python3` ≥ 3.11 (`tomllib`). Fichier absent, illisible ou `python3` trop ancien : le contrôle `liens` est ignoré avec la raison ; la protection du ménage retombe sur les noms conventionnels (`.liens`, `xseed-links`).
- **Ménage** : `nettoyage` ne supprime rien sous aucun de ces dossiers (racines `.liens` et anciens compris), pas seulement sous les `linkDirs`.
- **Service `liens`** (lecture seule) : signale comme point d'attention tout écart entre `liens.toml` et (1) les `linkDirs` de `config.js` (attendu : `<racine>/xseed` de chaque disque ; un ancien dossier déclaré est toléré), (2) les dossiers de release, contrôle générique **désactivé par défaut** (`LIENS_RELEASES_CONTENEUR` vide) : `LIENS_RELEASES_SCRIPT` est un script python de l'hôte, envoyé sur l'entrée standard de `timeout -k 5 $LIENS_DELAI docker exec -i [-u $LIENS_RELEASES_UTILISATEUR] <conteneur> python -` (le script doit borner lui-même sa durée : tuer le client docker ne tue pas le processus du conteneur) ; `docker container inspect` est lui aussi borné ; il affiche une ligne par dossier de release, vu du conteneur (`chemin` ou `étiquette<TAB>chemin`) ; chemins traduits par `docker inspect` et `LIENS_RELEASES_MONTAGES` (séparés par `;` ou saut de ligne) ; attendu : sous `<racine>/<outil>` pour la clé `LIENS_RELEASES_OUTIL` de `[outils]` (`releases` par défaut) ; conteneur, script ou outil absent, ou `LIENS_DELAI` (entier de 1 à 600, 60 s par défaut) invalide ou dépassé : contrôle sauté, avec un message distinct, (3) le disque : chaque racine existe, aucun dossier de liens n'appartient à root (cross-seed tourne en root et en crée), les ACL par défaut de la racine et de ses dossiers d'outil sont en place (disques à inodes fiables, `getfacl` ; `LIENS_ACL=non` pour ne pas les contrôler). Bilan : par disque et par outil, nombre de fichiers, espace réel (chaque inode compté une fois) et espace propre (inodes dont tous les noms sont dans le dossier : seuls ceux-là libèrent de la place si on les retire ; non calculé pour un disque à inodes non fiables). Un script maison appelle `liens_controler` après `source lib/common.sh` et `lib/liens.sh`.

## 🔧 Maintenance de la machine

| Service | Ce qu'il fait | Ce qu'il ne fait **jamais** |
|---|---|---|
| [`depots-git`](depots-git/) | Met à jour vos scripts et outils clonés par git (`DEPOTS_GIT`) en avance rapide, sur la branche par défaut de leur amont seulement, sous un verrou par clone partagé avec `acmefrag`, reportée tant qu'une unité systemd déclarée qui exécute ce code tourne (`DEPOTS_GIT_UNITES`), puis redémarre les services permanents déclarés (`DEPOTS_GIT_RELANCER`) ; signale les nouveautés du dépôt chezmoi | écraser des modifications locales ; changer le code sous une unité déclarée en cours ; démarrer un service arrêté ; appliquer `chezmoi update` |
| [`outils-ia`](outils-ia/) | Claude Code, CLI npm (`IA_NPM`), outils `uv`/`pipx`, pi.dev, Hermes (+ sauvegarde de leur configuration) ; Ollama par son installeur officiel avec `OLLAMA_MAJ=oui` (service remis dans son état, retour à l'ancienne version en cas d'échec) | mettre à jour Hermes depuis une session Hermes ; installer Ollama sans `OLLAMA_MAJ=oui` (signalé seulement) |
| [`session-graphique`](session-graphique/) | Gestionnaire de fenêtres (Hyprland, Sway, labwc, Wayfire, niri : version, greffons `hyprpm`) ; barre et outils installés par pip depuis git **avec vos correctifs** (branches fusionnées, conflits connus rejoués par `git rerere`), copie de sécurité et retour arrière ; relance de la barre proposée | installer si un correctif ne s'applique plus : rien ne change, point d'attention |
| [`micrologiciel`](micrologiciel/) | Signale les mises à jour de l'EEPROM du Raspberry Pi et des micrologiciels LVFS (`fwupd`) | flasher quoi que ce soit : la commande à lancer vous est donnée |
| [`nettoyage`](nettoyage/) | Images Docker sans étiquette, cache de construction, journal systemd, cache des paquets, journaux d'Acmechanic trop gros, vieilles vignettes ; **propose** (point d'attention, jamais automatique) le retrait des liens cross-seed orphelins dont l'inode a encore un autre nom (`st_nlink > 1`), la commande proposée revérifiant cet autre nom fichier par fichier | toucher aux volumes Docker, aux conteneurs arrêtés, à vos données ; supprimer quoi que ce soit sous un dossier de liens (`linkDirs` de cross-seed, tout `xseed-links`, `.liens` et anciens dossiers de `liens.toml`) ; retirer le dernier nom d'un inode |
| [`acmefrag`](acmefrag/) | Met à jour [AcmeFrag](https://github.com/jpreculeau/AcmeFrag), lance ses tests, surveille la santé SMART du disque (`--sante`, lecture seule ; dégradation = point d'attention), mesure la fragmentation **sans modifier** (`--dry-run`) et reprend au bilan les lignes « liens ignorés » et « multi-noms » de son rapport quand il les écrit (liens physiques ; un AcmeFrag plus ancien : rien, sans erreur) | défragmenter : c'est long, et ça reste dans sa propre tâche planifiée |
| [`dns`](dns/) | Contrôle en lecture seule, sans effet tant qu'aucun réglage n'est posé : tunnels WireGuard (`DNS_WG_INTERFACES` : interface présente, dernier handshake de `DNS_HANDSHAKE_MAX` s au plus, par `sudo -n wg show <interface> latest-handshakes`), résolveurs (`DNS_RESOLVEURS`, IPv4, IPv6 ou nom d'hôte : `2001:db8::53` ou `[2001:db8::53]:5335` ; chacun répond `NOERROR` avec une IPv4 autre que `127.0.0.1` et `0.0.0.0` pour `DNS_DOMAINE_REFERENCE`) et blocage (`DNS_BLOCAGE_DOMAINES` : aucun ne doit résoudre en `127.0.0.1`, via `DNS_BLOCAGE_RESOLVEUR` ; `SERVFAIL`, `REFUSED` ou panne = vérification impossible, en échec) ; plusieurs pairs WireGuard : le plus récent handshake compte ; un contrôle en échec est une étape en échec | rien modifier ni redémarrer ; afficher une clé WireGuard ; demander un mot de passe à `sudo` : `sudo -n` seulement, pour la seule commande `wg show <interface> latest-handshakes` (règle sudoers requise, sinon l'étape échoue proprement) |
| [`liens`](liens/) | Contrôle de cohérence, en lecture seule, de la configuration unique des liens physiques (`liens.toml`, voir ci-dessous) : `linkDirs` de `config.js`, dossiers de release (si activé), racines, propriétaire et ACL par défaut ; bilan d'espace par disque et par outil | créer, modifier ou supprimer quoi que ce soit ; échouer parce que `liens.toml`, `python3` ou le conteneur des releases manque (étape ignorée ou sautée, avec la raison) |
| [`flatpak`](flatpak/) | Met à jour les Flatpak, sauvegarde à froid les applications de `FLATPAK_SAUVEGARDES` (minuteries suspendues, verrou du client torrent, relance contrôlée) | — |

**Et Acmechanic lui-même ?** Il se met à jour tout seul, **en fin de run** (jamais pendant : les services en cours liraient un mélange de deux versions), en avance rapide et seulement si son dossier n'a pas de modifications locales. `ACMECHANIC_AUTO_MAJ=signaler` pour être seulement prévenu, `non` pour désactiver.

## 🚀 Activer un service

```bash
cd ~/acmechanic
ln -s "$PWD/bibliotheque/jellyfin" services/jellyfin   # lien : suit les mises à jour du dépôt
acmechanic --liste                                     # « jellyfin  détecté automatiquement »
```

Les services Docker cherchent leur `docker-compose.yml` dans `<NOM>_PROJET` (par défaut `~/<nom>`). Partez du modèle fourni si vous n'en avez pas.

## ⚙️ Réglages

Aucun script n'est à modifier : tout se surcharge dans `local.conf` (modèle : [`local.conf.example`](../local.conf.example)).

**Services Docker** — une convention unique :

| Variable | Rôle | Exemple |
|---|---|---|
| `<NOM>_PROJET` | dossier du `docker-compose.yml` | `JELLYFIN_PROJET=/opt/media/jellyfin` |
| `<NOM>_DONNEES` | dossier source des sauvegardes | `SYNCTHING_DONNEES=$HOME/syncthing` |
| `<NOM>_URL` | sonde HTTP depuis l'hôte (vide = healthcheck Docker seul) | `JELLYFIN_URL=http://192.0.2.10:8096/health` |
| `<NOM>_CANAL` | tag suivi : `latest`, ou un canal de pointe | `SONARR_CANAL=develop` |

`<NOM>` = nom du conteneur en majuscules, `-` → `_` (`uptime-kuma` → `UPTIME_KUMA_*`). Spécifiques : `JELLYFIN_SUDO=oui`, `ADGUARDHOME_SUDO=non`, `ADGUARDHOME_ELEMENTS`, `ARR_SERVICES=(sonarr radarr)`, `BESZEL_AGENT_PORT`.

**Canal de pointe** : avec `develop`, `edge`, `unstable`…, `choisir_tag` compare la date de publication du canal et de `latest` et retient **le plus récent** — un canal abandonné ne vous fige jamais sur une vieille image.

**Maintenance** — chaque service documente ses réglages en tête de script : `DEPOTS_GIT`, `DEPOTS_GIT_UNITES`, `DEPOTS_GIT_RELANCER`, `DEPOTS_APPLIQUER`, `VERROU_DEPOT_ATTENTE`, `CHEZMOI_VERIFIER` ; `IA_OUTILS`, `IA_NPM`, `OLLAMA_MODELES_MAJ` ; `NETTOYAGE_*` ; `DNS_WG_INTERFACES`, `DNS_HANDSHAKE_MAX`, `DNS_RESOLVEURS`, `DNS_DOMAINE_REFERENCE`, `DNS_BLOCAGE_DOMAINES`, `DNS_BLOCAGE_RESOLVEUR`, `DNS_DELAI` (validés avant usage, jamais évalués) ; `ACMEFRAG_DOSSIER`, `ACMEFRAG_CIBLE`, `ACMEFRAG_SANTE_CIBLE`, `ACMEFRAG_DELAI_SANTE` ; `LIENS_CONFIG`, `LIENS_RELEASES_CONTENEUR`, `LIENS_RELEASES_SCRIPT`, `LIENS_RELEASES_OUTIL`, `LIENS_RELEASES_UTILISATEUR`, `LIENS_RELEASES_MONTAGES`, `LIENS_DELAI`, `LIENS_PROPRIETAIRE_INTERDIT`, `LIENS_ACL` (`liens.toml` : `lib/liens.sh`) ; `CROSS_SEED_CONFIG`, `CROSS_SEED_QBIT_URL`, `CROSS_SEED_LIENS`, `NETTOYAGE_XSEED` (liens physiques de cross-seed : `lib/xseed.sh`, partagé par `cross-seed` et `nettoyage` ; `jq` requis pour l'API qBittorrent).

## 🧩 Contrat d'un compose compatible

- `container_name` **identique** au nom du service ;
- tag piloté par `${<NOM>_TAG:-latest}` ;
- un `healthcheck` avec `start_interval: 5s` : « healthy » est constaté quelques secondes après le redémarrage ;
- un `name:` de projet explicite si plusieurs fichiers compose partagent un dossier (sinon `up --remove-orphans` de l'un supprime les conteneurs de l'autre) ;
- les secrets (clés, jetons) dans un `.env` à côté du compose, jamais dans un dépôt.

## ✍️ Ajouter un service

```bash
cp -r bibliotheque/_modele services/mon-app
mv services/mon-app/_modele.sh services/mon-app/mon-app.sh
```

Adaptez `SERVICE_NAME`, les réglages et l'appel `docker_standard <conteneur> <image:canal> <url> <données> <éléments...>`. Plusieurs conteneurs : un appel par conteneur (voir `arr`, `beszel`). Pour une étape dont le succès conditionne la suite : `etape "libellé" <délai> cmd...` (renvoie 1 en cas d'échec). Pour un constat relevé en passant (compteur d'un outil, espace mesuré) : `noter_bilan "libellé" "info"`, une ligne `INFO` du bilan qui ne compte pas comme une étape. Tout calcul d'espace passe par `espace_reel <chemins...>` (un inode à plusieurs noms compte une fois) ; `meme_fs a b` dit si un lien physique entre deux chemins est possible. Pour une action que l'utilisateur doit faire lui-même : `point_attention "message" "commande à lancer" "pourquoi" "attendu"` — elle apparaît dans le bloc « Points d'attention » du bilan, et la commande est proposée en fin de passage avec le pourquoi (ce que l'on risque à ne rien faire) et l'attendu (ce que fait la commande). Un service utile aux autres ? Les PR sont bienvenues.
