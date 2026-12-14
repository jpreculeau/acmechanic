# 🔧 ACMECHANIC

> **Le mécano ACME de votre serveur maison** — une seule commande pour sauvegarder, mettre à jour et vérifier vos conteneurs, vos Flatpak et le système. *Bip bip !*

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![Bash](https://img.shields.io/badge/bash-%23121011.svg?style=flat&logo=gnu-bash&logoColor=white)](https://www.gnu.org/software/bash/)
[![Platform](https://img.shields.io/badge/platform-Raspberry%20Pi%20%7C%20Debian-red)](https://www.raspberrypi.org/)
[![Version](https://img.shields.io/badge/version-1.1.0-green.svg)](CHANGELOG.md)

## 📖 Description

**ACMECHANIC** orchestre la maintenance d'un petit serveur (Raspberry Pi, NAS maison, mini-PC Debian) : chaque service est **sauvegardé**, **mis à jour seulement s'il y a du nouveau**, **relancé** puis **contrôlé** (healthcheck Docker ou sonde HTTP). Les services tournent **en parallèle**, bridés en CPU/RAM/E/S pour que la machine reste réactive, et le tout s'affiche dans un **tableau fixe façon dessin animé** aux couleurs de votre terminal.

### 🎬 Cas d'usage

- **Serveur maison** avec une poignée de conteneurs Docker Compose à tenir à jour sans casse
- **Raspberry Pi** où un `docker compose pull` de tout le parc fige le bureau
- **Mises à jour sans surveillance** (cron, timer systemd) avec sauvegarde restaurable avant chaque changement

### ✨ Fonctionnalités

- 📚 **Bibliothèque de services** standardisés : Jellyfin, Plex, *arr, Syncthing, Vaultwarden, Forgejo, Open WebUI… — réglables sans toucher au code
- 🧹 **Maintenance de la machine** : vos dépôts git, outils d'IA, micrologiciel (signalé), nettoyage prudent, [AcmeFrag](https://github.com/jpreculeau/AcmeFrag)
- 🔄 **Auto-mise à jour** d'Acmechanic en fin de run (avance rapide, jamais sur des modifications locales)
- 🔍 **Découverte automatique** : tout script `services/<nom>/<nom>.sh` qui source `lib/common.sh` est un service — rien à déclarer
- 🚦 **Mise à jour à bon escient** : l'image n'est tirée que si le registre (Docker Hub) a un digest plus récent, si la config compose a changé, ou si le conteneur est arrêté / tourne une ancienne image
- 💾 **Sauvegardes vérifiables** : archive `.tar.gz` + manifeste SHA-256, rotation, restauration interactive avec filet de sécurité (`restore.sh`)
- 🩺 **Santé réelle** : attente du `healthy` Docker (sonde définie par le service), repli sur une URL
- ⚡ **Parallèle et bridé** : un cgroup `systemd-run --user` par service (CPU, RAM, pids) + `nice`/`ionice`
- 🖥️ **Tableau fixe** : une case par service, rangées du plus rapide (en haut à gauche) au plus lent d'après les durées réelles du passage précédent ; au moins 6 lignes de détail par cadre (`ACMECHANIC_LIGNES_MIN`) avec un ascenseur quand tout ne tient pas (molette, flèches, Page préc./suiv., Début/Fin ; le suivi automatique reprend après 20 s ou avec Fin) : les services terminés, en haut, sont poussés pour laisser voir ceux qui travaillent encore ; une dernière rangée incomplète prend toute la largeur ; lignes colorées comme à l'écran (sans horodatage), icônes Nerd Font, 16 couleurs du thème du terminal
- 🔔 **Points d'attention** : toute action à faire par vous (micrologiciel, redémarrage, mise à jour non appliquée…) est regroupée en fin de passage, avec la commande à lancer — `point_attention` pour vos propres services
- ▶️ **Actions proposées** : en fin de passage, Acmechanic propose de lancer chaque commande, avec le constat, le pourquoi (ce que l'on risque à ne rien faire) et l'attendu (ce que fait la commande) ; non par défaut, redémarrage en dernier ; lancé par cron, `acmechanic --actions` les repropose plus tard
- 🔢 **Bilan lisible** : services mis à jour / inchangés / en échec, total des étapes, et versions dont seule la partie qui change est mise en évidence (façon nala)
- 🌍 **Multilingue** : français et anglais (textes « dessin animé » compris), autres langues par simple catalogue
- 🛡️ **Robuste** : verrous `flock`, délais par étape, watchdog anti-fige, Ctrl+C / fermeture de terminal qui arrêtent proprement tout l'arbre
- 🐧 **Système** : Nala (ou APT en repli), rafraîchissement des dépôts anticipé pendant les services, fichiers de configuration modifiés gardés (la version du paquet en `.dpkg-dist`), signalement du redémarrage requis

## 🚀 Installation

```bash
git clone https://github.com/jpreculeau/acmechanic.git ~/acmechanic
cd ~/acmechanic
cp local.conf.example local.conf        # réglages machine (optionnel)

# Activer des services de la bibliothèque (liens : suivent les mises à jour)
ln -s "$PWD/bibliotheque/jellyfin" services/jellyfin
ln -s "$PWD/bibliotheque/flatpak"  services/flatpak
acmechanic --liste                      # vérifier la détection

# Optionnel : commande globale
sudo ln -s ~/acmechanic/acmechanic.sh /usr/local/bin/acmechanic
```

**Dépendances** : `bash` ≥ 5, `docker` + plugin `compose`, `curl`, `tar`, `flock`, `timeout` (coreutils). Optionnel : `nala`, `flatpak`, `systemd-run` (bridage), `fuser` (paquet `psmisc` : nomme le processus qui tient un verrou), `jq` (réponses de l'API qBittorrent : liens cross-seed orphelins), `dig` (paquet `dnsutils` ou `bind9-dnsutils`), `ip` (`iproute2`) et `wg` (`wireguard-tools`, lancé par `sudo -n`) : service `dns`, une [Nerd Font](https://www.nerdfonts.com/) pour les icônes.

Pour les mises à jour système, `sudo` doit être utilisable sans mot de passe (`sudo -v` avant de lancer, ou règle `sudoers` dédiée) ; sinon ces étapes sont simplement **ignorées**.

## 💻 Utilisation

```bash
acmechanic              # services, puis système
acmechanic --liste      # ce qui serait fait, sans rien faire
./restore.sh            # sauvegardes disponibles
./restore.sh mon-app    # choisir une archive et restaurer
```

| Option | Description |
|---|---|
| *(aucune)* | Services en parallèle, puis mise à jour du système |
| `--services` | Uniquement les services |
| `--systeme` | Uniquement le système (Nala, ou APT) |
| `--liste` | Services détectés, écartés, ordre imposé — sans rien exécuter |
| `--themes` | Aperçu des thèmes d'affichage |
| `--actions` | Reproposer les actions du dernier passage (points d'attention) |
| `--version` | Version |
| `--aide`, `-h` | Aide |

Le code de sortie est le **nombre d'étapes en échec** (0 = tout va bien) : pratique en cron.

| Variable d'environnement | Effet |
|---|---|
| `ACMECHANIC_TABLEAU=non` | Affichage ligne à ligne (automatique hors terminal) |
| `ACMECHANIC_ICONES=non` | Symboles Unicode simples au lieu des icônes Nerd Font |
| `LIMITES_RESSOURCES=non` | Pas de cgroup ni de `nice`/`ionice` |
| `ACMECHANIC_PROPOSER=non` | Ne pas proposer de lancer les actions en fin de passage |
| `ACMECHANIC_DELAI_REPONSE=30` | Délai (s) des questions, avec décompte ; passé ce délai, la réponse par défaut (non) s'applique. `0` = sans limite |
| `ACMECHANIC_SOURIS=non` | Pas de défilement à la molette (garde la sélection de texte à la souris) |
| `ACMECHANIC_LIGNES_MIN=8` | Lignes de détail minimum par cadre (défaut 6) ; au-delà de l'écran, la grille défile |
| `ACMECHANIC_THEME=godzilla` | Thème d'affichage (`acmechanic --themes` pour la liste ; `hasard` : tiré au sort à chaque passage) |
| `ACMECHANIC_LANGUE=en` | Langue de l'affichage (`fr`, `en`… ; défaut : celle du système, anglais à défaut) |
| `ACMECHANIC_AUTO_MAJ=signaler` | Prévenir d'une nouvelle version d'Acmechanic sans l'appliquer (`non` : ne rien faire) |

### 📚 Bibliothèque et services maison

La [bibliothèque](bibliotheque/README.md) fournit une vingtaine de services prêts à l'emploi : services Docker (Jellyfin, Plex, *arr, Syncthing, Vaultwarden, Forgejo, Open WebUI…) avec leur `docker-compose.yml` modèle, et maintenance de la machine (dépôts git, outils d'IA, micrologiciel, nettoyage, AcmeFrag, Flatpak, contrôle DNS). On les active par un lien dans `services/`, et on les règle dans `local.conf` selon une convention unique : `<NOM>_PROJET`, `<NOM>_DONNEES`, `<NOM>_URL`, `<NOM>_CANAL`.

Un service maison est un script `services/<nom>/<nom>.sh`, exécutable, qui source `lib/service.sh` (ou `lib/common.sh`). Le plus simple : partir de [`bibliotheque/_modele`](bibliotheque/_modele/). Briques disponibles : `docker_standard`, `point_attention "message" "commande" "pourquoi" "attendu"`, `run_etape "libellé" <délai> cmd...`, `ignorer_etape`, `noter_bilan "libellé" "info"` (une ligne `INFO` dans le bilan, sans compter comme une étape), `log`/`ok`/`warn`/`err`, `enregistrer_version`, `creer_sauvegarde`, `espace_reel <chemins...>` (Kio ; un inode à plusieurs noms — liens physiques — compte une fois : tout calcul d'espace passe par elle), `meme_fs <chemin1> <chemin2>`.

Pour imposer un ordre : `ln -s ../services/a/a.sh ordre.d/10-a.sh` (les services liés passent d'abord, dans l'ordre des préfixes).

## 🌍 Langues

Les textes affichés viennent de catalogues `locale/<langue>.sh` : `fr.sh` (référence) et `en.sh`. La langue suit `ACMECHANIC_LANGUE`, sinon celle du système (`LANG`), et l'anglais s'il n'existe pas de catalogue. **Thèmes** : `acmechanic --themes` montre un aperçu de chacun, `ACMECHANIC_THEME=<thème>` dans `local.conf` l'active, `ACMECHANIC_THEME=hasard` en tire un au sort à chaque passage (`ACMECHANIC_LANGUE=hasard` fait de même pour la langue). Chaque thème existe en français et en anglais et ne remplace que les textes « fun » (statuts, onomatopées, fin) :

| Thème | Univers | Exemple de fin (VF) |
|---|---|---|
| `acme` *(défaut)* | dessin animé | Rideau ! Tout est en ordre. |
| `starwars` | Star Wars — Z-6PO parle, R2-D2 bipe | Je suis Z-6PO, relations humains-cyborgs. Tout est en ordre. |
| `godzilla` | Godzilla, le Roi des Monstres | Le Roi des Monstres retourne à l'océan. Tokyo est sauvée. |
| `matrix` | Matrix | Bienvenue dans le monde réel. Tout est en ordre. |
| `terminator` | Terminator — T-800, Skynet | Hasta la vista, baby. Mission accomplie. |
| `delorean` | Retour vers le futur | Des routes ? Là où on va, on n'a pas besoin de routes. |
| `enterprise` | Star Trek — USS Enterprise | Longue vie et prospérité. Tous les systèmes sont opérationnels. |

Chaque thème a aussi ses couleurs (cadres, barre, pastille titre) et une icône de la police Nerd Font. Les thèmes sont des hommages de fans : les noms, répliques et marques citées appartiennent à leurs ayants droit (Lucasfilm / Disney, Toho, Warner Bros., Universal / Amblin, Paramount / CBS Studios…) ; courtes citations, sans affiliation ni approbation. Nouveau thème : un dossier `locale/themes/<nom>/` avec `fr.sh` et `en.sh` (voir un thème existant) ; `make test` vérifie les clés.

**Ajouter une langue** : copier `locale/en.sh` en `locale/<code>.sh`, traduire, `make test` vérifie qu'aucune clé ne manque. Les messages du journal restent en français pour l'instant (voir la [feuille de route](ROADMAP.md)).

## ⚙️ Configuration

Ne modifiez pas `config.sh` : surchargez ses variables dans **`local.conf`** (ignoré par git) ou `/etc/acmechanic.conf`.

| Variable | Défaut | Rôle |
|---|---|---|
| `ACMECHANIC_CONF_SYSTEME` | `/etc/acmechanic.conf` | Fichier de réglages système ; variable d'environnement seulement (il est lu avant `local.conf`) |
| `SERVICES_DIR` | `<acmechanic>/services` | Dossier scanné (`<nom>/<nom>.sh`) |
| `SERVICES_EXTRA_DIRS` | `()` | Dossiers scannés en plus |
| `ORDRE_DIR` | `<acmechanic>/ordre.d` | Liens `NN-<nom>.sh` imposant l'ordre |
| `EXCLUS` | `(acmechanic restore)` | Scripts jamais lancés comme services |
| `DELAI_SERVICE` | `3300` | Délai max d'un service (s) ; transmis à chaque service (un script maison connaît ainsi son budget) |
| `DELAI_SYSTEME` | `1800` | Délai max de l'upgrade système (s) |
| `DELAI_VERROU_PARTAGE` | `120` | Attente max (s) d'un pull ou d'un `up` derrière un `docker image prune` en cours (s'ajoute au délai de ces étapes, donc au budget `DELAI_SERVICE`) |
| `DELAI_VERROU_EXCLUSIF` | `DELAI_PULL` (1200) | Attente max (s) du prune de `nettoyage` derrière les pulls en cours ; au-delà, il est reporté |
| `VERROU_DIR` | `/tmp` | Dossier des fichiers de verrou, à créer vous-même (quand un fichier de verrou ne peut pas être ouvert ou créé, dossier absent par exemple : l'orchestrateur et les services qui sourcent `lib/service.sh` s'arrêtent aussitôt, avec une erreur ; dans les autres scripts, `restore.sh` compris, les pulls échouent et un redémarrage part sans verrou) : un fichier par script qui appelle `prendre_verrou` (l'orchestrateur, et tout service qui source `lib/service.sh`), et celui des images Docker, `maintenance-docker-prune.lock`. Tous les scripts doivent voir **la même valeur**, sinon ce verrou ne protège plus les pulls : un service maison qui ne source que `lib/common.sh` ne lit pas `local.conf` et doit la recevoir autrement (son propre fichier de réglages, ou `export VERROU_DIR=…` dans `local.conf`, que reçoivent les services lancés par l'orchestrateur). Si `/tmp` est purgé de ses vieux fichiers par un outil qui ignore les verrous (tmpreaper, tâche cron ; un systemd-tmpfiles récent épargne un fichier verrouillé), un fichier de verrou peut disparaître pendant un passage : préférer alors un dossier persistant. Un prune lancé à la main prend le même verrou : `flock -x <VERROU_DIR>/maintenance-docker-prune.lock docker image prune -f` |
| `BACKUP_ROOT` | `~/backups` | Racine des sauvegardes |
| `BACKUP_GARDER` | `5` | Archives conservées par service |
| `LIMITE_CPU` / `LIMITE_RAM_SOUPLE` / `LIMITE_RAM_DURE` | `200%` / `1G` / `2G` | Bornes du cgroup de chaque service |
| `CROSS_SEED_CONFIG` | `<CROSS_SEED_DONNEES>/config/config.js` | `cross-seed` et `nettoyage` : le `config.js` de cross-seed, lu sur l'hôte (`linkDirs`, `dataDirs`, `torrentClients`) |
| `DELAI_CLIENT_TORRENT` | `300` | Attente max (s) du verrou du client torrent (`client-torrent.lock` dans `VERROU_DIR`) : un script qui arrête le client pour sa maintenance le tient en exclusif (`qbit_verrou exclusif` … `qbit_liberer`, `lib/xseed.sh`) ; `cross-seed` et `nettoyage` le prennent partagé le temps de leurs appels à l'API. Non obtenu : contrôles qui dépendent du client sautés, avec la raison. Compté dans le budget `DELAI_SERVICE` |
| `CROSS_SEED_QBIT_URL` | celle de `config.js` | API qBittorrent vue de l'hôte, identifiants compris (`http://utilisateur:motdepasse@127.0.0.1:8080`) ; vide = l'entrée `qbittorrent:` de `torrentClients` |
| `LIENS_CONFIG` | `~/.config/liens/liens.toml` | `liens` et `nettoyage` : configuration unique des liens physiques (un `.liens` par système de fichiers ; `python3` ≥ 3.11) ; voir [la bibliothèque](bibliotheque/README.md) |
| `LIENS_RELEASES_CONTENEUR` / `LIENS_RELEASES_SCRIPT` / `LIENS_RELEASES_OUTIL` / `LIENS_RELEASES_UTILISATEUR` / `LIENS_RELEASES_MONTAGES` / `LIENS_DELAI` | vide (contrôle désactivé) / vide / `releases` / vide / vide / `60` | `liens` : contrôle générique des dossiers de release (lecture seule) : conteneur, script python envoyé sur l'entrée standard de `docker exec -i` (une ligne par dossier, vu du conteneur), clé de `[outils]` attendue, compte du `docker exec` (`-u`, omis si vide), montages `chemin-conteneur=chemin-hôte` en plus de `docker inspect`, délai en secondes |
| `LIENS_PROPRIETAIRE_INTERDIT` / `LIENS_ACL` | `root` / `oui` | `liens` : compte qui ne doit posséder aucun dossier de liens ; contrôle des ACL par défaut (`non` = ignoré) |
| `CROSS_SEED_LIENS` | `oui` | `cross-seed` : contrôle des liens physiques au démarrage (`non` = ignoré) |
| `NETTOYAGE_XSEED` | `oui` | `nettoyage` : proposition (jamais automatique) de retrait des liens cross-seed orphelins (`non` = ignoré) |
| `CLAUDE_REPRISE_ATTENTE` | `30` | `outils-ia` : attente (s) avant le second et dernier essai d'un `claude update` en échec (registre npm parfois injoignable) |
| `DNS_WG_INTERFACES` | `()` | `dns` : interfaces WireGuard à surveiller (présente, handshake récent, lu par `sudo -n wg show <interface> latest-handshakes`) ; rien n'est contrôlé si tout est vide |
| `DNS_HANDSHAKE_MAX` | `300` | `dns` : âge maximal (s) du dernier handshake ; plusieurs pairs : le plus récent compte. Sans trafic ni `PersistentKeepalive` côté WireGuard, un tunnel inactif garde un vieux handshake : prévoir l'un ou l'autre, sinon faux échec. Sudoers (exemple générique, chemin donné par `command -v wg`) : `utilisateur ALL=(root) NOPASSWD: /usr/bin/wg show wg0 latest-handshakes`, une ligne par interface, sans élargir |
| `DNS_RESOLVEURS` | `()` | `dns` : résolveurs qui doivent répondre : `adresse[:port]` (IPv4 ou nom d'hôte, port 53 par défaut) ou IPv6, nue (`2001:db8::53`, port 53) ou entre crochets (`[2001:db8::53]:5335`, port facultatif ; avec un port, les crochets sont obligatoires : sans eux, `:5335` est lu comme un groupe de l'adresse) ; sans zone `%` ni IPv4 embarquée ; la question reste de type A |
| `DNS_DOMAINE_REFERENCE` | `example.com` | `dns` : domaine que chaque résolveur doit résoudre |
| `DNS_BLOCAGE_DOMAINES` | `()` | `dns` : domaines qui ne doivent pas résoudre en `127.0.0.1` (détection de blocage) |
| `DNS_BLOCAGE_RESOLVEUR` | premier de `DNS_RESOLVEURS` | `dns` : résolveur interrogé pour ces domaines (mêmes formes que `DNS_RESOLVEURS`, IPv6 comprise) |
| `DNS_DELAI` | `3` | `dns` : délai (s) par sonde, de 1 à 60 |
| `FLATPAK_SAUVEGARDES` | `()` | `nom:identifiant.flatpak` à sauvegarder |
| `FLATPAK_PAUSE` | vide | `flatpak` : tableau associatif (`declare -gA`) identifiant → minuteries systemd `--user` (`.timer`, séparées par des espaces ; une autre unité est ignorée) à suspendre pendant que l'application est fermée ; le service attend aussi la fin du passage en cours de leur unité. Une minuterie déjà arrêtée est laissée telle quelle, une minuterie inconnue ignorée ; un état illisible (bus utilisateur injoignable) reporte la mise à jour. Filet : `reprise-<minuterie>` la relance seule si le service meurt sans rien rendre |
| `FLATPAK_PAUSE_DELAI` | `900` | `flatpak` : entier ; attente max (s) des unités de `FLATPAK_PAUSE` et du verrou du client torrent avant de fermer l'application ; au-delà, mise à jour reportée au passage suivant (point d'attention) |
| `FLATPAK_CLIENT_TORRENT` | vide | `flatpak` : identifiant du client torrent ; pendant qu'il est fermé, le service tient le verrou du client torrent en exclusif ; `cross-seed` et `nettoyage` l'attendent au plus `DELAI_CLIENT_TORRENT` s |
| `FLATPAK_LANCEUR` | `flatpak run <identifiant>` | `flatpak` : tableau associatif identifiant → chemin d'un exécutable de relance, sans argument (un script qui prépare l'environnement, par exemple). Relance par `systemd-run --user` (sortie : `journalctl --user -u relance-<nom>-…`), réussie si l'application tourne encore 20 s après son démarrage (`flatpak ps`) ; un second essai, puis échec et action proposée. L'application hérite de l'environnement du gestionnaire `--user` : la session graphique doit l'y importer (`dbus-update-activation-environment --systemd --all` au démarrage du compositeur), sinon la relance échoue (visible au bilan). Une application installée pour le système est relancée juste après la mise à jour système |
| `SERVICES_CONNUS` + `config_service()` | vides | Services restaurables par `restore.sh` |

**Priorité** : `local.conf` > `/etc/acmechanic.conf` > variables d'environnement > défauts.

## 🏗️ Architecture

```
acmechanic/
├── acmechanic.sh          # orchestrateur : découverte, parallèle, tableau, système
├── restore.sh             # restauration interactive
├── config.sh              # défauts (+ local.conf)
├── local.conf.example
├── lib/
│   ├── common.sh          # journal, verrous, étapes, bridage, registre, gate Docker
│   ├── backup.sh          # archives + manifeste SHA-256 + rotation
│   ├── service.sh         # socle des services (docker_standard...)
│   ├── xseed.sh           # liens physiques de cross-seed, API qBittorrent, verrou du client
│   ├── liens.sh           # liens.toml : dossiers de liens, protection du ménage, contrôle
│   └── i18n.sh            # langues (t, tv)
├── locale/                # catalogues fr.sh (référence), en.sh, themes/
│   └── tableau.sh         # affichage fixe (cases, icônes, couleurs)
├── services/              # VOS services (ignorés par git)
├── ordre.d/               # liens d'ordre (ignorés par git)
├── bibliotheque/          # services prêts à l'emploi + _modele
├── ROADMAP.md
└── tests/run_tests.sh
```

```bash
make lint    # shellcheck
make test    # tests unitaires (sans root, sans Docker, sans réseau)
make check   # les deux
```

## 🐛 Dépannage

| Symptôme | Piste |
|---|---|
| Icônes en carrés ou `?` | Installer une Nerd Font dans le terminal, ou `ACMECHANIC_ICONES=non` |
| Pas de tableau | Sortie non-terminal, fenêtre trop petite, ou `ACMECHANIC_TABLEAU=non` |
| « sudo demande un mot de passe » | `sudo -v` avant de lancer : les étapes système sont sinon ignorées |
| Un service n'apparaît pas | `acmechanic --liste` : nom du script = nom du dossier ? exécutable ? source `lib/service.sh` ou `lib/common.sh` ? |
| « docker-compose.yml introuvable » | Régler `<NOM>_PROJET` dans `local.conf`, ou partir du modèle `bibliotheque/<nom>/docker-compose.yml` |
| « Une autre exécution … est déjà en cours » | Une exécution tourne encore (`/tmp/maintenance-<nom>.lock`) |
| Détail d'un service | `~/logs/acmechanic/services/<nom>.sortie` |

## 🗺️ Feuille de route

Voir [ROADMAP.md](ROADMAP.md) — prochaine étape, la **1.5** : Fedora, Arch, openSUSE, Alpine.

## 📜 Licence

GPL-3.0-or-later — voir [LICENSE](LICENSE).
Copyright (C) 2026 Jean-Philippe Reculeau

## 👤 Auteur

**Jean-Philippe Reculeau** — [@jpreculeau](https://github.com/jpreculeau)

## 📚 Ressources

- [AcmeFrag](https://github.com/jpreculeau/AcmeFrag) — le défragmenteur de la même famille ACME
- [Docker Compose healthcheck](https://docs.docker.com/reference/compose-file/services/#healthcheck)
- [systemd-run --scope](https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html)
- [Nala](https://gitlab.com/volian/nala) · [Nerd Fonts](https://www.nerdfonts.com/)
