#!/usr/bin/env bash
# Tests unitaires Acmechanic — sans root, sans Docker, sans reseau.
# Usage : tests/run_tests.sh
set -uo pipefail

PASS=0 FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Les tests tournent sur une copie du depot, sans les reglages ni les
# services de la machine (local.conf, services/, ordre.d/) : ceux d'un
# clone en service primeraient sur l'environnement des tests (local.conf
# l'emporte sur l'environnement), et ses services seraient a portee.
SOURCE="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$TMP/acmechanic"
mkdir -p "$ROOT"
tar -C "$SOURCE" --exclude=./.git --exclude=./local.conf --exclude=./ordre.d \
	--exclude='./services/*' -cf - . | tar -xf - -C "$ROOT" ||
	{ echo "Copie du depot impossible dans $ROOT : tests arretes." >&2; exit 1; }
ETAT_DEPOT="$(git -C "$SOURCE" status --porcelain 2>/dev/null)"

check() {  # check "description" commande...
	local desc="$1"; shift
	if "$@"; then PASS=$((PASS + 1)); printf '  ok   %s\n' "$desc"
	else FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$desc"; fi
}
not() { ! "$@"; }
eq() { [[ "$1" == "$2" ]] || { printf '       attendu [%s] obtenu [%s]\n' "$2" "$1"; return 1; }; }

export LC_ALL=C.UTF-8 NO_COLOR=1 ACMECHANIC_TABLEAU=non LIMITES_RESSOURCES=non
export LOG_DIR="$TMP/logs" BACKUP_ROOT="$TMP/backups" CACHE_REGISTRE_DIR="$TMP/cache" VERROU_DIR="$TMP"
export ACMECHANIC_HOME="$ROOT"
# Jamais le /etc/acmechanic.conf de la machine : un SERVICES_EXTRA_DIRS
# y ferait decouvrir de vrais services par les passages des tests.
export ACMECHANIC_CONF_SYSTEME="$TMP/aucun-conf-systeme"
# Jamais le liens.toml de la machine : les tests posent le leur (LIENS_CONFIG).
export LIENS_CONFIG="$TMP/aucun-liens.toml"

echo "isolement"
check "copie du depot : ni local.conf, ni services, ni ordre.d" \
	eq "$(find "$ROOT/services" -mindepth 1 | wc -l)/$(test -e "$ROOT/local.conf" && echo oui)$(test -e "$ROOT/ordre.d" && echo oui)" "0/"
check "copie du depot : le code y est" test -x "$ROOT/acmechanic.sh"

echo "syntaxe"
for f in "$ROOT"/acmechanic.sh "$ROOT"/restore.sh "$ROOT"/config.sh "$ROOT"/lib/*.sh \
	"$ROOT"/bibliotheque/*/*.sh; do
	check "bash -n ${f#"$ROOT"/}" bash -n "$f"
done

echo "options"
check "--version" eq "$("$ROOT/acmechanic.sh" --version)" "acmechanic 1.1.0"
check "--aide mentionne --liste" grep -q -- '--liste' <("$ROOT/acmechanic.sh" --aide)
check "option inconnue => code 1" not bash -c '"$1" --nimportequoi >/dev/null 2>&1' _ "$ROOT/acmechanic.sh"

echo "decouverte des services"
S="$TMP/services"
mkdir -p "$S/alpha" "$S/beta" "$S/gamma"
printf '#!/bin/bash\nsource "${ACMECHANIC_HOME}/lib/common.sh"\n' >"$S/alpha/alpha.sh"
printf '#!/bin/bash\necho outil\n' >"$S/beta/beta.sh"
printf '#!/bin/bash\nsource "${ACMECHANIC_HOME}/lib/common.sh"\n' >"$S/gamma/autre.sh"
chmod +x "$S"/*/*.sh
liste="$(SERVICES_DIR="$S" ORDRE_DIR="$TMP/ordre" "$ROOT/acmechanic.sh" --liste 2>&1)"
check "service qui source lib/common.sh detecte" grep -qE 'alpha +detecte automatiquement' <<<"$liste"
check "script sans lib/common.sh ecarte" grep -qE '^ +beta +' <<<"$liste"
check "script mal nomme ignore" not grep -q 'autre' <<<"$liste"
mkdir -p "$TMP/ordre"
ln -s "$S/alpha/alpha.sh" "$TMP/ordre/10-alpha.sh"
liste="$(SERVICES_DIR="$S" ORDRE_DIR="$TMP/ordre" "$ROOT/acmechanic.sh" --liste 2>&1)"
check "lien numerote : ordre impose" grep -qE 'alpha +ordre impose' <<<"$liste"
ln -s "$ROOT/bibliotheque/syncthing" "$S/syncthing"
liste="$(SERVICES_DIR="$S" ORDRE_DIR="$TMP/vide" "$ROOT/acmechanic.sh" --liste 2>&1)"
check "service de la bibliotheque lie (symlink) detecte" grep -qE 'syncthing +detecte automatiquement' <<<"$liste"
# Service de la bibliotheque lie ET place dans l'ordre (lien vers le lien) :
# compte une seule fois, a sa place dans l'ordre.
mkdir -p "$TMP/ordre-lien"
ln -s "$S/syncthing/syncthing.sh" "$TMP/ordre-lien/20-syncthing.sh"
liste="$(SERVICES_DIR="$S" ORDRE_DIR="$TMP/ordre-lien" "$ROOT/acmechanic.sh" --liste 2>&1)"
check "service de la bibliotheque lie et ordonne : une seule fois" \
	eq "$(grep -cE '^ +syncthing +' <<<"$liste")/$(grep -cE 'syncthing +ordre impose' <<<"$liste")" "1/1"
ln -sfn "$ROOT/bibliotheque/syncthing/syncthing.sh" "$TMP/ordre-lien/20-syncthing.sh"
liste="$(SERVICES_DIR="$S" ORDRE_DIR="$TMP/ordre-lien" "$ROOT/acmechanic.sh" --liste 2>&1)"
check "service lie, ordonne par un lien vers la bibliotheque : une seule fois" \
	eq "$(grep -cE '^ +syncthing +' <<<"$liste")/$(grep -cE 'syncthing +ordre impose' <<<"$liste")" "1/1"
# Un meme script atteint par deux dossiers de SERVICES_EXTRA_DIRS : une fois.
mkdir -p "$TMP/x1" "$TMP/x2"
ln -s "$S/alpha" "$TMP/x1/alpha"; ln -s "$S/alpha" "$TMP/x2/alpha"
printf 'SERVICES_EXTRA_DIRS=("%s" "%s")\n' "$TMP/x1" "$TMP/x2" >"$TMP/conf-extra"
liste="$(ACMECHANIC_CONF_SYSTEME="$TMP/conf-extra" SERVICES_DIR="$TMP/vide" ORDRE_DIR="$TMP/vide" \
	"$ROOT/acmechanic.sh" --liste 2>&1)"
check "script atteint par deux dossiers de decouverte : une seule fois" \
	eq "$(grep -cE '^ +alpha +detecte automatiquement' <<<"$liste")" 1
# --liste n'a aucun effet : rien n'est ecrit au journal d'Acmechanic.
: >"$LOG_DIR/acmechanic.log"
SERVICES_DIR="$S" ORDRE_DIR="$TMP/vide" "$ROOT/acmechanic.sh" --liste >/dev/null 2>&1
check "--liste : rien ecrit au journal" not test -s "$LOG_DIR/acmechanic.log"

echo "bibliotheque (lib/service.sh)"
out="$(bash -c '
	SERVICE_NAME=test-service
	source "$ACMECHANIC_HOME/lib/service.sh"
	maintenir_service_docker() { echo "$*"; }   # bouchon : pas de Docker
	DOCKER_PROJET=/p
	docker_standard beszel-agent editeur/agent:latest http://u /d a b
	echo "$BESZEL_AGENT_TAG"
	docker_standard app editeur/app:latest "" /d
' 2>/dev/null)"
check "docker_standard : arguments transmis" eq "$(sed -n 1p <<<"$out")" "/p beszel-agent http://u editeur/agent:latest oui /d a b"
check "docker_standard : tag exporte en <CONTENEUR>_TAG" eq "$(sed -n 2p <<<"$out")" "latest"
check "docker_standard : sans elements, pas de sauvegarde" eq "$(sed -n 3p <<<"$out")" "/p app  editeur/app:latest non /d"
for d in "$ROOT"/bibliotheque/*/; do
	n="$(basename "$d")"
	check "bibliotheque/$n : script nomme comme son dossier" test -x "$d/$n.sh"
	check "bibliotheque/$n : source lib/service.sh" grep -q 'lib/service.sh' "$d/$n.sh"
done

echo "sauvegardes : archive privee (0600), avec et sans TAR_CMD"
BK="$TMP/bk"; mkdir -p "$BK/src/conf"; echo secret >"$BK/src/conf/f"
for tc in "" "nice tar"; do
	rm -rf "$TMP/backups/bk"
	out="$(BACKUP_ROOT="$TMP/backups" TAR_CMD="$tc" bash -c 'source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/backup.sh"
		umask 022; creer_sauvegarde bk "$1" conf >/dev/null 2>&1; echo "rc=$?"' _ "$BK/src")"
	a="$(find "$TMP/backups/bk" -name 'bk_*.tar.gz' 2>/dev/null | head -1)"
	check "sauvegarde [TAR_CMD=${tc:-defaut}] : succes" eq "$out" "rc=0"
	check "sauvegarde [TAR_CMD=${tc:-defaut}] : archive en 0600 meme sous umask 022" eq "$(stat -c %a "$a" 2>/dev/null)" "600"
	check "sauvegarde [TAR_CMD=${tc:-defaut}] : archive lisible, conf/f dedans" grep -qx 'conf/f' <(tar tzf "$a")
done
rm -rf "$TMP/backups/bk"
out="$(BACKUP_ROOT="$TMP/backups" TAR_CMD=false bash -c 'source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/backup.sh"
	creer_sauvegarde bk "$1" conf >/dev/null 2>&1; echo "rc=$?"' _ "$BK/src")"
check "sauvegarde : echec de tar remonte malgre la redirection, archive retiree" \
	eq "$out/$(find "$TMP/backups/bk" -name '*.tar.gz' 2>/dev/null | wc -l)" "rc=1/0"

echo "adguardhome (bouchons docker, sudo, curl : ni vrai Docker ni reseau)"
A="$TMP/ag"; mkdir -p "$A/bin" "$A/proj/conf"
: >"$A/proj/docker-compose.yml"; echo "dns: {}" >"$A/proj/conf/AdGuardHome.yaml"
cat >"$A/bin/docker" <<'STUB'
#!/bin/bash
echo "docker[TAG=${ADGUARDHOME_TAG:-}] $*" >>"$AG_LOG"
case "$1" in
ps) [ "${AG_ACTIF:-0}" = 1 ] && echo adguardhome ;;
inspect) case "$*" in
	*State.Health.Status*) echo "${AG_SANTE:-healthy}" ;;
	*State.Running*) echo true ;;
	*Config.Image*) echo "adguard/adguardhome:latest|sha256:ancien" ;;
	*) echo sha256:ancien ;;
	esac ;;
image) [ "$2" = inspect ] && case "${AG_IMAGE_LOCALE:-0}" in
	1) case "$*" in *RepoDigests*) echo "adguard/adguardhome@sha256:neuf" ;; *) echo sha256:neuf ;; esac ;;
	2) case "$*" in *RepoDigests*) echo "adguard/adguardhome@sha256:ancien" ;; *) echo sha256:ancien ;; esac ;;
	*) exit 1 ;;
	esac ;;
esac
exit 0
STUB
printf '#!/bin/bash\necho "sudo $*" >>"$AG_LOG"\n[ "${AG_SUDO_KO:-0}" = 1 ] && exit 1\n[ "$1" = -n ] && shift\n[ "$1" = true ] && exit 0\nexec "$@"\n' >"$A/bin/sudo"
printf '#!/bin/bash\necho "curl $*" >>"$AG_LOG"\ncase "$*" in *http_code*) echo "${AG_HTTP:-302}" ;; *) exit 22 ;; esac\n' >"$A/bin/curl"
chmod +x "$A/bin/docker" "$A/bin/sudo" "$A/bin/curl"
lancer_ag() {  # lancer_ag [VAR=valeur...] : un passage du service, journal des appels dans $A/log
	: >"$A/log"; rm -rf "$BACKUP_ROOT/adguardhome"
	env PATH="$A/bin:$PATH" AG_LOG="$A/log" ADGUARDHOME_PROJET="$A/proj" "$@" \
		"$ROOT/bibliotheque/adguardhome/adguardhome.sh" >/dev/null 2>&1
}
# Mise a jour normale : image tiree, conteneur actif sur l'ancienne.
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1; rc=$?
check "adguardhome : mise a jour sans echec" eq "$rc" "0"
check "adguardhome : arret, sauvegarde par sudo tar, puis redemarrage dans cet ordre" \
	eq "$(grep -oE ' down adguardhome$|^sudo -n tar|up -d --remove-orphans adguardhome$' "$A/log" | tr '\n' ' ' | xargs)" \
	"down adguardhome sudo -n tar up -d --remove-orphans adguardhome"
check "adguardhome : l'archive contient conf/ avec son fichier" \
	grep -qx 'conf/AdGuardHome.yaml' <(tar tzf "$BACKUP_ROOT"/adguardhome/adguardhome_*.tar.gz)
check "adguardhome : tag latest transmis au compose" grep -q 'docker\[TAG=latest\] compose .* up ' "$A/log"
check "adguardhome : sonde HTTP par defaut sur le port 3000" grep -q 'curl .*http://127.0.0.1:3000/$' "$A/log"
check "adguardhome : redirection 302 de l'interface = sain" \
	grep -q 'code HTTP 302' "$LOG_DIR/adguardhome.log"
# Garde DNS : image cible absente en local apres le pull, conteneur actif.
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=0; rc=$?
check "adguardhome : image cible absente, conteneur actif jamais arrete" \
	not grep -qE ' (down|up) |sudo -n tar' "$A/log"
check "adguardhome : image cible absente, le pull a ete tente" grep -qE ' pull adguardhome$' "$A/log"
check "adguardhome : image cible absente, echec signale (code 1)" eq "$rc" "1"
# sudo sans mot de passe indisponible : rien n'est touche, echec propre.
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1 AG_SUDO_KO=1; rc=$?
check "adguardhome : sudo refuse, arret net (code 1)" eq "$rc" "1"
check "adguardhome : sudo refuse, ni pull ni arret ni sauvegarde" not grep -qE 'compose|tar' "$A/log"
check "adguardhome : sudo refuse, raison au journal" grep -q 'sudo demande un mot de passe' "$LOG_DIR/adguardhome.log"
# ADGUARDHOME_SUDO=non : tar direct, sudo jamais appele.
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1 ADGUARDHOME_SUDO=non; rc=$?
check "adguardhome : ADGUARDHOME_SUDO=non, sauvegarde sans sudo" eq "$rc/$(grep -c sudo "$A/log")" "0/0"
# Reglages : canal et URL.
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1 ADGUARDHOME_CANAL=edge ADGUARDHOME_URL=http://192.0.2.10:8080/
check "adguardhome : ADGUARDHOME_CANAL pilote le tag du compose" grep -q 'docker\[TAG=edge\] compose .* up ' "$A/log"
check "adguardhome : ADGUARDHOME_URL pilote la sonde" grep -q 'curl .*http://192.0.2.10:8080/$' "$A/log"
# Modele de compose et documentation.
C="$ROOT/bibliotheque/adguardhome/docker-compose.yml"
check "adguardhome : compose, image pilotee par ADGUARDHOME_TAG" grep -qx '    image: adguard/adguardhome:${ADGUARDHOME_TAG:-latest}' "$C"
check "adguardhome : compose, container_name et reseau hote" \
	eq "$(grep -cxE '    container_name: adguardhome|    network_mode: host' "$C")" "2"
check "adguardhome : compose, healthcheck avec start_interval" grep -q 'start_interval: 5s' "$C"
check "adguardhome : compose, sonde DNS (nslookup), pas de port web fige" \
	eq "$(grep -v '^#' "$C" | grep -c 'nslookup')/$(grep -v '^#' "$C" | grep -cE 'wget|:3000|:80/')" "1/0"
# Conteneur unhealthy sur la bonne image : la gate le recree (coupure DNS) ;
# sain, il reste intact.
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=2 AG_SANTE=unhealthy
check "adguardhome : conteneur unhealthy, recreation (d'ou une sonde independante du port web)" grep -qE ' down adguardhome$' "$A/log"
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=2 AG_SANTE=healthy
check "adguardhome : conteneur sain sur la bonne image, ni arret ni recreation" not grep -qE ' (down|up) ' "$A/log"
# ADGUARDHOME_SUDO : seulement oui ou non.
for v in peut-etre OUI "oui non"; do
	lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1 "ADGUARDHOME_SUDO=$v"; rc=$?
	check "adguardhome : ADGUARDHOME_SUDO invalide [$v] refuse avant toute action" \
		eq "$rc/$(grep -cE 'compose|tar' "$A/log")" "1/0"
done
# ADGUARDHOME_ELEMENTS : sauvegarde de work/ en plus, valeurs validees.
mkdir -p "$A/proj/work"; echo stats >"$A/proj/work/stats.db"
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1 "ADGUARDHOME_ELEMENTS=conf work"
check "adguardhome : ADGUARDHOME_ELEMENTS ajoute work/ a l'archive" \
	eq "$(tar tzf "$BACKUP_ROOT"/adguardhome/adguardhome_*.tar.gz | grep -cE '^(conf/AdGuardHome.yaml|work/stats.db)$')" "2"
lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1
check "adguardhome : par defaut, seul conf/ est sauvegarde" \
	eq "$(tar tzf "$BACKUP_ROOT"/adguardhome/adguardhome_*.tar.gz | grep -c '^work')" "0"
for v in '../etc' '/etc' 'conf;id' '.' 'conf ..'; do
	lancer_ag AG_ACTIF=1 AG_IMAGE_LOCALE=1 "ADGUARDHOME_ELEMENTS=$v"; rc=$?
	check "adguardhome : ADGUARDHOME_ELEMENTS invalide [$v] refuse avant toute action" \
		eq "$rc/$(grep -cE 'compose|tar' "$A/log")" "1/0"
done
check "adguardhome : icone du cadre" grep -q '\[adguardhome\]=' "$ROOT/lib/tableau.sh"
for v in ADGUARDHOME_PROJET ADGUARDHOME_DONNEES ADGUARDHOME_URL ADGUARDHOME_CANAL ADGUARDHOME_SUDO; do
	check "adguardhome : $v dans local.conf.example" grep -q "$v" "$ROOT/local.conf.example"
done
check "adguardhome : ligne du tableau des services du README" grep -q '^| \[`adguardhome`\](adguardhome/) |' "$ROOT/bibliotheque/README.md"
check "adguardhome : reglage specifique ADGUARDHOME_SUDO dans le README" grep -q 'ADGUARDHOME_SUDO' "$ROOT/bibliotheque/README.md"

echo "mises a jour git (auto-mise a jour, depots-git)"
# Copie du dossier de travail dans un depot jetable + un amont nu.
G="$TMP/git"; mkdir -p "$G"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
nouveau_depot() {  # nouveau_depot <nom> [source] : clone <nom> + amont <nom>.git
	local n="$1" src="${2:-}"
	mkdir -p "$G/$n.src"
	if [ -n "$src" ]; then (cd "$src" && tar cf - --exclude=.git . ) | tar xf - -C "$G/$n.src"
	else echo v1 >"$G/$n.src/f"; fi
	git -C "$G/$n.src" init -q -b main && git -C "$G/$n.src" add -A && git -C "$G/$n.src" commit -qm v1
	git clone -q --bare "$G/$n.src" "$G/$n.git" && git clone -q "$G/$n.git" "$G/$n"
	git -C "$G/$n.src" remote add origin "$G/$n.git"
}
publier() {  # publier <nom> : un commit de plus dans l'amont
	echo "$RANDOM" >>"$G/$1.src/f" && git -C "$G/$1.src" add -A &&
		git -C "$G/$1.src" commit -qm suite && git -C "$G/$1.src" push -q origin main
}
nouveau_depot acm "$ROOT"; publier acm
mkdir -p "$TMP/vide"
( cd "$G/acm" && SERVICES_DIR="$TMP/vide" ORDRE_DIR="$TMP/vide" ./acmechanic.sh --services >/dev/null 2>&1 )
check "auto-mise a jour : avance rapide appliquee" eq "$(git -C "$G/acm" rev-parse HEAD)" "$(git -C "$G/acm.git" rev-parse HEAD)"
publier acm; echo local >>"$G/acm/README.md"
( cd "$G/acm" && SERVICES_DIR="$TMP/vide" ORDRE_DIR="$TMP/vide" ./acmechanic.sh --services >/dev/null 2>&1 )
check "auto-mise a jour : modifications locales preservees" not test "$(git -C "$G/acm" rev-parse HEAD)" = "$(git -C "$G/acm.git" rev-parse HEAD)"
git -C "$G/acm" checkout -q README.md
nouveau_depot outil; publier outil
nouveau_depot sale; publier sale; echo local >>"$G/sale/f"
printf 'DEPOTS_GIT=("%s" "%s" "%s")\nCHEZMOI_VERIFIER=non\n' "$G/outil" "$G/sale" "$G/acm" >"$G/acm/local.conf"
env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1; rc=$?
out="$(cat "$LOG_DIR/depots-git.log")"
check "depots-git : code 0" eq "$rc" "0"
check "depots-git : depot propre mis a jour" eq "$(git -C "$G/outil" rev-parse HEAD)" "$(git -C "$G/outil.git" rev-parse HEAD)"
check "depots-git : depot modifie laisse intact" grep -q 'sale : 1 commit(s) disponible(s), non appliques' <<<"$out"
check "depots-git : Acmechanic laisse a l'auto-mise a jour" grep -q 'se met a jour lui-meme' <<<"$out"
# Unite systemd en cours (oneshot : etat « activating », is-active rend 3) :
# avance rapide reportee, cle ecrite avec « / » final ; etat illisible :
# reportee ; unites inactives ou en echec : appliquee ; deux cles pour un
# meme depot : unites reunies ; cle sans depot, unite inconnue, timer :
# signales ; tableau non associatif : arret, rien n'avance.
nouveau_depot occupe; publier occupe
nouveau_depot muet; publier muet
publier outil
mkdir -p "$G/bin"
cat >"$G/bin/systemctl" <<'EOF'
#!/bin/sh
if [ "$1 $2 $3 $4 $5 $6" = "--user show -p LoadState --value --" ]; then
	case "$7" in inconnue.service) echo not-found ;; *) echo loaded ;; esac
	exit 0
fi
[ "$1 $2 $3" = "--user is-active --" ] || exit 1
case "$4" in
	occupe.service) echo activating ;;
	echec.service) echo failed ;;
	vide.service) ;;
	*) echo inactive ;;
esac
exit 3
EOF
chmod +x "$G/bin/systemctl"
{
	printf 'DEPOTS_GIT=("%s" "%s" "%s")\nCHEZMOI_VERIFIER=non\n' "$G/occupe" "$G/outil" "$G/muet"
	printf 'declare -A DEPOTS_GIT_UNITES=(["%s/"]="libre.service" ["%s"]="occupe.service" ["%s"]="libre.service echec.service inconnue.service" ["%s"]="vide.service" ["%s"]="x.timer")\n' \
		"$G/occupe" "$G/occupe" "$G/outil" "$G/muet" "$G/nulle/part"
} >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1; rc=$?
out="$(cat "$LOG_DIR/depots-git.log")"
check "depots-git : code 0 avec unites" eq "$rc" "0"
check "depots-git : unite en cours, avance rapide reportee" not test "$(git -C "$G/occupe" rev-parse HEAD)" = "$(git -C "$G/occupe.git" rev-parse HEAD)"
check "depots-git : report dit au journal" grep -q 'occupe -- ignore : avance rapide reportee : occupe.service en cours (activating), 1 commit(s) en attente' <<<"$out"
check "depots-git : etat illisible, avance rapide reportee" grep -q 'muet -- ignore : avance rapide reportee : vide.service : etat illisible (systemctl --user injoignable ?)' <<<"$out"
check "depots-git : unites inactives ou en echec, avance rapide appliquee" eq "$(git -C "$G/outil" rev-parse HEAD)" "$(git -C "$G/outil.git" rev-parse HEAD)"
check "depots-git : cle sans depot signalee" grep -q "DEPOTS_GIT_UNITES : $G/nulle/part ne correspond a aucun depot" <<<"$out"
check "depots-git : unite inconnue signalee" grep -q 'DEPOTS_GIT_UNITES : unite inconnue.service inconnue de systemd --user' <<<"$out"
check "depots-git : timer signale" grep -q 'DEPOTS_GIT_UNITES : x.timer est un timer, toujours actif' <<<"$out"
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\nDEPOTS_GIT_UNITES=(["%s"]="occupe.service")\n' "$G/occupe" "$G/occupe" >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1; rc=$?
check "depots-git : tableau non associatif, arret" eq "$rc" "1"
check "depots-git : tableau non associatif, dit au journal" grep -q 'DEPOTS_GIT_UNITES doit etre un tableau associatif' "$LOG_DIR/depots-git.log"
check "depots-git : tableau non associatif, rien n'avance" not test "$(git -C "$G/occupe" rev-parse HEAD)" = "$(git -C "$G/occupe.git" rev-parse HEAD)"
# DEPOTS_GIT_RELANCER : apres une avance rapide (cle avec « / » final), ses
# unites sont redemarrees (try-restart) sur le nouveau code, un echec compte
# et propose une action ; depot a jour, avance reportee ou merge en echec
# (historique diverge) : aucun redemarrage ; cle sans depot, unite inconnue
# (try-restart rend 5, comme le vrai) : signalees ; tableau non associatif :
# arret.
nouveau_depot web; publier web
nouveau_depot statique
nouveau_depot diverge; publier diverge; echo local >>"$G/diverge/f"; git -C "$G/diverge" commit -qam local
cat >"$G/bin/systemctl" <<'EOF'
#!/bin/sh
if [ "$1 $2 $3 $4 $5 $6" = "--user show -p LoadState --value --" ]; then
	case "$7" in inconnue.service) echo not-found ;; *) echo loaded ;; esac
	exit 0
fi
if [ "$1 $2 $3" = "--user try-restart --" ]; then
	echo "$4" >>"$RELANCES"
	[ "$4" = web.service ] && git -C "$WEB_DEPOT" rev-parse HEAD >"$RELANCES.head"
	case "$4" in rate.service) exit 1 ;; inconnue.service) exit 5 ;; esac
	exit 0
fi
[ "$1 $2 $3" = "--user is-active --" ] || exit 1
case "$4" in occupe.service) echo activating ;; *) echo inactive ;; esac
exit 3
EOF
{
	printf 'DEPOTS_GIT=("%s" "%s" "%s" "%s")\nCHEZMOI_VERIFIER=non\n' "$G/web" "$G/statique" "$G/occupe" "$G/diverge"
	printf 'declare -A DEPOTS_GIT_UNITES=(["%s"]="occupe.service")\n' "$G/occupe"
	printf 'declare -A DEPOTS_GIT_RELANCER=(["%s/"]="web.service rate.service inconnue.service" ["%s"]="jamais.service" ["%s"]="jamais.service" ["%s"]="jamais.service" ["%s"]="x.service")\n' \
		"$G/web" "$G/statique" "$G/occupe" "$G/diverge" "$G/nulle/part"
} >"$G/acm/local.conf"
export RELANCES="$G/relances" WEB_DEPOT="$G/web"; : >"$RELANCES"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1; rc=$?
out="$(cat "$LOG_DIR/depots-git.log")"
check "depots-git relancer : avance rapide appliquee" eq "$(git -C "$G/web" rev-parse HEAD)" "$(git -C "$G/web.git" rev-parse HEAD)"
check "depots-git relancer : unites redemarrees, rien d'autre" eq "$(tr '\n' ' ' <"$RELANCES")" "web.service rate.service inconnue.service "
check "depots-git relancer : redemarrage sur le nouveau code" eq "$(cat "$RELANCES.head")" "$(git -C "$G/web.git" rev-parse HEAD)"
check "depots-git relancer : echec du redemarrage compte" not test "$rc" -eq 0
check "depots-git relancer : echec dit au journal" grep -q 'web : redemarrage de rate.service -- echec' <<<"$out"
check "depots-git relancer : echec, action proposee" grep -q 'web : rate.service non redemarre apres l.avance rapide .* -> systemctl --user restart -- rate.service' <<<"$out"
check "depots-git relancer : cle sans depot signalee" grep -q "DEPOTS_GIT_RELANCER : $G/nulle/part ne correspond a aucun depot" <<<"$out"
check "depots-git relancer : unite inconnue signalee" grep -q 'DEPOTS_GIT_RELANCER : unite inconnue.service inconnue de systemd --user' <<<"$out"
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\nDEPOTS_GIT_RELANCER="web.service"\n' "$G/web" >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1; rc=$?
check "depots-git relancer : tableau non associatif, arret" eq "$rc" "1"
check "depots-git relancer : tableau non associatif, dit au journal" grep -q 'DEPOTS_GIT_RELANCER doit etre un tableau associatif' "$LOG_DIR/depots-git.log"
unset RELANCES WEB_DEPOT
# Branche extraite autre que la branche par defaut de l'amont (developpement en
# cours dans le clone) : pas d'avance rapide, meme si elle suit une branche amont.
nouveau_depot travail; git -C "$G/travail" checkout -q -b essai --track origin/main; publier travail
# Source chezmoi en retard : l'action proposee tire le depot sans rien appliquer
# (`chezmoi update` appliquerait tout et ecraserait les fichiers modifies a la main).
nouveau_depot cz; publier cz; mv "$G/cz" "$G/c z"
cat >"$G/bin/chezmoi" <<EOF2
#!/bin/sh
case "\$1" in source-path) echo "$G/c z" ;; status) ;; esac
EOF2
chmod +x "$G/bin/chezmoi"
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=oui\n' "$G/travail" >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
out="$(cat "$LOG_DIR/depots-git.log")"
check "depots-git : branche autre que celle par defaut, pas d'avance rapide" not test "$(git -C "$G/travail" rev-parse HEAD)" = "$(git -C "$G/travail.git" rev-parse HEAD)"
check "depots-git : branche autre que celle par defaut, dit au journal" grep -q "travail -- ignore : branche essai extraite, pas main" <<<"$out"
check "depots-git : chezmoi en retard, action sans apply, chemin cite" grep -qF "chezmoi : 1 commit(s) en attente dans le depot source -> git -C $(printf %q "$G/c z") pull --ff-only" <<<"$out"
check "depots-git : chezmoi update jamais propose" not grep -q 'chezmoi update' <<<"$out"
check "depots-git : chezmoi, source non modifiee" not test "$(git -C "$G/c z" rev-parse HEAD)" = "$(git -C "$G/cz.git" rev-parse HEAD)"
# Verrou par clone : un autre service (acmefrag met a jour son clone) qui tient
# deja le depot => pas de fetch ni d'avance rapide en parallele ; on attend au
# plus VERROU_DEPOT_ATTENTE s, puis l'etape est ignoree.
nouveau_depot pris; publier pris
verrou_pris="$(git -C "$G/pris" rev-parse --absolute-git-dir)/acmechanic-maj.lock"
flock -x "$verrou_pris" sleep 30 & tient=$!
for _ in $(seq 50); do flock -n "$verrou_pris" true || break; sleep 0.1; done  # attendre que le verrou soit tenu
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\nVERROU_DEPOT_ATTENTE=1\n' "$G/pris" >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
pkill -P "$tient" 2>/dev/null; kill "$tient" 2>/dev/null; wait "$tient" 2>/dev/null  # sleep, fils de flock, tient aussi le verrou
check "depots-git : clone tenu par un autre service, pas d'avance rapide" not test "$(git -C "$G/pris" rev-parse HEAD)" = "$(git -C "$G/pris.git" rev-parse HEAD)"
check "depots-git : clone tenu, dit au journal" grep -q "pris -- ignore : depot en cours de mise a jour par un autre service" "$LOG_DIR/depots-git.log"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
check "depots-git : verrou libre, avance rapide" eq "$(git -C "$G/pris" rev-parse HEAD)" "$(git -C "$G/pris.git" rev-parse HEAD)"
# Le verrou d'un clone n'est pas herite par les processus lances par etape : un
# processus detache (maintenance automatique de git) le garderait apres le service.
out="$(bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
verrou_depot "$1" || exit 9
run_etape "detache" 10 bash -c "setsid sleep 3 >/dev/null 2>&1 </dev/null &" >/dev/null 2>&1
liberer_depot
if flock -n "$2" true; then echo libre; else echo tenu; fi' _ "$G/pris" "$verrou_pris" 2>/dev/null)"
check "verrou d'un clone : pas herite par les fils d'une etape" eq "$out" "libre"
# Chemin qui n'est pas un depot git : dit tel quel (le verrou ne s'en mele pas).
mkdir -p "$G/pas-git"
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\n' "$G/pas-git" >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
check "depots-git : chemin non git, dit tel quel" grep -q "pas-git -- ignore : pas un depot git" "$LOG_DIR/depots-git.log"
# Attente du verrou non entiere : verrou impossible, dit au journal, rien n'avance.
publier pris
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\nVERROU_DEPOT_ATTENTE=dix\n' "$G/pris" >"$G/acm/local.conf"
PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
check "depots-git : attente non entiere, verrou impossible" grep -q "pris -- ignore : verrou du depot impossible a prendre" "$LOG_DIR/depots-git.log"
check "depots-git : attente non entiere, rien n'avance" not test "$(git -C "$G/pris" rev-parse HEAD)" = "$(git -C "$G/pris.git" rev-parse HEAD)"
# Branche qui suit une branche locale (amont « . ») : branche de travail, ignoree.
nouveau_depot local; git -C "$G/local" checkout -q -b loc --track main
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\n' "$G/local" >"$G/acm/local.conf"
: >"$G/att-dg"
ACMECHANIC_ATTENTION_FICHIER="$G/att-dg" PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
check "depots-git : amont local, branche de travail ignoree" grep -q "local -- ignore : branche loc suit une branche locale" "$LOG_DIR/depots-git.log"
check "depots-git : amont local, pas de point d'attention" not test -s "$G/att-dg"
# Amont sans branche par defaut connue : point d'attention (sinon il ne bougerait plus, en silence).
nouveau_depot sanshead; publier sanshead; git -C "$G/sanshead" remote set-head origin -d; mv "$G/sanshead" "$G/sans head"
printf 'DEPOTS_GIT=("%s")\nCHEZMOI_VERIFIER=non\n' "$G/sans head" >"$G/acm/local.conf"
: >"$G/att-dg"
ACMECHANIC_ATTENTION_FICHIER="$G/att-dg" PATH="$G/bin:$PATH" env -u ACMECHANIC_HOME "$G/acm/bibliotheque/depots-git/depots-git.sh" >/dev/null 2>&1
check "depots-git : branche par defaut inconnue, point d'attention" grep -q "sans head : branche par defaut de origin inconnue" "$G/att-dg"
check "depots-git : branche par defaut inconnue, commande citee" grep -qF "git -C $(printf %q "$G/sans head") remote set-head origin --auto" "$G/att-dg"

echo "micrologiciel, nettoyage, outils-ia, acmefrag (bouchons)"
B="$TMP/bouchons"; mkdir -p "$B"
printf '#!/bin/sh\necho "BOOTLOADER: update available"\necho "   CURRENT: jeu. 1 (1)"\necho "    LATEST: ven. 2 (2)"\nexit 1\n' >"$B/rpi-eeprom-update"
chmod +x "$B/rpi-eeprom-update"
PATH="$B:$PATH" ACMECHANIC_ATTENTION_FICHIER="$TMP/att-micro" "$ROOT/bibliotheque/micrologiciel/micrologiciel.sh" >/dev/null 2>&1; rc=$?
out="$(cat "$LOG_DIR/micrologiciel.log")"
check "micrologiciel : EEPROM signalee sans echec" eq "$rc" "0"
check "micrologiciel : point d'attention avec la commande" grep -q 'rpi-eeprom-update -a' <<<"$out"
check "micrologiciel : point d'attention avec pourquoi et attendu" \
	eq "$(awk -F '\037' '$2 ~ /^EEPROM/ && $4 != "" && $5 != "" {n++} END {print n+0}' "$TMP/att-micro")" "1"
L="$TMP/lg"; mkdir -p "$L/foo" "$L/nettoyage"
head -c 3145728 /dev/zero >"$L/foo/foo.log"; head -c 3145728 /dev/zero >"$L/foo/autre.log"
LOG_DIR="$L/nettoyage" NETTOYAGE_DOCKER=non NETTOYAGE_JOURNAL=non NETTOYAGE_PAQUETS=non \
	NETTOYAGE_VIGNETTES_JOURS=0 NETTOYAGE_LOG_MO=1 "$ROOT/bibliotheque/nettoyage/nettoyage.sh" >/dev/null 2>&1
check "nettoyage : journal de service raccourci" eq "$(stat -c %s "$L/foo/foo.log")" "524288"
check "nettoyage : autre fichier intact" eq "$(stat -c %s "$L/foo/autre.log")" "3145728"
printf '#!/bin/sh\ncase "$1" in --version) cat "%s/v" ;; update) echo 2.0 >"%s/v" ;; esac\n' "$B" "$B" >"$B/claude"
chmod +x "$B/claude"; echo 1.0 >"$B/v"
out="$(PATH="$B:$PATH" IA_OUTILS=claude "$ROOT/bibliotheque/outils-ia/outils-ia.sh" 2>&1)"; rc=$?
check "outils-ia : claude mis a jour" eq "$rc/$(cat "$B/v")" "0/2.0"
# claude update en echec une fois (registre npm injoignable) : second
# essai, etape reussie ; en echec deux fois : etape en echec, sans
# troisieme essai.
printf '#!/bin/sh\ncase "$1" in --version) cat "%s/v" ;; update) echo x >>"%s/essais"; [ "$(wc -l <"%s/essais")" -ge "$(cat "%s/ok_au")" ] && echo 2.0 >"%s/v" ;; esac\n' \
	"$B" "$B" "$B" "$B" "$B" >"$B/claude"
echo 1.0 >"$B/v"; : >"$B/essais"; echo 2 >"$B/ok_au"
PATH="$B:$PATH" IA_OUTILS=claude CLAUDE_REPRISE_ATTENTE=0 "$ROOT/bibliotheque/outils-ia/outils-ia.sh" >/dev/null 2>&1; rc=$?
check "outils-ia : claude update en echec une fois, second essai reussi" \
	eq "$rc/$(wc -l <"$B/essais")/$(cat "$B/v")" "0/2/2.0"
echo 1.0 >"$B/v"; : >"$B/essais"; echo 9 >"$B/ok_au"
PATH="$B:$PATH" IA_OUTILS=claude CLAUDE_REPRISE_ATTENTE=0 "$ROOT/bibliotheque/outils-ia/outils-ia.sh" >/dev/null 2>&1; rc=$?
check "outils-ia : claude update en echec deux fois, etape en echec" \
	eq "$([ "$rc" -ne 0 ] && echo echec)/$(wc -l <"$B/essais")" "echec/2"
out="$(ACMEFRAG_DOSSIER="$TMP/absent" "$ROOT/bibliotheque/acmefrag/acmefrag.sh" 2>&1)"; rc=$?
check "acmefrag : absent => ignore, code 0" eq "$rc" "0"
# Sante du disque : faux AcmeFrag ; --sante rend AF_SANTE_RC et sa ligne de bilan
AFD="$TMP/af"; mkdir -p "$AFD" "$TMP/mon disque"
cat >"$AFD/AcmeFrag.sh" <<'EOS'
#!/bin/sh
echo "$*" >>"$AF_LOG"
case "$*" in
*--version*) echo "acmefrag 3.1.0" ;;
*--sante*) sleep "${AF_SANTE_DUREE:-0}"; echo "   detail"; [ -n "${AF_TEXTE:-}" ] && echo "$AF_TEXTE"
	printf 'BILAN SANTÉ : %s\n' "${AF_BILAN:-Secteurs réalloués (5) : 40 → 48}"; exit "${AF_SANTE_RC:-0}" ;;
*--dry-run*) exit "${AF_MESURE_RC:-0}" ;;
esac
exit 0
EOS
chmod +x "$AFD/AcmeFrag.sh"
# sudo bouchonne : AF_SUDO=non simule un sudo qui demande un mot de passe
mkdir -p "$TMP/af-bin"
printf '#!/bin/sh\n[ "${AF_SUDO:-oui}" = oui ]\n' >"$TMP/af-bin/sudo"; chmod +x "$TMP/af-bin/sudo"
# id bouchonne : AF_UID force « id -u » (cas root testable sans etre root)
printf '#!/bin/sh\n[ "$1" = -u ] && [ -n "${AF_UID:-}" ] && { echo "$AF_UID"; exit 0; }\nexec %s "$@"\n' "$(command -v id)" >"$TMP/af-bin/id"
chmod +x "$TMP/af-bin/id"
sante() { # sante <code de --sante> [VAR=valeur...] : lance le service, renvoie son code
	local c="$1"; shift
	: >"$TMP/af.log"; : >"$TMP/att-af"; : >"$LOG_DIR/acmefrag.log"
	env PATH="$TMP/af-bin:$PATH" AF_SANTE_RC="$c" AF_LOG="$TMP/af.log" ACMEFRAG_DOSSIER="$AFD" ACMEFRAG_CIBLE= \
		ACMEFRAG_SANTE_CIBLE="$TMP/mon disque" ACMECHANIC_ATTENTION_FICHIER="$TMP/att-af" "$@" \
		"$ROOT/bibliotheque/acmefrag/acmefrag.sh" >"$TMP/af.out" 2>&1
}
# Clone AcmeFrag sur une branche de travail : pas de mise a jour automatique.
nouveau_depot af-git "$AFD"; git -C "$G/af-git" checkout -q -b essai --track origin/main; publier af-git
sante 0 ACMEFRAG_DOSSIER="$G/af-git"
check "acmefrag : branche de travail extraite, pas de mise a jour" not test "$(git -C "$G/af-git" rev-parse HEAD)" = "$(git -C "$G/af-git.git" rev-parse HEAD)"
check "acmefrag : branche de travail, dit au journal" grep -q "AcmeFrag : mise a jour -- ignore : branche essai extraite, pas main" "$LOG_DIR/acmefrag.log"
# Clone d'AcmeFrag tenu par un autre service (depots-git) : pas de mise a jour.
nouveau_depot af-v "$AFD"; publier af-v
verrou_af="$(git -C "$G/af-v" rev-parse --absolute-git-dir)/acmechanic-maj.lock"
flock -x "$verrou_af" sleep 30 & tient=$!
for _ in $(seq 50); do flock -n "$verrou_af" true || break; sleep 0.1; done
sante 0 ACMEFRAG_DOSSIER="$G/af-v" VERROU_DEPOT_ATTENTE=1
pkill -P "$tient" 2>/dev/null; kill "$tient" 2>/dev/null; wait "$tient" 2>/dev/null
check "acmefrag : clone tenu, pas de mise a jour" not test "$(git -C "$G/af-v" rev-parse HEAD)" = "$(git -C "$G/af-v.git" rev-parse HEAD)"
check "acmefrag : clone tenu, dit au journal" grep -q "AcmeFrag : mise a jour -- ignore : depot en cours de mise a jour par un autre service" "$LOG_DIR/acmefrag.log"
git -C "$G/af-git" checkout -q main; git -C "$G/af-git" remote set-head origin -d
sante 0 ACMEFRAG_DOSSIER="$G/af-git"
check "acmefrag : branche par defaut inconnue, point d'attention" grep -qF "git -C $G/af-git remote set-head origin --auto" "$TMP/att-af"
sante 6; rc=$?
check "acmefrag sante : alerte => point d'attention, pas un echec" eq "$rc" "0"
check "acmefrag sante : --sante lance sur la cible" grep -q -- "$TMP/mon disque --sante" "$TMP/af.log"
check "acmefrag sante : bilan, commande, pourquoi et attendu" \
	eq "$(awk -F '\037' '$2 ~ /40 → 48/ && $3 ~ /--sante/ && $4 != "" && $5 != "" {n++} END {print n+0}' "$TMP/att-af")" "1"
cmd="$(awk -F '\037' 'NR == 1 {print $3}' "$TMP/att-af")"
check "acmefrag sante : commande proposee executable" \
	env AF_LOG=/dev/null bash -c '[ -n "$1" ] && eval "${1%--sante}--version" | grep -q 3.1.0' _ "$cmd"
check "acmefrag sante : commande proposee, cible en un seul argument" \
	bash -c 'c=$1 e=$2; eval "set -- $c"; [ "$#/$2/$3" = "3/$e/--sante" ]' _ "$cmd" "$TMP/mon disque"
sante 6 AF_BILAN=$'piege\037rm -rf /tmp/x\037\033[31m'; rc=$?
check "acmefrag sante : bilan hostile nettoye (5 champs, sans controle)" \
	eq "$(awk -F '\037' '{print NF}' "$TMP/att-af")/$(LC_ALL=C grep -c $'\033' "$TMP/att-af")" "5/0"
sante 0 AF_BILAN="aucune nouvelle dégradation (bilan PASSED)"; rc=$?
check "acmefrag sante : disque sain => OK avec le bilan, rien a signaler" \
	eq "$rc/$(wc -c <"$TMP/att-af")/$(grep -c 'OK .*AcmeFrag : aucune nouvelle dégradation (bilan PASSED)' "$LOG_DIR/acmefrag.log")" "0/0/1"
sante 0 AF_BILAN="aucune nouvelle dégradation (bilan FAILED)"; rc=$?
check "acmefrag sante : FAILED deja signale => journal seulement, jamais OK" \
	eq "$rc/$(wc -c <"$TMP/att-af")/$(grep -c 'INFO .*(bilan FAILED)' "$LOG_DIR/acmefrag.log")/$(grep -c 'OK .*(bilan FAILED)' "$LOG_DIR/acmefrag.log")" "0/0/1/0"
sante 7 AF_BILAN="mesure impossible : /dev/x en veille"; rc=$?
check "acmefrag sante : mesure impossible => ignoree avec la raison, code 0" \
	eq "$rc/$(wc -c <"$TMP/att-af")/$(grep -c 'sante du disque -- ignore : mesure impossible : /dev/x en veille' "$LOG_DIR/acmefrag.log")" "0/0/1"
sante 2 AF_TEXTE="   ❌ Option inconnue : --sante (voir --help)"; rc=$?
check "acmefrag sante : AcmeFrag sans --sante (code 2) => ignoree, code 0" \
	eq "$rc/$(grep -c 'ignore : AcmeFrag 3.1 ou plus requis' "$LOG_DIR/acmefrag.log")" "0/1"
sante 2 AF_TEXTE="   ❌ Configuration invalide"; rc=$?
check "acmefrag sante : autre code 2 (configuration) => echec" \
	eq "$([ "$rc" -ne 0 ] && echo echec)/$(grep -c 'ignore : AcmeFrag 3.1' "$LOG_DIR/acmefrag.log")" "echec/0"
sante 6 AF_BILAN="$(printf 'x%.0s' {1..400})"; rc=$?
check "acmefrag sante : bilan borne a 300 caracteres" \
	eq "$(awk -F '\037' '{m = $2; sub(/^AcmeFrag : sante du disque : /, "", m); print length(m)}' "$TMP/att-af")" "300"
sante 6 AF_UID=1000 AF_SUDO=non; rc=$?
check "acmefrag sante : sudo avec mot de passe => ignoree, AcmeFrag non lance" \
	eq "$rc/$(grep -c -- --sante "$TMP/af.log")/$(grep -c 'ignore : sudo demande un mot de passe' "$LOG_DIR/acmefrag.log")" "0/0/1"
sante 0 AF_UID=1000 AF_SUDO=non ACMEFRAG_CIBLE="$TMP/mon disque"; rc=$?
check "acmefrag mesure : sudo avec mot de passe => ignoree, AcmeFrag non lance" \
	eq "$rc/$(grep -c -e --dry-run -e --sante "$TMP/af.log")/$(grep -c 'mesure -- ignore : sudo demande un mot de passe' "$LOG_DIR/acmefrag.log")/$(grep -c 'ignore : sudo demande un mot de passe' "$LOG_DIR/acmefrag.log")" "0/0/1/2"
sante 0 AF_UID=0 AF_SUDO=non ACMEFRAG_CIBLE="$TMP/mon disque"; rc=$?
check "acmefrag : en root, sudo non consulte, mesure et sante lancees" \
	eq "$rc/$(grep -c -e --dry-run -e --sante "$TMP/af.log")" "0/2"
sante 0 ACMEFRAG_CIBLE="$TMP/mon disque"
check "acmefrag sante : apres la mesure --dry-run (disque deja reveille)" \
	eq "$(grep -n -e --dry-run -e --sante "$TMP/af.log" | cut -d: -f2- | sed 's/.* //' | tr '\n' ' ')" "--dry-run --sante "
sante 0 AF_SANTE_DUREE=3 ACMEFRAG_DELAI_SANTE=1; rc=$?
check "acmefrag sante : delai depasse => echec" eq "$([ "$rc" -ne 0 ] && echo echec)/$(grep -c 'trop longue' "$LOG_DIR/acmefrag.log")" "echec/1"
sante 1; rc=$?
check "acmefrag sante : erreur d'AcmeFrag => echec" not eq "$rc" "0"
sante 8; rc=$?
check "acmefrag sante : installation non sure (code 8) => echec explique" \
	eq "$([ "$rc" -ne 0 ] && echo echec)/$(grep -c 'sante du disque refusee : installation d.AcmeFrag non sure' "$LOG_DIR/acmefrag.log")" "echec/1"
sante 0 ACMEFRAG_CIBLE="$TMP/mon disque" AF_MESURE_RC=8; rc=$?
check "acmefrag mesure : installation non sure (code 8) => echec explique, pas ignoree" \
	eq "$([ "$rc" -ne 0 ] && echo echec)/$(grep -c 'mesure refusee : installation d.AcmeFrag non sure' "$LOG_DIR/acmefrag.log")/$(grep -c 'mesure -- ignore' "$LOG_DIR/acmefrag.log")" "echec/1/0"
sante 0 ACMEFRAG_CIBLE="$TMP/mon disque" AF_MESURE_RC=3; rc=$?
check "acmefrag mesure : refus de securite (code 3) => ignoree, code 0" \
	eq "$rc/$(grep -c 'mesure -- ignore : refus de securite' "$LOG_DIR/acmefrag.log")" "0/1"
sante 0 ACMEFRAG_SANTE_CIBLE="$TMP/debranche"; rc=$?
check "acmefrag sante : cible absente => ignoree, code 0" eq "$rc/$(grep -c -- --sante "$TMP/af.log")" "0/0"
: >"$TMP/af.log"
env -u ACMEFRAG_SANTE_CIBLE PATH="$TMP/af-bin:$PATH" AF_LOG="$TMP/af.log" ACMEFRAG_DOSSIER="$AFD" ACMEFRAG_CIBLE="$TMP/mon disque" \
	ACMECHANIC_ATTENTION_FICHIER="$TMP/att-af" "$ROOT/bibliotheque/acmefrag/acmefrag.sh" >/dev/null 2>&1
check "acmefrag sante : cible par defaut = ACMEFRAG_CIBLE" grep -q -- "$TMP/mon disque --sante" "$TMP/af.log"
sante 0 ACMEFRAG_SANTE_CIBLE= ACMEFRAG_CIBLE="$TMP/mon disque"; rc=$?
check "acmefrag sante : desactivee si cible vide, meme avec ACMEFRAG_CIBLE" eq "$rc/$(grep -c -- --sante "$TMP/af.log")" "0/0"

echo "liens physiques : espace reel, meme_fs, noter_bilan (lib/common.sh)"
H="$TMP/hl"; mkdir -p "$H/a" "$H/b"
head -c 1048576 /dev/zero >"$H/a/fichier"; ln "$H/a/fichier" "$H/b/lien"
out="$(bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
	echo "$(espace_reel "$1/a/fichier") $(espace_reel "$1/a/fichier" "$1/b/lien") $(espace_reel "$1/b/lien" "$1/a/fichier") $(espace_reel) $(espace_reel "$1/absent")"
	echo "$(espace_reel_h "$1/a/fichier") $(meme_fs "$1/a" "$1/b" && echo meme) $(meme_fs / /proc || echo autre) $(meme_fs "$1" "$1/absent" || echo absent)"
	noter_bilan "cle" "valeur"; RAPPORT_COMPACT=non rapport_final B | grep -c "^cle .*INFO .*valeur"
	echo "$NB_OK$NB_ECHEC$NB_IGNORE$NB_INCHANGE"' _ "$H" 2>/dev/null)"
check "espace_reel : fichier + lien physique comptes une fois, meme sur deux chemins" \
	eq "$(sed -n 1p <<<"$out")" "1024 1024 1024 0 0"
check "espace_reel_h lisible ; meme_fs vrai sur le meme FS, faux sur /proc ou un chemin absent" \
	eq "$(sed -n 2p <<<"$out")" "1.0 Mio meme autre absent"
check "noter_bilan : ligne INFO du bilan, aucun compteur d'etape touche" eq "$(sed -n '3,4p' <<<"$out" | tr '\n' /)" "1/0000/"

echo "cross-seed : config.js, qBittorrent et liens (lib/xseed.sh)"
XS="$TMP/xs"; mkdir -p "$XS/config" "$XS/bin" "$XS/data/Film.A" "$XS/data2" "$XS/[01] Films" "$XS/links/trackerA" "$XS/links/trackerB"
cat >"$XS/config/config.js" <<EOS
// config.js de test
module.exports = {
  torrentClients: ["qbittorrent:http://moi:s3cret@127.0.0.1:8080"], // identifiants
  // linkDirs: ["/commente"],
  dataDirs: [
    "$XS/data",
    '$XS/data2',   // simples quotes
    "$XS/[01] Films",   // crochets dans un nom de dossier
  ],
  linkDirs: ["$XS/links"],
  matchMode: "flexible",
};
EOS
# curl bouchonne : API qBittorrent (login, torrents/info, app/preferences)
cat >"$XS/bin/curl" <<'EOS'
#!/bin/sh
out=""; url=""; pass=""
while [ $# -gt 0 ]; do
	case "$1" in
	-o) out="$2"; shift ;;
	--data-urlencode) case "$2" in password@*) pass="$(cat "${2#password@}")" ;; password=*) pass="ARGUMENT" ;; esac; shift ;;
	-c | -b | -m | -w) shift ;;
	-*) ;;
	*) url="$1" ;;
	esac
	shift
done
echo "$url" >>"${CURL_LOG:-/dev/null}"
case "$url" in
*injoignable*) exit 7 ;;
*/auth/login) echo "$pass" >>"${CURL_PASS:-/dev/null}"
	case "$pass" in s3cret) printf 'Ok.' ;; banni) printf 'Banned' ;; *) printf 'Fails.' ;; esac ;;
*/torrents/info) cat "$QBIT_INFO" >"$out"; printf 200 ;;
*/app/preferences) printf '{"save_path":"%s"}' "$QBIT_SAVE" >"$out"; printf 200 ;;
*/app/version) [ "${QBIT_SANS_MDP:-non}" = oui ] && printf 200 || printf 403 ;;
*) printf 404 ;;
esac
EOS
chmod +x "$XS/bin/curl"
printf '[{"name":"Film A","content_path":"%s/links/trackerA/Film.A"},{"name":"B","content_path":"%s/links/trackerB/fichier.mkv"}]\n' \
	"$XS" "$XS" >"$XS/info.json"
echo film >"$XS/data/Film.A/film.mkv"
mkdir -p "$XS/links/trackerA/Film.A"; ln "$XS/data/Film.A/film.mkv" "$XS/links/trackerA/Film.A/film.mkv"
ln "$XS/data/Film.A/film.mkv" "$XS/links/trackerA/ancien.mkv"   # orphelin, autre nom conserve
ln "$XS/data/Film.A/film.mkv" "$XS/links/trackerB/fichier.mkv"
echo seul >"$XS/links/trackerB/seul.mkv"                            # orphelin, dernier nom : donnees
printf '%s/links/trackerA/Film.A\n%s/links/trackerB/fichier.mkv\n' "$XS" "$XS" >"$XS/contenus"   # = qbit_chemins_contenus
out="$(bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
	CROSS_SEED_CONFIG="$1/config/config.js"; source "$ACMECHANIC_HOME/lib/xseed.sh"
	xseed_liens_dossiers | tr "\n" " "; echo
	xseed_donnees_dossiers | tr "\n" " "; echo
	config_js_liste "$CROSS_SEED_CONFIG" matchMode; config_js_liste "$CROSS_SEED_CONFIG" absent; echo "rc=$?"
	qbit_url
	CROSS_SEED_QBIT_URL=http://x/ qbit_url
	xseed_liens_par_tracker "$1/links" | tr "\t\n" ":/"; echo
	xseed_liens_orphelins "$1/contenus" "$1/links" | sort | tr "\n" " "; echo
	xseed_protege "$1/links/trackerA/x" && echo protege-linkdir
	xseed_protege "/mnt/d/xseed-links/t/x" && echo protege-nom
	xseed_protege "$1/data/x" || echo libre
	M="$1"; docker() { printf "%s\t%s\n" "$M" "$M"; }
	xseed_monte_a_l_identique c "$1/links"; echo "monte=$?"
	docker() { printf "%s\t%s\n" "/hote$M" "$M"; }
	xseed_monte_a_l_identique c "$1/links"; echo "autre-source=$?"
	docker() { return 1; }
	xseed_monte_a_l_identique c "$1/links"; echo "inspect=$?"
' _ "$XS" 2>&1)"
check "config.js : linkDirs lu (cle commentee ignoree)" eq "$(sed -n 1p <<<"$out")" "$XS/links "
check "config.js : dataDirs sur plusieurs lignes, simples quotes, commentaire de fin, crochets dans un nom" \
	eq "$(sed -n 2p <<<"$out")" "$XS/data $XS/data2 $XS/[01] Films "
check "config.js : valeur simple ; cle absente = rien, code 0" eq "$(sed -n '3,4p' <<<"$out" | tr '\n' /)" "flexible/rc=0/"
check "qbit_url : torrentClients de config.js, CROSS_SEED_QBIT_URL prioritaire" \
	eq "$(sed -n '5,6p' <<<"$out" | tr '\n' /)" "http://moi:s3cret@127.0.0.1:8080/http://x//"
check "liens par tracker : nombre de fichiers par sous-dossier" eq "$(sed -n 7p <<<"$out")" "2:trackerA/2:trackerB/"
check "liens orphelins : les fichiers qu'aucun content_path ne couvre" \
	eq "$(sed -n 8p <<<"$out")" "$XS/links/trackerA/ancien.mkv $XS/links/trackerB/seul.mkv "
check "xseed_protege : sous un linkDir, ou composant xseed-links ; libre ailleurs" \
	eq "$(sed -n '9,11p' <<<"$out" | tr '\n' /)" "protege-linkdir/protege-nom/libre/"
check "montage identique : trouve sous un volume <chemin>:<chemin> ; source differente ou inspect en echec refuses" \
	eq "$(sed -n '12,14p' <<<"$out" | tr '\n' /)" "monte=0/autre-source=1/inspect=2/"
# Session qBittorrent : identifiants decodes, cookie, API, refus, injoignable.
# Un script .sh (pas bash -c) : les fichiers temporaires sont supprimes a la sortie.
cat >"$XS/session.sh" <<'EOS'
SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
qbit_session "http://moi:s3cret@127.0.0.1:8080/"; echo "session=$? $QBIT_BASE"
qbit_session "http://moi:banni@127.0.0.1:8080"; echo "banni=$? $(test -e "$QBIT_REFUS" && echo marque || echo libre)"
qbit_chemins_contenus | wc -l; qbit_dossier_arrivee
qbit_session "http://moi:faux@127.0.0.1:8080"; echo "refus=$?"
qbit_session "http://a:b@injoignable:1"; echo "injoignable=$?"
qbit_session ""; echo "vide=$?"
QBIT_SANS_MDP=oui qbit_session "http://moi:faux@127.0.0.1:8080"; echo "sans-mdp=$?"
qbit_session "http://moi:p%40s%5Cs@h/"; echo "decode=$?"
qbit_session "http://moi:p%40s%5Cs@h/"; echo "memorise=$? $(cat "$QBIT_REFUS" | wc -l)"
qbit_session "http://autre:p%40s%5Cs@h/"; echo "autre-url=$?"
qbit_session "http://127.0.0.1:8080"; echo "sans-ident=$?"
echo "$QBIT_COOKIE"
EOS
out="$(PATH="$XS/bin:$PATH" QBIT_INFO="$XS/info.json" QBIT_SAVE="$XS/data" CURL_LOG="$XS/curl.log" CURL_PASS="$XS/pass.log" \
	QBIT_REFUS="$XS/refus" bash "$XS/session.sh" 2>&1)"
check "qbit_session : ouverte, URL sans identifiants ni / final" eq "$(sed -n 1p <<<"$out")" "session=0 http://127.0.0.1:8080"
check "qbit_session : reponse autre que Fails. (bannissement, erreur) => 1 sans refus memorise" eq "$(sed -n 2p <<<"$out")" "banni=1 libre"
check "qbit_chemins_contenus et qbit_dossier_arrivee lus par l'API" eq "$(sed -n '3,4p' <<<"$out" | tr '\n' /)" "2/$XS/data/"
check "qbit_session : refus 1, injoignable 2, URL vide 3" eq "$(sed -n '5,7p' <<<"$out" | tr '\n' /)" "refus=1/injoignable=2/vide=3/"
check "qbit_session : identifiants refuses mais API ouverte a l'hote sans mot de passe => 0" eq "$(sed -n 8p <<<"$out")" "sans-mdp=0"
check "qbit_session : mot de passe decode (%40, %5C), jamais en argument de processus" \
	eq "$(sed -n 9p <<<"$out")/$(grep -c '^p@s\\s$' "$XS/pass.log")/$(grep -c ARGUMENT "$XS/pass.log")" "decode=1/2/0"
check "qbit_session : refus memorise => pas de nouvel essai avec la meme URL, essai avec une autre" \
	eq "$(sed -n '10,11p' <<<"$out" | tr '\n' /)/$(grep -c auth/login "$XS/curl.log")" "memorise=1 1/autre-url=1//5"
check "qbit_session : authentification requise sans identifiants dans l'URL => 4" eq "$(sed -n 12p <<<"$out")" "sans-ident=4"
check "qbit_session : API d'abord essayee sans identifiants (login seulement sur 403)" \
	eq "$(grep -c app/version "$XS/curl.log")" "9"
check "qbit_session : seul l'hote est appele (jamais les identifiants dans l'URL)" \
	not grep -q 's3cret' "$XS/curl.log"
check "qbit_session : fichiers temporaires supprimes a la sortie" \
	bash -c '[ -n "$1" ] && [ ! -e "$1" ] && [ ! -e "$1.lock" ]' _ "$(tail -n 1 <<<"$out")"

# Verrou du client torrent : une maintenance qui arrete qBittorrent tient le
# verrou exclusif ; les lecteurs de l'API (qbit_session) le prennent partage.
# Temoins poses SOUS le verrou, attendus 10 s au plus (pas de delai fixe).
cat >"$XS/verrou.sh" <<'EOS'
SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
attendre() { local i; for i in $(seq 200); do [ -e "$1" ] && return 0; sleep 0.05; done; echo "temoin absent : $1" >&2; exit 1; }
D="$1"; rm -f "$D"/tient* "$D/libre"
u="http://127.0.0.1:8080"
# 1. Maintenance en cours, delai epuise : 5, et l'API n'est pas appelee.
bash -c 'source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
	qbit_verrou exclusif 0 || exit 1; touch "$1/tient-x"; sleep 2' _ "$D" &
tenant=$!
attendre "$D/tient-x"
: >"$CURL_LOG"
DELAI_CLIENT_TORRENT=0 qbit_session "$u"; echo "maintenance=$? appels=$(wc -l <"$CURL_LOG")"
# 2. Delai suffisant : la session attend la fin de la maintenance.
QBIT_SANS_MDP=oui DELAI_CLIENT_TORRENT=30 qbit_session "$u"; echo "apres=$? $QBIT_VERROU_TENU"
wait "$tenant"   # pas `wait` seul : il attendrait aussi le chien de garde du socle
# 3. Lecteur en cours (verrou partage garde) : la maintenance ne l'obtient pas, puis si.
bash -c 'source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
	qbit_verrou exclusif 0; echo "x-occupe=$?"' >>"$D/libre"
qbit_liberer; echo "libere=$QBIT_VERROU_TENU."
bash -c 'source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
	qbit_verrou exclusif 0; echo "x-libre=$?"' >>"$D/libre"
cat "$D/libre"
qbit_verrou exclusive; echo "mode=$?"
VERROU_DIR="$D/absent" qbit_verrou partage 0; echo "fichier=$?"
# 4. Conversion refusee (flock la ferait en lachant d'abord l'ancien verrou).
qbit_verrou partage 0; qbit_verrou exclusif 0; echo "conversion=$? $QBIT_VERROU_TENU"
bash -c 'source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
	qbit_verrou exclusif 0; echo "toujours-tenu=$?"'
qbit_liberer
qbit_verrou partage abc; echo "delai=$?"
# 5. Session en echec (injoignable) : verrou rendu.
qbit_session "http://a:b@injoignable:1"; echo "echec=$? ${QBIT_VERROU_TENU:-libre}"
# 6. Le verrou n'est pas herite par un processus detache lance par une etape.
qbit_verrou exclusif 0
run_etape "detache" 10 bash -c "setsid sleep 3 >/dev/null 2>&1 </dev/null &" >/dev/null 2>&1
qbit_liberer
flock -n -x "$VERROU_DIR/client-torrent.lock" true && echo "detache=libre" || echo "detache=tenu"
EOS
out="$(PATH="$XS/bin:$PATH" CURL_LOG="$XS/curl-verrou.log" QBIT_REFUS="$XS/refus-verrou" bash "$XS/verrou.sh" "$XS" 2>/dev/null)"
check "client torrent en maintenance (verrou exclusif tenu) : qbit_session rend 5 sans appeler l'API" \
	eq "$(sed -n 1p <<<"$out")" "maintenance=5 appels=0"
check "client torrent : qbit_session attend la fin de la maintenance, puis garde le verrou partage" \
	eq "$(sed -n 2p <<<"$out")" "apres=0 partage"
check "client torrent : la maintenance attend les lecteurs (75), qbit_liberer rend la main" \
	eq "$(sed -n '3,5p' <<<"$out" | tr '\n' /)" "libere=./x-occupe=75/x-libre=0/"
check "client torrent : mode invalide 2, fichier de verrou impossible a ouvrir 75" \
	eq "$(sed -n '6,7p' <<<"$out" | tr '\n' /)" "mode=2/fichier=75/"
check "client torrent : conversion partage -> exclusif refusee (2), le partage reste tenu" \
	eq "$(sed -n '8,9p' <<<"$out" | tr '\n' /)" "conversion=2 partage/toujours-tenu=75/"
check "client torrent : delai invalide => 2" eq "$(sed -n 10p <<<"$out")" "delai=2"
check "client torrent : session en echec => verrou rendu" eq "$(sed -n 11p <<<"$out")" "echec=2 libre"
check "client torrent : verrou pas herite par les fils d'une etape" eq "$(sed -n 12p <<<"$out")" "detache=libre"

echo "cross-seed : controles au demarrage (bouchons)"
# Le service entier, avec lib/service.sh deja « charge » : docker_* bouchonnes,
# docker inspect bouchonne par XS_MONTAGES (source<TAB>destination).
cat >"$XS/svc.sh" <<'EOS'
SERVICE_NAME=cross-seed; source "$ACMECHANIC_HOME/lib/common.sh"
source "$ACMECHANIC_HOME/config.sh"; _SERVICE_SH_LOADED=1
etape() { run_etape "$@"; }
docker_preparer() { :; }
docker_standard() { echo "docker_standard $*" >>"$XS_LOG"; }
docker_terminer() { bilan_service "Bilan"; exit $?; }
docker() { [ "$1" = inspect ] && cat "$XS_MONTAGES"; }
source "$ACMECHANIC_HOME/bibliotheque/cross-seed/cross-seed.sh"
EOS
printf '%s\t%s\n' "$XS" "$XS" >"$XS/montages"
xs() {  # xs [VAR=valeur...] : lance le service cross-seed bouchonne, renvoie son code
	: >"$XS/svc.log"; : >"$XS/att"; : >"$LOG_DIR/cross-seed.log"
	env PATH="$XS/bin:$PATH" QBIT_INFO="$XS/info.json" QBIT_SAVE="$XS/data/" XS_LOG="$XS/svc.log" \
		XS_MONTAGES="$XS/montages" CROSS_SEED_CONFIG="$XS/config/config.js" ACMECHANIC_ATTENTION_FICHIER="$XS/att" QBIT_REFUS="$XS/refus" "$@" \
		bash "$XS/svc.sh" >"$XS/svc.out" 2>&1
}
xs; rc=$?
check "cross-seed : tout en ordre => aucun point d'attention, conteneur maintenu, code 0" \
	eq "$rc/$(wc -c <"$XS/att")/$(grep -c '^docker_standard cross-seed crossseed/cross-seed:' "$XS/svc.log")" "0/0/1"
check "cross-seed : bilan, liens par tracker" \
	eq "$(grep -c -e 'liens trackerA  *INFO  *2$' -e 'liens trackerB  *INFO  *2$' "$LOG_DIR/cross-seed.log")" "2"
check "cross-seed : bilan, liens orphelins" grep -q 'liens orphelins  *INFO  *2 sur 4' "$LOG_DIR/cross-seed.log"
xs QBIT_SAVE="$XS/debranche"; rc=$?
check "cross-seed : dossier d'arrivee de qBittorrent absent de l'hote => point d'attention, code 0" \
	eq "$rc/$(grep -c "dossier absent sur l.hote : $XS/debranche" "$XS/att")/$(grep -c 'hardlink impossible' "$XS/att")" "0/1/0"
# linkDir sur un autre systeme de fichiers : hardlink impossible => point d'attention
AUTRE_FS="/dev/shm/acmechanic-test-$$"
if mkdir -p "$AUTRE_FS/links" 2>/dev/null && [ "$(stat -c %d "$AUTRE_FS")" != "$(stat -c %d "$XS")" ]; then
	sed "s#\"$XS/links\"#\"$AUTRE_FS/links\"#" "$XS/config/config.js" >"$XS/config/autre-fs.js"
	xs CROSS_SEED_CONFIG="$XS/config/autre-fs.js"; rc=$?
	check "cross-seed : linkDir sur un autre FS => « hardlink impossible pour <dataDir> : injection en echec », code 0" \
		eq "$rc/$(grep -c "hardlink impossible pour $XS/data : injection en echec" "$XS/att")" "0/1"
	check "cross-seed : linkDir absent de l'hote signale, sans faux « hardlink impossible »" \
		eq "$(rmdir "$AUTRE_FS/links"; xs CROSS_SEED_CONFIG="$XS/config/autre-fs.js"; grep -c "linkDir absent sur l.hote : $AUTRE_FS/links" "$XS/att")/$(grep -c 'hardlink impossible' "$XS/att")" "1/3"
	rm -rf "$AUTRE_FS"
else
	echo "  (saute : pas de second systeme de fichiers inscriptible)"
fi
: >"$XS/montages"   # conteneur sans ces volumes
xs; rc=$?
check "cross-seed : chemin non monte a l'identique dans le conteneur => point d'attention, code 0" \
	eq "$rc/$(grep -c "n'est pas monte dans le conteneur au meme chemin" "$XS/att")" "0/4"
printf '%s\t%s\n' "$XS" "$XS" >"$XS/montages"
xs QBIT_SAVE="$XS" CROSS_SEED_QBIT_URL="http://moi:faux@127.0.0.1:8080"; rc=$?
check "cross-seed : identifiants qBittorrent refuses => avertissement, pas d'orphelins, code 0" \
	eq "$rc/$(grep -c 'identifiants qBittorrent refuses' "$LOG_DIR/cross-seed.log")/$(grep -c 'liens orphelins' "$LOG_DIR/cross-seed.log")" "0/1/0"
xs CROSS_SEED_LIENS=non; rc=$?
check "cross-seed : CROSS_SEED_LIENS=non => controle ignore, code 0" \
	eq "$rc/$(grep -c 'liens physiques -- ignore : desactive' "$LOG_DIR/cross-seed.log")" "0/1"
sed '/linkDirs/d' "$XS/config/config.js" >"$XS/config/sans-liens.js"
xs CROSS_SEED_CONFIG="$XS/config/sans-liens.js"; rc=$?
check "cross-seed : pas de linkDirs => rien a controler, code 0" \
	eq "$rc/$(grep -c 'liens physiques non utilises' "$LOG_DIR/cross-seed.log")/$(wc -c <"$XS/att")" "0/1/0"

# Script maison (comme un service prive) : lib/common.sh + lib/xseed.sh seulement,
# xseed_controler appele avec le nom de son conteneur.
cat >"$XS/maison.sh" <<'EOS'
set -uo pipefail   # comme un script prive : une variable sans defaut arreterait tout
SERVICE_NAME=maison; source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
docker() { [ "$1" = inspect ] && [ "${*: -1}" = mon-xseed ] && cat "$XS_MONTAGES"; }   # autre conteneur : absent
xseed_controler mon-xseed
echo "echecs=$NB_ECHEC"
echo "verrou=${QBIT_VERROU_TENU:-libre}"
EOS
: >"$XS/att"; : >"$XS/montages"
out="$(env PATH="$XS/bin:$PATH" QBIT_INFO="$XS/info.json" QBIT_SAVE="$XS/data" XS_MONTAGES="$XS/montages" \
	CROSS_SEED_CONFIG="$XS/config/config.js" ACMECHANIC_ATTENTION_FICHIER="$XS/att" QBIT_REFUS="$XS/refus" \
	LOG_DIR="$TMP/maison" bash "$XS/maison.sh" 2>/dev/null)"
check "xseed_controler depuis un script maison : conteneur donne en argument inspecte, points d'attention, aucun echec" \
	eq "$(grep "^echecs=" <<<"$out")/$(grep -c "monte dans le conteneur au meme chemin" "$XS/att")/$(grep -c 'INFO .*liens orphelins : 2 sur 4' "$TMP/maison/maison.log")" "echecs=0/4/1"
check "xseed_controler : verrou du client torrent rendu apres les appels a l'API" eq "$(tail -n 1 <<<"$out")" "verrou=libre"
printf '%s\t%s\n' "$XS" "$XS" >"$XS/montages"

echo "nettoyage : liens cross-seed jamais supprimes, orphelins proposes (bouchons)"
NH="$TMP/nh"; mkdir -p "$NH/.cache/thumbnails/xseed-links/t" "$NH/logs/foo" "$NH/logs/xseed-links"
mkdir -p "$NH/.cache/thumbnails/.liens/releases/typeB"; echo v >"$NH/.cache/thumbnails/.liens/releases/typeB/release.png"
echo v >"$NH/.cache/thumbnails/vieille.png"; echo v >"$NH/.cache/thumbnails/xseed-links/t/lien.png"
touch -a -d '200 days ago' "$NH/.cache/thumbnails/vieille.png" "$NH/.cache/thumbnails/xseed-links/t/lien.png" "$NH/.cache/thumbnails/.liens/releases/typeB/release.png"
head -c 3145728 /dev/zero >"$NH/logs/foo/foo.log"; head -c 3145728 /dev/zero >"$NH/logs/xseed-links/xseed-links.log"
ln "$XS/data/Film.A/film.mkv" "$XS/links/trackerA/l'ancien 2.mkv"   # orphelin au nom hostile
nettoyage() {  # nettoyage [VAR=valeur...] : lance le service bouchonne, renvoie son code
	mkdir -p "$NH/logs/nettoyage"; : >"$XS/att"; : >"$NH/logs/nettoyage/nettoyage.log"
	env HOME="$NH" PATH="$XS/bin:$PATH" LOG_DIR="$NH/logs/nettoyage" QBIT_INFO="$XS/info.json" QBIT_SAVE="$XS/data" \
		NETTOYAGE_DOCKER=non NETTOYAGE_JOURNAL=non NETTOYAGE_PAQUETS=non NETTOYAGE_LOG_MO=1 NETTOYAGE_VIGNETTES_JOURS=90 \
		CROSS_SEED_CONFIG="$XS/config/config.js" ACMECHANIC_ATTENTION_FICHIER="$XS/att" QBIT_REFUS="$XS/refus" "$@" \
		"$ROOT/bibliotheque/nettoyage/nettoyage.sh" >"$NH/sortie" 2>&1
}
nettoyage; rc=$?
check "nettoyage : vignette ancienne supprimee, mais jamais sous un xseed-links" \
	eq "$rc/$(test -e "$NH/.cache/thumbnails/vieille.png" && echo reste)/$(test -e "$NH/.cache/thumbnails/xseed-links/t/lien.png" && echo gardee)" "0//gardee"
check "nettoyage : vignette ancienne jamais supprimee sous un dossier « .liens » (dossiers d'outils comprises)" \
	test -e "$NH/.cache/thumbnails/.liens/releases/typeB/release.png"
check "nettoyage : journal raccourci, mais jamais sous un xseed-links" \
	eq "$(stat -c %s "$NH/logs/foo/foo.log")/$(stat -c %s "$NH/logs/xseed-links/xseed-links.log")" "524288/3145728"
check "nettoyage : orphelin a autre nom propose, orphelin dernier nom conserve (jamais propose)" \
	eq "$(grep -c '2 lien(s) cross-seed orphelin(s)' "$XS/att")/$(tr '\0' '\n' <"$NH/logs/nettoyage/liens-orphelins" | sort | tr '\n' ,)/$(grep -c '1 orphelin(s) qui sont le seul nom' "$NH/logs/nettoyage/nettoyage.log")" \
		"1/$XS/links/trackerA/ancien.mkv,$XS/links/trackerA/l'ancien 2.mkv,/1"
check "nettoyage : pourquoi et attendu donnes, rien supprime par le passage" \
	eq "$(awk -F '\037' '$4 != "" && $5 != "" {n++} END {print n+0}' "$XS/att")/$(find "$XS/links" -type f | wc -l)" "1/5"
cmd="$(awk -F '\037' 'NR == 1 {print $3}' "$XS/att")"
# Un nom de plus dans la liste, redevenu seul nom de son inode avant l'execution
ln "$XS/links/trackerB/seul.mkv" "$XS/links/trackerB/seul-bis.mkv"
printf '%s\0' "$XS/links/trackerB/seul-bis.mkv" >>"$NH/logs/nettoyage/liens-orphelins"; rm "$XS/links/trackerB/seul.mkv"
bash -c "$cmd" >/dev/null 2>&1; rc=$?
check "nettoyage : la commande proposee retire les noms orphelins (espace, apostrophe compris), garde les donnees et un lien redevenu seul nom" \
	eq "$rc/$(test -e "$XS/links/trackerA/ancien.mkv" || echo retire)/$(test -e "$XS/links/trackerA/l'ancien 2.mkv" || echo retire)/$(cat "$XS/data/Film.A/film.mkv")/$(test -e "$XS/links/trackerB/seul-bis.mkv" && echo garde)" "0/retire/retire/film/garde"
nettoyage CROSS_SEED_QBIT_URL="http://a:b@injoignable:1"; rc=$?
check "nettoyage : qBittorrent injoignable => proposition ignoree, code 0" \
	eq "$rc/$(grep -c 'orphelins -- ignore : qBittorrent injoignable' "$NH/logs/nettoyage/nettoyage.log")/$(wc -c <"$XS/att")" "0/1/0"
echo '[]' >"$XS/vide.json"
nettoyage QBIT_INFO="$XS/vide.json"; rc=$?
check "nettoyage : aucun content_path => proposition ignoree, rien ecrit" \
	eq "$rc/$(grep -c 'orphelins -- ignore : aucun content_path' "$NH/logs/nettoyage/nettoyage.log")/$(wc -c <"$XS/att")" "0/1/0"
printf '[{"name":"x","content_path":"/ailleurs/x"}]\n' >"$XS/ailleurs.json"
nettoyage QBIT_INFO="$XS/ailleurs.json"; rc=$?
check "nettoyage : tous les liens orphelins (chemins de qBittorrent != hote) => alerte, aucune commande, pas de liste" \
	eq "$rc/$(grep -c 'tous les liens cross-seed' "$XS/att")/$(awk -F '\037' '$3 != "" {n++} END {print n+0}' "$XS/att")/$(test -e "$NH/logs/nettoyage/liens-orphelins" && echo liste)" "0/1/0/"
nettoyage NETTOYAGE_XSEED=non; rc=$?
check "nettoyage : NETTOYAGE_XSEED=non => ignore" eq "$rc/$(grep -c 'orphelins -- ignore : desactive' "$NH/logs/nettoyage/nettoyage.log")" "0/1"
nettoyage CROSS_SEED_CONFIG="$XS/config/sans-liens.js"; rc=$?
check "nettoyage : pas de linkDirs => rien a proposer, code 0" eq "$rc/$(grep -c 'rien a proposer' "$NH/logs/nettoyage/nettoyage.log")" "0/1"

echo "liens physiques : liens.toml, protection, coherence (lib/liens.sh)"
LK="$TMP/lk"; mkdir -p "$LK/bin" "$LK/d1/.liens/xseed/trackerA" "$LK/d1/.liens/releases/typeA" "$LK/d1/xseed-links" \
	"$LK/d1/ancien-releases" "$LK/d1/divers-ancien" "$LK/d2/.liens/xseed" "$LK/d1/data"
cat >"$LK/liens.toml" <<EOS
# liens.toml de test
version = 1
[outils]
xseed = "xseed"
releases = "releases"
divers = "divers-dir"

[[disque]]
nom = "D1"
racine = "$LK/d1/.liens"
systeme = "xfs"
inodes_fiables = true

[[disque]]
nom = "D2"
racine = "$LK/d2/.liens/"
systeme = "cifs"
inodes_fiables = false

[[disque]]
nom = "Relatif"
racine = "d3/.liens"

[anciens]
xseed = ["$LK/d1/xseed-links", "$LK/d2/xseed-links"]
releases = ["$LK/d1/ancien-releases"]
divers = ["$LK/d1/divers-ancien"]
inconnu = ["$LK/d1/ancien-hors-outils"]
EOS
cp "$LK/liens.toml" "$LK/liens2.toml"
printf 'ceci [n est pas du toml\n' >"$LK/casse.toml"
cat >"$LK/lib.sh" <<'EOS'
SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/liens.sh"
EOS
check "kio_h : taille en Kio lisible (Kio, Mio, Gio)" \
	eq "$(bash -c 'source "$1/lib.sh"; kio_h 12; kio_h 2048; kio_h 3145728' _ "$LK" | tr '\n' /)" "12 Kio/2.0 Mio/3.0 Gio/"
mkdir -p "$LK/d1/ancien-hors-outils"
out="$(bash -c 'source "$1/lib.sh"
	LIENS_CONFIG="$1/liens.toml"
	liens_charger; echo "charge=$?"
	liens_racines | tr "\n" " "; echo
	liens_dossiers | tr "\n" " "; echo
	liens_dossiers_outil xseed | tr "\n" " "; echo
	liens_dossiers_outil nexistepas | wc -l
	liens_protege "$1/d1/.liens/xseed/trackerA/x" && echo sous-racine
	liens_protege "$1/d1/.liens" && echo racine-elle-meme
	liens_protege "$1/d2/xseed-links/t/x" && echo ancien-absent
	liens_protege "$1/d1/ancien-releases/f" && echo ancien-releases
	liens_protege "$1/d1/divers-ancien/f" && echo ancien-divers
	liens_protege "$1/d1/data/x" || echo libre
	liens_protege "$1/d1/.liensx/x" || echo voisin-libre
	LIENS_CONFIG="$1/absent.toml"; liens_charger; echo "absent=$?"
	liens_protege "/ailleurs/.liens/releases/x" && echo repli-composant
	liens_protege "/ailleurs/xseed-links/t/x" && echo repli-xseed
	liens_protege "/ailleurs/data/x" || echo repli-libre
	LIENS_CONFIG="$1/casse.toml"; liens_charger; echo "casse=$?"
	LIENS_CONFIG="$1/liens2.toml"; PATH="$1/bin"; liens_charger; echo "sans-python=$?"
' _ "$LK" 2>&1)"
check "liens.toml : chargement (code 0) ; racines : disques valides seulement, / final retire, racine relative ecartee" \
	eq "$(sed -n 1,2p <<<"$out" | tr '\n' '/')" "charge=0/$LK/d1/.liens $LK/d2/.liens /"
check "liens_dossiers : toutes les cles de [outils] (xseed, releases, divers) : <racine>/<nom> de chaque disque puis les anciens qui existent, puis les anciens d'une cle non declaree" \
	eq "$(sed -n 3p <<<"$out")" "$LK/d1/.liens/xseed $LK/d2/.liens/xseed $LK/d1/xseed-links $LK/d1/.liens/releases $LK/d2/.liens/releases $LK/d1/ancien-releases $LK/d1/.liens/divers-dir $LK/d2/.liens/divers-dir $LK/d1/divers-ancien $LK/d1/ancien-hors-outils "
check "liens_dossiers_outil : un seul outil ; outil inconnu = rien" \
	eq "$(sed -n 4,5p <<<"$out" | tr '\n' '/')" "$LK/d1/.liens/xseed $LK/d2/.liens/xseed $LK/d1/xseed-links /0/"
check "liens_protege : sous une racine, la racine elle-meme, un ancien de n'importe quelle cle (meme absent) ; libre ailleurs, y compris un voisin « .liensx »" \
	eq "$(sed -n 6,12p <<<"$out" | tr '\n' /)" "sous-racine/racine-elle-meme/ancien-absent/ancien-releases/ancien-divers/libre/voisin-libre/"
check "liens.toml absent : code 1, mais « .liens » et « xseed-links » restent proteges (repli sans fichier)" \
	eq "$(sed -n 13,16p <<<"$out" | tr '\n' /)" "absent=1/repli-composant/repli-xseed/repli-libre/"
check "liens.toml invalide : code 2 ; python3 absent : code 2" \
	eq "$(sed -n 17,18p <<<"$out" | tr '\n' '/')" "casse=2/sans-python=2/"
check "xseed_protege : couvre les dossiers de liens.toml, en plus de xseed-links et des linkDirs" \
	eq "$(bash -c 'source "$1/lib.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
		LIENS_CONFIG="$1/liens.toml" CROSS_SEED_CONFIG="$1/absent.js"
		xseed_protege "$1/d1/.liens/releases/typeA/x" && echo toml
		xseed_protege "$1/d1/data/x" || echo libre' _ "$LK" | tr '\n' /)" "toml/libre/"

mkdir -p "$LK/d5/vieux"
cat >"$LK/liens3.toml" <<EOS
[[disque]]
nom = "N"
racine = "$LK//d5/./y/"
[anciens]
xseed = ["$LK/d5//./vieux/", "$LK/d5/a/../vieux2"]
EOS
check "liens.toml : racines et anciens normalises au chargement (« // », « /./ », « .. », « / » final)" \
	eq "$(bash -c 'source "$1/lib.sh"; LIENS_CONFIG="$1/liens3.toml"; liens_charger; liens_racines; printf "%s\n" "${LIENS_ANCIENS[@]}"' _ "$LK" | tr '\t\n' ' /')" "$LK/d5/y/xseed $LK/d5/vieux/xseed $LK/d5/vieux2/"
check "liens_protege : chemin teste normalise (« // », « /./ », « .. » ne contournent pas la protection ; union avec le test sur le chemin brut) ; un voisin reste libre" \
	eq "$(bash -c 'source "$1/lib.sh"; LIENS_CONFIG="$1/liens3.toml"
		for c in "$1/d5//vieux/f" "$1/d5/./vieux/f" "$1/d5/y/../vieux/f" "$1/d5//y//f" "$1/d5/vieux2/x/../../vieux2/f"; do liens_protege "$c" && echo p || echo L; done
		liens_protege "$1/d5/vieux/../autre/f" && echo p || echo L
		liens_protege "$1/d5/vieuxx/f" && echo p || echo L
		liens_protege "$1/d5/vieux/s/../../f" && echo p || echo L' _ "$LK" | tr '\n' ' ')" "p p p p p p L p "
printf 'module.exports = {\n  linkDirs: ["%s/zz/lk"],\n};\n' "$LK" >"$LK/config-zz.js"
check "xseed_protege : linkDirs et chemin compares normalises (« // », « /./ », « .. » ne contournent pas) ; un voisin reste libre" \
	eq "$(bash -c 'source "$1/lib.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
		LIENS_CONFIG="$1/absent.toml" CROSS_SEED_CONFIG="$1/config-zz.js"
		for c in "$1/zz/lk/f" "$1/zz//lk/f" "$1/zz/./lk/f" "$1/zz/x/../lk/f" "$1/zz/lk/../lkx/f" "$1/zz/lkx/f" "$1/zz/lk/s/../../f"; do xseed_protege "$c" && echo p || echo L; done' _ "$LK" | tr '\n' ' ')" "p p p p p L p "
printf 'module.exports = {\n  linkDirs: ["/"],\n};\n' >"$LK/config-racine.js"
check "xseed_protege : non-regression (comme origin/main) : un linkDir « / » protege tout, un « .. » sous un linkDir reste protege (prefixe brut)" \
	eq "$(bash -c 'source "$1/lib.sh"; source "$ACMECHANIC_HOME/lib/xseed.sh"
		LIENS_CONFIG="$1/absent.toml" CROSS_SEED_CONFIG="$1/config-racine.js"
		xseed_protege "$1/n/x" && echo p || echo L; xseed_protege "/autre/f" && echo p || echo L' _ "$LK" | tr '\n' ' ')" "p p "
# Contexte d'un controle : config.js, docker bouchonne (montages, lecture des
# dossiers de release), ACL (bouchon de getfacl). Montages : <hote> <conteneur>.
cat >"$LK/config.js" <<EOS
module.exports = {
  linkDirs: ["$LK/d1/.liens/xseed", "$LK/d2/.liens/xseed", "$LK/d1/xseed-links"],
};
EOS
printf 'typeA\t/mnt/m/.liens/releases/typeA\ntypeB\t/mnt/n/.liens/releases/typeB\n/mnt/m/ancien-releases/typeC\n' >"$LK/releases.ok"
printf '%s\t/mnt/m\n%s\t/mnt/n\n%s\t/config\n' "$LK/d1" "$LK/d2" "$TMP/volume" >"$LK/montages"
printf '# script de test, lu par le conteneur bouchonne\n' >"$LK/releases.py"
# docker : un executable (le service le lance par `timeout`, qui ignore les fonctions)
cat >"$LK/bin/docker" <<'EOS'
#!/bin/sh
for a; do dernier="$a"; done
case "$1" in
container) [ -z "${LK_DOCKER_LOG:-}" ] || printf '%s\n' "docker $*" >>"$LK_DOCKER_LOG.inspect"
	[ "$2" = inspect ] && [ "$dernier" = "${LK_CONTENEUR:-demo}" ] || exit 1
	[ -z "${LK_INSPECT_LENT:-}" ] || sleep 5
	cat "$LK_MONTAGES" ;;
exec) printf '%s\n' "docker $*" >>"${LK_DOCKER_LOG:-/dev/null}"; sed 's/^/stdin: /' >>"${LK_DOCKER_LOG:-/dev/null}"
	[ -z "${LK_LENT:-}" ] || sleep 5
	[ -z "${LK_ECHEC:-}" ] || exit "$LK_ECHEC"
	cat "$LK_RELEASES" ;;
esac
EOS
chmod +x "$LK/bin/docker"
cat >"$LK/controle.sh" <<'EOS'
SERVICE_NAME=liens; source "$ACMECHANIC_HOME/lib/common.sh"; source "$ACMECHANIC_HOME/lib/liens.sh"
# ACL par defaut : presentes sauf sous $LK_SANS_ACL
getfacl() { local d="${*: -1}"; [[ "$d" == "${LK_SANS_ACL:-/aucun}"* ]] || printf 'user::rwx\ngroup::r-x\nother::r-x\n'; }
liens_controler
echo "echecs=$NB_ECHEC ignores=$NB_IGNORE"
EOS
lk() {  # lk [VAR=valeur...] : controle sur le contexte de test, journal dans $LK/log
	: >"$LK/att"; : >"$LK/docker.log"; rm -f "$LK/docker.log.inspect"; rm -rf "$LK/log"
	env PATH="$LK/bin:$PATH" LIENS_CONFIG="$LK/liens.toml" CROSS_SEED_CONFIG="$LK/config.js" ACMECHANIC_ATTENTION_FICHIER="$LK/att" \
		LOG_DIR="$LK/log" LK_MONTAGES="$LK/montages" LK_RELEASES="$LK/releases.ok" LK_DOCKER_LOG="$LK/docker.log" \
		LIENS_RELEASES_CONTENEUR=demo LIENS_RELEASES_SCRIPT="$LK/releases.py" LIENS_RELEASES_UTILISATEUR=1000 \
		LIENS_PROPRIETAIRE_INTERDIT=nobody "$@" bash "$LK/controle.sh" 2>&1
}
nb_att() { awk -F '\037' 'END {print NR+0}' "$LK/att"; }
mkdir -p "$LK/d2/xseed-links" "$LK/d1/.liens/divers-dir"
out="$(lk)"
check "liens_controler : configuration coherente => aucun point d'attention, aucun echec" \
	eq "$(nb_att)/$(tail -n 1 <<<"$out")" "0/echecs=0 ignores=0"
check "liens_controler : le script est envoye sur l'entree standard de docker exec -i -u <utilisateur> <conteneur> python -" \
	eq "$(grep -c '^docker exec -i -u 1000 demo python -$' "$LK/docker.log")/$(grep -c '^stdin: # script de test' "$LK/docker.log")" "1/1"
check "liens_controler : bilan des releases (conformes, anciens toleres)" \
	grep -q 'releases : 2 conforme(s), 1 ancien(s) toleres, 0 ecart(s)' "$LK/log/liens.log"
check "liens_controler : espace par disque et par outil au bilan, y compris un outil quelconque de [outils]" \
	eq "$(grep -c 'liens D1 xseed : [0-9]* fichier' "$LK/log/liens.log")/$(grep -c 'liens D1 (total)' "$LK/log/liens.log")/$(grep -c 'liens D1 divers : 0 fichier' "$LK/log/liens.log")" "1/1/1"
printf 'module.exports = {\n  linkDirs: ["%s/d1//.liens/xseed", "%s/d2/.liens/xseed/", "%s/d1/./xseed-links"],\n};\n' "$LK" "$LK" "$LK" >"$LK/config-slash.js"
out="$(lk CROSS_SEED_CONFIG="$LK/config-slash.js")"
check "liens_controler : linkDirs de config.js avec « // », « /./ » ou « / » final : pas de faux ecart" \
	eq "$(nb_att)/$(tail -n 1 <<<"$out")" "0/echecs=0 ignores=0"
out="$(lk LIENS_RELEASES_UTILISATEUR=)"
check "liens_controler : sans utilisateur, pas de -u" \
	eq "$(grep -c '^docker exec -i demo python -$' "$LK/docker.log")" "1"
# Espace : un inode dont tous les noms sont dans le dossier (propre) et un lien dont les donnees sont ailleurs.
head -c 1048576 /dev/zero >"$LK/d1/data/donnees.bin"; ln "$LK/d1/data/donnees.bin" "$LK/d1/.liens/xseed/trackerA/donnees.bin"
head -c 2097152 /dev/zero >"$LK/d1/.liens/xseed/trackerA/seul.bin"
ln "$LK/d1/.liens/xseed/trackerA/seul.bin" "$LK/d1/.liens/xseed/trackerA/seul-2.bin"
lk >/dev/null
check "liens : espace reel (inode compte une fois) et espace propre (inodes sans autre nom hors du dossier)" \
	grep -q 'liens D1 xseed : 3 fichier(s), 3.0 Mio (dedoublonne), dont 2.0 Mio a eux seuls' "$LK/log/liens.log"
check "liens : disque aux inodes non fiables => espace propre non calcule, dit" \
	grep -q 'liens D2 xseed : 0 fichier(s), [0-9]* Kio (dedoublonne) ; inodes non fiables : espace propre non calcule' "$LK/log/liens.log"

# Ecarts
rm -r "$LK/d2/.liens"
printf 'module.exports = {\n  linkDirs: ["%s/d1/.liens/xseed", "%s/ailleurs/xseed-liens"],\n};\n' "$LK" "$LK" >"$LK/config-ecart.js"
printf 'typeA\t/mnt/m/hors-convention\ntypeC\t/mnt/inconnu/releases/typeC\ntypeB\t/mnt/n/.liens/xseed/typeB\n' >"$LK/releases.ecart"
out="$(lk CROSS_SEED_CONFIG="$LK/config-ecart.js" LK_RELEASES="$LK/releases.ecart" LK_SANS_ACL="$LK/d1/.liens/releases")"
check "liens_controler : linkDir attendu absent de config.js ; linkDir inconnu de liens.toml (un ancien est tolere)" \
	eq "$(grep -c "absent des linkDirs de config.js : $LK/d2/.liens/xseed" "$LK/att")/$(grep -c "linkDir de config.js absent de liens.toml : $LK/ailleurs/xseed-liens" "$LK/att")/$(grep -c "d1/xseed-links" "$LK/att")" "1/1/0"
check "liens_controler : racine absente, signalee" \
	eq "$(grep -c "racine absente : $LK/d2/.liens" "$LK/att")" "1"
check "liens_controler : dossiers de release hors de <racine>/<outil>, non traduisible, sous un autre outil : trois ecarts" \
	eq "$(grep -c 'releases typeA = ' "$LK/att")/$(grep -c 'releases typeC = .*non traduisible' "$LK/att")/$(grep -c 'releases typeB = ' "$LK/att")" "1/1/1"
check "liens_controler : ACL par defaut absentes signalees" \
	eq "$(grep -c "sans ACL par defaut : $LK/d1/.liens/releases" "$LK/att")" "1"
check "liens_controler : lecture seule : rien cree ni modifie sous les dossiers de liens" \
	eq "$(find "$LK/d1/.liens" "$LK/d2" -newer "$LK/releases.ecart" | wc -l)" "0"
printf 'typeA\t/mnt/m/.liens/releases/../../hors/x\n' >"$LK/releases.trav"
out="$(lk LK_RELEASES="$LK/releases.trav")"
check "liens_controler : « .. » ne fait pas sortir un dossier de release de <racine>/<outil> (ecart signale)" \
	eq "$(grep -c "releases typeA = $LK/d1/hors/x : hors de" "$LK/att")/$(grep -c '0 conforme(s)' "$LK/log/liens.log")" "1/1"
printf 'typeA\t/mnt/m/hors\033[31mrouge\007x\ntypeB\t\033[2K/mnt/m/efface\ntypeC\t\033[KRelease\n\0/mnt/m/nul\n' >"$LK/releases.ansi"
out="$(lk LK_RELEASES="$LK/releases.ansi")"
check "liens_controler : sortie du conteneur filtree (sequences ANSI et caracteres de controle) avant journal et points d'attention" \
	eq "$(grep -c "$LK/d1/horsrougex" "$LK/att")/$(tr -d '\037\n' <"$LK/att" | grep -c '[[:cntrl:]]')/$(grep -c '[[:cntrl:]]' "$LK/log/liens.log")/$(grep -c "releases typeB = $LK/d1/efface : " "$LK/att")/$(grep -c 'releases typeC = Release : ' "$LK/att")/$(grep -c "releases release = $LK/d1/nul : " "$LK/att")/$(grep -c 'null byte' <<<"$out")" "1/0/0/1/1/1/0"
# Proprietaire : le compte courant tient le role de « root » du test
out="$(lk LIENS_PROPRIETAIRE_INTERDIT="$(id -un)" LK_SANS_ACL="")"
check "liens_controler : dossier appartenant au compte interdit signale une seule fois par racine (pas une fois par dossier d'outil)" \
	eq "$(grep -c "appartenant a $(id -un) sous $LK/d1/.liens (" "$LK/att")/$(grep -c "appartenant a $(id -un) sous $LK/d1/.liens/" "$LK/att")" "1/0"
out="$(lk LIENS_PROPRIETAIRE_INTERDIT=compte-inconnu-xyz)"
check "liens_controler : compte interdit inconnu => message, proprietaires non controles, aucun point d'attention" \
	eq "$(grep -c 'compte compte-inconnu-xyz inconnu : proprietaires non controles' "$LK/log/liens.log")/$(grep -c 'appartenant' "$LK/att")" "1/0"
mkdir -p "$LK/d2/.liens/xseed"
# Controle des releases : desactive par defaut, saute si conteneur, script ou outil manque, delai
out="$(lk LIENS_RELEASES_CONTENEUR=)"
check "liens_controler : controle des releases desactive par defaut (conteneur vide) : message, docker jamais appele, aucun echec" \
	eq "$(grep -c 'desactive (LIENS_RELEASES_CONTENEUR vide)' "$LK/log/liens.log")/$(wc -l <"$LK/docker.log")/$(nb_att)/$(tail -n 1 <<<"$out")" "1/0/0/echecs=0 ignores=0"
out="$(lk LK_CONTENEUR=autre)"
check "liens_controler : conteneur absent => controle saute avec message, aucun point d'attention, aucun echec" \
	eq "$(grep -c "conteneur demo absent" "$LK/log/liens.log")/$(nb_att)/$(tail -n 1 <<<"$out")/$(wc -l <"$LK/docker.log")" "1/0/echecs=0 ignores=0/0"
out="$(lk LIENS_RELEASES_SCRIPT="$LK/aucun.py")"
check "liens_controler : script de lecture absent => controle saute avec message" \
	eq "$(grep -c "LIENS_RELEASES_SCRIPT" "$LK/log/liens.log")/$(nb_att)/$(wc -l <"$LK/docker.log")" "1/0/0"
out="$(lk LIENS_RELEASES_OUTIL=inconnu)"
check "liens_controler : outil attendu non declare dans [outils] => controle saute avec message" \
	eq "$(grep -c "outil inconnu non declare" "$LK/log/liens.log")/$(nb_att)" "1/0"
out="$(lk LK_LENT=1 LIENS_DELAI=1)"
check "liens_controler : docker exec trop long => message distinct (delai), aucun point d'attention, aucun echec" \
	eq "$(grep -c 'delai depasse (1 s, LIENS_DELAI)' "$LK/log/liens.log")/$(nb_att)/$(tail -n 1 <<<"$out")" "1/0/echecs=0 ignores=0"
out="$(lk LIENS_DELAI=abc)"
check "liens_controler : LIENS_DELAI invalide => message, docker jamais appele, aucun echec" \
	eq "$(grep -c 'LIENS_DELAI invalide (abc' "$LK/log/liens.log")/$(wc -l <"$LK/docker.log")/$(test -e "$LK/docker.log.inspect" && echo inspect)/$(tail -n 1 <<<"$out")" "1/0//echecs=0 ignores=0"
out="$(lk LK_ECHEC=3)"
check "liens_controler : docker exec en echec (code 3, pas un delai) => message dedie, aucun point d'attention, aucun echec" \
	eq "$(grep -c 'lecture des dossiers de release impossible .*code 3' "$LK/log/liens.log")/$(grep -c 'delai depasse' "$LK/log/liens.log")/$(nb_att)/$(tail -n 1 <<<"$out")" "1/0/0/echecs=0 ignores=0"
out="$(lk)"
check "liens_controler : docker container inspect --format ... -- <conteneur> (conteneurs seulement), puis exec sous timeout" \
	eq "$(grep -c '^docker container inspect --format .* -- demo$' "$LK/docker.log.inspect")/$(grep -c '^docker exec ' "$LK/docker.log")" "1/1"
out="$(lk LK_INSPECT_LENT=1 LIENS_DELAI=1)"
check "liens_controler : docker inspect trop long => delai signale, exec jamais lance" \
	eq "$(grep -c 'delai depasse (1 s, LIENS_DELAI) pour interroger Docker' "$LK/log/liens.log")/$(wc -l <"$LK/docker.log")/$(nb_att)" "1/0/0"
out="$(lk LIENS_PROPRIETAIRE_INTERDIT="$(id -un)" LK_SANS_ACL="")"
check "liens_controler : le rappel « cross-seed tourne en root » seulement pour root" \
	eq "$(grep -c 'cross-seed tourne en root' "$LK/att")/$(grep -c "appartenant a $(id -un) sous" "$LK/att")" "$(if [ "$(id -un)" = root ]; then grep -c 'appartenant a root sous' "$LK/att"; else echo 0; fi)/$(grep -c "appartenant a $(id -un) sous" "$LK/att")"
# Sans liens.toml : etape ignoree, pas d'echec
out="$(lk LIENS_CONFIG="$LK/absent.toml")"
check "liens_controler : liens.toml absent => etape ignoree avec la raison, aucun echec" \
	eq "$(grep -c 'configuration absente ou illisible' "$LK/log/liens.log")/$(tail -n 1 <<<"$out")" "1/echecs=0 ignores=1"
out="$(lk LIENS_CONFIG="$LK/casse.toml")"
check "liens_controler : liens.toml invalide => etape ignoree avec la raison, aucun echec" \
	eq "$(grep -c 'configuration invalide' "$LK/log/liens.log")/$(tail -n 1 <<<"$out")" "1/echecs=0 ignores=1"
# config.js illisible : controle des linkDirs saute, le reste est fait
out="$(lk CROSS_SEED_CONFIG="$LK/pas-de-config.js")"
check "liens_controler : config.js illisible => linkDirs non controles (message), le reste est controle" \
	eq "$(grep -c 'config.js illisible' "$LK/log/liens.log")/$(grep -c 'liens : releases : ' "$LK/log/liens.log")" "1/1"

# LIENS_RELEASES_MONTAGES : separateur « ; » ou saut de ligne, chemins avec espace et « * » jamais developpes
mkdir -p "$LK/glob"; touch "$LK/glob/aa" "$LK/glob/bb"
out="$(cd "$LK/glob" && LIENS_RELEASES_MONTAGES="$(printf '%s\n%s' '/mnt/a b*=/h/x y*;/mnt/c=/h/c' '/mnt/d=/h/d')" bash -c 'source "$1/lib.sh"
	_liens_montages_extra
	printf "%s|" "${_LIENS_MONT_DST[@]}"; echo; printf "%s|" "${_LIENS_MONT_SRC[@]}"; echo
	_liens_vers_hote "/mnt/a b*/typeA/f"' _ "$LK" 2>&1)"
check "LIENS_RELEASES_MONTAGES : separateur « ; » ou saut de ligne ; espace et « * » conserves, sans developpement de chemin" \
	eq "$(tr '\n' '#' <<<"$out")" "/mnt/a b*|/mnt/c|/mnt/d|#/h/x y*|/h/c|/h/d|#/h/x y*/typeA/f#"
out="$(LIENS_RELEASES_MONTAGES='/mnt/e/=/h/e/' bash -c 'source "$1/lib.sh"
	_liens_montages_extra
	printf "%s|" "${_LIENS_MONT_DST[@]}"; echo; _liens_vers_hote "/mnt/e/typeA/f"' _ "$LK" 2>&1)"
check "LIENS_RELEASES_MONTAGES : « / » final retire (pas de faux ecart)" eq "$(tr '\n' '#' <<<"$out")" "/mnt/e|#/h/e/typeA/f#"
out="$(LIENS_RELEASES_MONTAGES='/=/h;/c//=/e' bash -c 'source "$1/lib.sh"
	_liens_montages_extra
	printf "%s|" "${_LIENS_MONT_DST[@]}"; echo; _liens_vers_hote "/x/f"; _liens_vers_hote "/c/typeA/f"' _ "$LK" 2>&1)"
check "LIENS_RELEASES_MONTAGES : montage « / » et « // » final (normalises, plus long prefixe)" eq "$(tr '\n' '#' <<<"$out")" "/|/c|#/h/x/f#/e/typeA/f#"

# Service de la bibliotheque
check "service liens : script de la bibliotheque, installe par lien" test -x "$ROOT/bibliotheque/liens/liens.sh"
mkdir -p "$LK/svc/liens"
out="$(env LIENS_CONFIG="$LK/liens.toml" CROSS_SEED_CONFIG="$LK/config.js" ACMECHANIC_ATTENTION_FICHIER="$LK/att" LOG_DIR="$LK/svc/liens" \
	PATH="$LK/bin:$PATH" LK_MONTAGES="$LK/montages" LK_DOCKER_LOG="$LK/svc/docker.log" LIENS_RELEASES_CONTENEUR=inconnu LIENS_RELEASES_SCRIPT="$LK/releases.py" \
	"$ROOT/bibliotheque/liens/liens.sh" 2>&1)"; rc=$?
check "service liens : passage complet sans Docker reel ni qBittorrent, code 0, conteneur absent signale" \
	eq "$rc/$(grep -c 'conteneur inconnu absent' "$LK/svc/liens/liens.log")" "0/1"

echo "flatpak : coupure et relance controlee (bouchons)"
# Faux flatpak/systemctl/systemd-run : chaque appel est note dans $FK/journal.
# $FK/actif : nombre de `flatpak ps` qui voient encore le client ;
# $FK/lecteur : nombre de lectures « active » de l'unite de la minuterie.
FK="$TMP/fk"
mkdir -p "$FK/bin"
cat >"$FK/bin/flatpak" <<'EOS'
#!/bin/bash
echo "flatpak $*" >>"$FK/journal"
case "$1" in
remote-ls) [[ "$*" == *--user* ]] || exit 0
	printf 'Client\torg.exemple.Client\t2.0\n'
	[ "$FSC" = gros ] && seq 20000 | sed 's/^/runtime.Filler.Ligne/'
	exit 0 ;;
ps) n=$(cat "$FK/actif"); if [ "$n" -gt 0 ]; then echo org.exemple.Client; echo $((n - 1)) >"$FK/actif"; fi; exit 0 ;;
kill) flock -n -s "$VERROU_DIR/client-torrent.lock" true || echo "VERROU-TENU" >>"$FK/journal"
	[ "$FSC" = tenace ] || echo 0 >"$FK/actif"; exit 0 ;;
list) { [[ "$FSC" == systeme* ]] && [[ "$*" == *--user* ]]; } || echo org.exemple.Client; exit 0 ;;
uninstall) flock -n -s "$VERROU_DIR/client-torrent.lock" true || echo "VERROU-TENU-APRES" >>"$FK/journal"; exit 0 ;;
update) flock -n -x "$VERROU_DIR/client-torrent.lock" true || echo "MAJ-SOUS-VERROU" >>"$FK/journal"
	[ "$FSC" = interrompu ] && [[ "$*" == *--user* ]] && kill -TERM "$(cat "$FK/pid")"; exit 0 ;;
*) exit 0 ;;
esac
EOS
cat >"$FK/bin/systemctl" <<'EOS'
#!/bin/bash
echo "systemctl $*" >>"$FK/journal"
case "$*" in
*"show -p LoadState --value lecteur.timer") [ "$FSC" = bus ] && exit 1; echo loaded ;;
*"show -p ActiveState --value lecteur.timer") [ "$FSC" = bus ] && exit 1
	if [ "$FSC" = arretee ]; then echo inactive; else echo active; fi ;;
*"show -p Unit --value lecteur.timer") echo lecteur.service ;;
*"show -p ActiveState --value lecteur.service")
	n=$(cat "$FK/lecteur"); if [ "$n" -gt 0 ]; then echo active; [ "$n" -lt 900 ] && echo $((n - 1)) >"$FK/lecteur"; else echo inactive; fi ;;
esac
exit 0
EOS
cat >"$FK/bin/systemd-run" <<'EOS'
#!/bin/bash
echo "systemd-run $*" >>"$FK/journal"
echo "ARGS $(printf '[%s]' "$@")" >>"$FK/journal"
for fd in 4 9; do [ -e "/proc/$$/fd/$fd" ] && echo "FD-HERITE $fd" >>"$FK/journal"; done
case "$*" in *--on-active*) exit 0 ;; esac
if [ "$FSC" = meurt ]; then echo 2 >"$FK/actif"; else echo 999 >"$FK/actif"; fi
exit 0
EOS
# sleep : instantane pour les attentes du service (< 60 s), reel pour les
# minuteries de run_etape (delais de ses etapes).
printf '#!/bin/sh\n[ "${1%%%%.*}" -ge 60 ] 2>/dev/null && exec %s "$1"\nexit 0\n' "$(command -v sleep)" >"$FK/bin/sleep"
printf '#!/bin/sh\nexit 1\n' >"$FK/bin/pgrep"
# sudo : refuse, sauf pour les scenarios « systeme* » et « reserve » (mise a jour --system).
printf '#!/bin/sh\ncase "$FSC" in systeme*|reserve) ;; *) exit 1 ;; esac\n[ "$1" = -n ] && shift\nexec "$@"\n' >"$FK/bin/sudo"
chmod +x "$FK/bin/"*
flatpak_svc() {  # [LECTEUR=n] flatpak_svc <scenario> [ligne de conf...] : un passage du service, renvoie son code
	local sc="$1" maison="$FK/maison"; shift
	rm -rf "$maison" "$FK/logs"; mkdir -p "$maison/.var/app/org.exemple.Client/config/client" "$FK/logs"
	echo x >"$maison/.var/app/org.exemple.Client/config/client/client.conf"
	: >"$FK/journal"; : >"$FK/att"; echo 999 >"$FK/actif"; echo "${LECTEUR:-2}" >"$FK/lecteur"
	{
		echo 'FLATPAK_SAUVEGARDES=(client:org.exemple.Client)'
		echo 'declare -gA FLATPAK_PAUSE=([org.exemple.Client]="lecteur.timer")'
		echo 'FLATPAK_CLIENT_TORRENT=org.exemple.Client'
		printf '%s\n' "$@"
	} >"$FK/conf"
	env HOME="$maison" PATH="$FK/bin:$PATH" FK="$FK" FSC="$sc" VERROU_DIR="$FK" LOG_DIR="$FK/logs" \
		ACMECHANIC_CONF_SYSTEME="$FK/conf" ACMECHANIC_ATTENTION_FICHIER="$FK/att" \
		ACMECHANIC_VERSIONS_FICHIER="$FK/versions" BACKUP_ROOT="$FK/sauvegardes" \
		bash -c 'echo $$ >"$1/pid"; exec bash "$2"' _ "$FK" "$ROOT/bibliotheque/flatpak/flatpak.sh" \
		</dev/null >"$FK/sortie" 2>&1
}
ordre() {  # ordre <debut de ligne>... : 0 si chaque appel est au journal, dans cet ordre
	local n=0 m
	for m in "$@"; do
		n="$(awk -v n="$n" -v m="$m" 'NR > n && index($0, m) == 1 {print NR; exit}' "$FK/journal")"
		[ -n "$n" ] || { echo "       appel absent ou hors d'ordre : $m"; return 1; }
	done
}
reprises() { grep -c '^systemctl --user start lecteur.timer' "$FK/journal"; }
verrou_libre() { flock -n -x "$FK/client-torrent.lock" true; }

flatpak_svc nominal; rc=$?
check "flatpak : minuterie suspendue, kill sous verrou exclusif, mise a jour, relance, reprise" \
	ordre "systemctl --user stop lecteur.timer" "VERROU-TENU" "flatpak update -y --noninteractive --user" \
		"systemd-run --user --quiet --collect --unit=relance-client-" "systemctl --user start lecteur.timer"
check "flatpak : relance stable, code 0, verrou rendu, aucun descripteur herite" \
	eq "$rc/$(grep -c 'client relancee' "$FK/logs/flatpak.log")/$(verrou_libre && echo libre)/$(grep -c FD-HERITE "$FK/journal")" "0/1/libre/0"
check "flatpak : mise a jour faite client ferme, sous verrou exclusif" grep -q MAJ-SOUS-VERROU "$FK/journal"
check "flatpak : verrou rendu des la relance, avant les etapes suivantes" not grep -q VERROU-TENU-APRES "$FK/journal"
check "flatpak : filet de reprise arme puis desarme" \
	ordre "systemd-run --user --quiet --collect --unit=reprise-lecteur --on-active" "systemctl --user stop reprise-lecteur.timer"
check "flatpak : unite de la minuterie attendue avant la coupure" \
	eq "$(grep -c 'show -p ActiveState --value lecteur.service' "$FK/journal")" 3

flatpak_svc gros; rc=$?
check "flatpak : longue liste de mises a jour (> 64 Kio) : l'application declaree est vue" \
	eq "$rc/$(grep -c '^flatpak kill' "$FK/journal")" "0/1"

flatpak_svc meurt; rc=$?
check "flatpak : relance qui meurt : deux essais, puis echec et action proposee" \
	eq "$rc/$(grep -c '^systemd-run .*unit=relance-client-' "$FK/journal")/$(grep -c 'client ne redemarre pas' "$FK/att")" "1/2/1"
check "flatpak : relance qui meurt : l'essai 2 arrete l'unite de l'essai 1" \
	ordre "systemd-run --user --quiet --collect --unit=relance-client-" "systemctl --user stop relance-client-" \
		"flatpak kill org.exemple.Client"
check "flatpak : relance qui meurt : verrou rendu, minuterie reprise" \
	eq "$(verrou_libre && echo libre)/$(reprises)" "libre/1"
check "flatpak : relance qui meurt : commande proposee par systemd-run" \
	grep -qF 'systemd-run --user --collect -- flatpak run org.exemple.Client' "$FK/att"

# Verrou partage tenu jusqu'au temoin « fin », pose apres le passage.
rm -f "$FK/tient" "$FK/fin"
flock -s "$FK/client-torrent.lock" -c "touch '$FK/tient'; while [ ! -e '$FK/fin' ]; do sleep 0.1; done" &
for i in $(seq 100); do [ -e "$FK/tient" ] && break; sleep 0.05; done
flatpak_svc verrou 'FLATPAK_PAUSE_DELAI=1'; rc=$?
touch "$FK/fin"; wait; rm -f "$FK/tient" "$FK/fin"
check "flatpak : client torrent occupe (verrou partage tenu) : ni kill ni mise a jour, report propose" \
	eq "$rc/$(grep -c '^flatpak kill' "$FK/journal")/$(grep -c 'update -y' "$FK/journal")/$(grep -c 'mise a jour reportee' "$FK/att")" "0/0/0/1"
check "flatpak : client torrent occupe : minuterie reprise" \
	ordre "systemctl --user stop lecteur.timer" "systemctl --user start lecteur.timer"

LECTEUR=900 flatpak_svc occupe 'FLATPAK_PAUSE_DELAI=0'; rc=$?
check "flatpak : passage de la minuterie en cours : report, rien de ferme, minuterie reprise" \
	eq "$rc/$(grep -c '^flatpak kill' "$FK/journal")/$(reprises)/$(grep -c 'mise a jour reportee' "$FK/att")" "0/0/1/1"

flatpak_svc arretee; rc=$?
check "flatpak : minuterie deja arretee : ni suspendue ni reprise, coupure faite" \
	eq "$rc/$(grep -cE '^systemctl --user (stop|start) lecteur.timer' "$FK/journal")/$(grep -c '^flatpak kill' "$FK/journal")" "0/0/1"

flatpak_svc tenace; rc=$?
check "flatpak : application qui ne se ferme pas : verrou et minuterie rendus avant la mise a jour" \
	ordre "flatpak kill" "systemctl --user start lecteur.timer" "flatpak update -y --noninteractive --user"
check "flatpak : application qui ne se ferme pas : mise a jour hors verrou" not grep -q MAJ-SOUS-VERROU "$FK/journal"

flatpak_svc budget 'DELAI_SERVICE=400'; rc=$?
check "flatpak : budget du service trop court : mise a jour utilisateur reportee, relance faite" \
	eq "$(grep -c 'update -y --noninteractive --user' "$FK/journal")/$(grep -q 'budget du passage epuise' "$FK/logs/flatpak.log" && echo dit)/$(grep -c '^systemd-run .*unit=relance-client-' "$FK/journal")" "0/dit/1"

flatpak_svc interrompu; rc=$?
check "flatpak : interruption pendant la mise a jour : relance sans controle, signalee, tout rendu" \
	eq "$(grep -c '^systemd-run .*unit=relance-client-.*-interruption' "$FK/journal")/$(grep -c 'relancee sans controle' "$FK/att")/$(verrou_libre && echo libre)/$(reprises)" "1/1/libre/1"

flatpak_svc lanceur 'declare -gA FLATPAK_LANCEUR=([org.exemple.Client]="/opt/mon lanceur")'; rc=$?
check "flatpak : FLATPAK_LANCEUR remplace flatpak run, un seul argument jamais decoupe" \
	grep -qE '^ARGS .*\[--\]\[/opt/mon lanceur\]$' "$FK/journal"

flatpak_svc systeme 'DELAI_SERVICE=10000'; rc=$?
check "flatpak : application installee pour le systeme : relancee apres sa mise a jour, avant les nettoyages" \
	eq "$(ordre "flatpak update -y --noninteractive --user" "flatpak update -y --noninteractive --system" \
		"systemd-run --user --quiet --collect --unit=relance-client-" "flatpak uninstall --unused" && echo ordre)/$(grep -c VERROU-TENU-APRES "$FK/journal")" "ordre/0"
check "flatpak : filet de reprise au-dela du budget du service (DELAI_SERVICE + attente + 600)" \
	grep -qF -- '--on-active=11500 ' "$FK/journal"

flatpak_svc systeme-budget 'DELAI_SERVICE=400'; rc=$?
check "flatpak : budget trop court : mise a jour systeme reportee aussi, relance faite" \
	eq "$(grep -c 'update -y --noninteractive --system' "$FK/journal")/$(grep -q 'applications systeme -- ignore : reportee : budget' "$FK/logs/flatpak.log" && echo dit)/$(grep -c '^systemd-run .*unit=relance-client-' "$FK/journal")" "0/dit/1"

# Relance deja faite apres l'etape utilisateur : plus de reserve pour elle,
# la mise a jour systeme garde tout le budget restant.
flatpak_svc reserve 'DELAI_SERVICE=400'; rc=$?
check "flatpak : relance deja faite : mise a jour systeme sans reserve de relance" \
	eq "$(grep -c 'update -y --noninteractive --user' "$FK/journal")/$(grep -c 'update -y --noninteractive --system' "$FK/journal")" "0/1"

flatpak_svc bus; rc=$?
check "flatpak : etat des minuteries illisible (bus utilisateur) : rien de ferme, report" \
	eq "$rc/$(grep -c '^flatpak kill' "$FK/journal")/$(grep -c 'mise a jour reportee' "$FK/att")" "0/0/1"

flatpak_svc tableau 'unset FLATPAK_PAUSE; FLATPAK_PAUSE=(lecteur.timer)'; rc=$?
check "flatpak : FLATPAK_PAUSE sans declare -A : arret explicite avant toute action" \
	eq "$rc/$(grep -cE '^flatpak (kill|update)' "$FK/journal")/$(grep -c 'tableau associatif' "$FK/logs/flatpak.log")" "1/0/1"

flatpak_svc delai 'FLATPAK_PAUSE_DELAI=15m'; rc=$?
check "flatpak : FLATPAK_PAUSE_DELAI invalide : arret avant toute action" \
	eq "$rc/$(grep -cE '^flatpak (kill|update)' "$FK/journal")/$(grep -c 'FLATPAK_PAUSE_DELAI invalide' "$FK/logs/flatpak.log")" "1/0/1"

flatpak_svc pause 'declare -gA FLATPAK_PAUSE=([org.exemple.Client]="lecteur.service *")'; rc=$?
check "flatpak : FLATPAK_PAUSE sans .timer : ignore avec la raison, jamais arrete" \
	eq "$rc/$(grep -c 'systemctl --user stop' "$FK/journal")/$(grep -c "n'est pas une minuterie" "$FK/logs/flatpak.log")" "0/0/2"

echo "acmefrag : lignes du rapport relayees au bilan (bouchons)"
# Faux AcmeFrag : --dry-run ecrit les lignes d'un AcmeFrag recent (AF_RAPPORT=oui)
cat >"$AFD/AcmeFrag.sh" <<'EOS'
#!/bin/sh
echo "$*" >>"$AF_LOG"
case "$*" in
*--version*) echo "acmefrag 4.1.0" ;;
*--dry-run*) echo "   scan"
	[ "${AF_RAPPORT:-non}" = oui ] && printf '   \033[33m🔗 Liens ignorés : 12 (xseed-links)\033[0m\n   multi-noms : 3 inodes, 7 noms\n'
	exit "${AF_MESURE_RC:-0}" ;;
esac
exit 0
EOS
sante 0 AF_SUDO=oui ACMEFRAG_CIBLE="$TMP/mon disque" ACMEFRAG_SANTE_CIBLE= AF_RAPPORT=oui; rc=$?
check "acmefrag : « liens ignores » et « multi-noms » du rapport au bilan, sans couleurs" \
	eq "$rc/$(grep -c 'AcmeFrag : liens ignores  *INFO  *🔗 Liens ignorés : 12 (xseed-links)$' "$LOG_DIR/acmefrag.log")/$(grep -c 'AcmeFrag : multi-noms  *INFO  *multi-noms : 3 inodes, 7 noms$' "$LOG_DIR/acmefrag.log")" "0/1/1"
sante 0 AF_SUDO=oui ACMEFRAG_CIBLE="$TMP/mon disque" ACMEFRAG_SANTE_CIBLE=; rc=$?
check "acmefrag : AcmeFrag sans ces lignes => rien relaye, sans erreur" \
	eq "$rc/$(grep -c 'AcmeFrag : \(liens ignores\|multi-noms\)' "$LOG_DIR/acmefrag.log")" "0/0"
sante 0 AF_SUDO=oui ACMEFRAG_CIBLE="$TMP/mon disque" ACMEFRAG_SANTE_CIBLE= AF_RAPPORT=oui AF_MESURE_RC=1; rc=$?
check "acmefrag : mesure en echec => lignes relayees quand meme, echec compte" \
	eq "$([ "$rc" -ne 0 ] && echo echec)/$(grep -c 'liens ignores  *INFO' "$LOG_DIR/acmefrag.log")" "echec/1"

echo "ollama (installeur officiel, bouchons)"
O="$TMP/ollama"; mkdir -p "$O"; echo 1.0.0 >"$O/ov"; : >"$O/systemctl.log"
cat >"$O/ollama" <<EOS
#!/bin/sh
[ "\$1" = --version ] && echo "ollama version is \$(cat $O/ov)"
[ "\$1" = list ] && exit 1
exit 0
EOS
cat >"$O/curl" <<EOS
#!/bin/sh
case "\$*" in
*api.github.com*) echo '"tag_name": "v9.9.9"' ;;
*" -o "*) while [ "\$1" != -o ]; do shift; done; printf 'echo "\$OLLAMA_VERSION" >$O/ov\n' >"\$2" ;;
esac
EOS
printf '#!/bin/sh\n[ "$1" = -n ] && shift\nexec "$@"\n' >"$O/sudo"
cat >"$O/systemctl" <<EOS
#!/bin/sh
case "\$1" in is-active) echo inactive ;; is-enabled) echo disabled ;; cat) exit 0 ;; *) echo "\$*" >>$O/systemctl.log ;; esac
EOS
chmod +x "$O"/*
PATH="$O:$PATH" IA_OUTILS=ollama OLLAMA_MAJ=oui "$ROOT/bibliotheque/outils-ia/outils-ia.sh" >/dev/null 2>&1; rc=$?
check "ollama : mise a jour appliquee (version fixee)" eq "$rc/$(cat "$O/ov")" "0/9.9.9"
check "ollama : service remis desactive et arrete" eq "$(tr '\n' ';' <"$O/systemctl.log")" "disable ollama;stop ollama;"
echo 1.0.0 >"$O/ov"
PATH="$O:$PATH" IA_OUTILS=ollama "$ROOT/bibliotheque/outils-ia/outils-ia.sh" >/dev/null 2>&1
check "ollama : OLLAMA_MAJ par defaut = signaler seulement" eq "$(cat "$O/ov")" "1.0.0"

echo "dns : controle en lecture seule (bouchons dig, ip, sudo, wg)"
D="$TMP/dns"; mkdir -p "$D/bin"
CLE_FACTICE="FAKEPUBKEYfakepubkeyfakepubkeyfakepubkey123="
cat >"$D/bin/ip" <<'EOS'
#!/usr/bin/env bash
echo "ip $*" >>"$FAKE_LOG"
[ "${FAKE_IP_HANG:-non}" = oui ] && exec sleep 30
case " ${FAKE_IFACE_ABSENTE:-} " in *" ${*: -1} "*) echo "Device does not exist." >&2; exit 1 ;; esac
echo "5: ${*: -1}: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1420"
EOS
cat >"$D/bin/wg" <<'EOS'
#!/usr/bin/env bash
echo "wg $*" >>"$FAKE_LOG"
[ "${FAKE_WG_HANG:-non}" = oui ] && exec sleep 30
if [ -n "${FAKE_TS_BRUT:-}" ]; then printf '%s\t%s\n' "$FAKE_KEY" "$FAKE_TS_BRUT"; exit 0; fi
age="${FAKE_HS_AGE:-10}"
if [ "$age" = jamais ]; then ts=0; else ts=$(( $(date +%s) - age )); fi
printf '%s\t%s\n' "$FAKE_KEY" "$ts"
# Second pair (cle differente) : le plus recent des pairs compte.
[ -n "${FAKE_HS_AGE2:-}" ] && printf '%s\t%s\n' "${FAKE_KEY}PAIR2" "$(( $(date +%s) - FAKE_HS_AGE2 ))"
exit 0
EOS
cat >"$D/bin/sudo" <<'EOS'
#!/usr/bin/env bash
echo "sudo $*" >>"$FAKE_LOG"
[ "${FAKE_SUDO:-oui}" = oui ] || { echo "sudo: un mot de passe est requis" >&2; exit 1; }
[ "$1" = "-n" ] || exit 99
shift
exec "$@"
EOS
# dig : meme sortie que le vrai avec +noall +comments +answer (statut de
# l'en-tete, puis les enregistrements) ; FAKE_DIG_* : listes de « hote:port »
# (« [hote]:port » pour une IPv6, comme l'affichage du service ; DOWN, HANG, SERVFAIL, REFUSED, EMPTY = NOERROR sans reponse), FAKE_NX,
# FAKE_BLOQUE (127.0.0.1) et FAKE_ZERO (0.0.0.0) : listes de noms.
cat >"$D/bin/dig" <<'EOS'
#!/usr/bin/env bash
echo "dig $*" >>"$FAKE_LOG"
srv="" port=53 name="" next=""
for a in "$@"; do
	if [ -n "$next" ]; then
		case "$next" in port) port="$a" ;; nom) name="$a" ;; esac
		next=""; continue
	fi
	case "$a" in
	@*) srv="${a#@}" ;;
	-p) next=port ;;
	-q) next=nom ;;
	-t) next=type ;;
	esac
done
case "$srv" in *:*) ep="[$srv]:$port" ;; *) ep="$srv:$port" ;; esac
entete() { printf ';; ->>HEADER<<- opcode: QUERY, status: %s, id: 4242\n;; flags: qr rd ra; QUERY: 1, ANSWER: %s, AUTHORITY: 0, ADDITIONAL: 1\n\n' "$1" "$2"; }
case " ${FAKE_DIG_HANG:-} " in *" $ep "*) exec sleep 30 ;; esac
case " ${FAKE_DIG_DOWN:-} " in *" $ep "*) echo ";; communications error to $ep: timed out"; exit 9 ;; esac
case " ${FAKE_DIG_SERVFAIL:-} " in *" $ep "*) entete SERVFAIL 0; exit 0 ;; esac
case " ${FAKE_DIG_REFUSED:-} " in *" $ep "*) entete REFUSED 0; exit 0 ;; esac
case " ${FAKE_DIG_EMPTY:-} " in *" $ep "*) entete NOERROR 0; exit 0 ;; esac
case " ${FAKE_NX:-} " in *" $name "*) entete NXDOMAIN 0; exit 0 ;; esac
entete NOERROR 2
case " ${FAKE_BLOQUE:-} " in *" $name "*) echo "$name. 300 IN A 127.0.0.1"; exit 0 ;; esac
case " ${FAKE_ZERO:-} " in *" $name "*) echo "$name. 300 IN A 0.0.0.0"; exit 0 ;; esac
echo "$name. 300 IN CNAME cible.example."
echo "cible.example. 300 IN A 198.51.100.7"
EOS
chmod +x "$D/bin"/*
LOGDNS="$LOG_DIR/dns.log"
# lancer_dns "<reglages de local.conf>" [VAR=val...] : OUT, RC, journal et appels.
lancer_dns() {
	local reglages="$1"; shift
	printf '%s\n' "$reglages" >"$D/conf"
	: >"$D/calls.log"; rm -f "$LOGDNS"
	OUT="$(env PATH="$D/bin:$PATH" ACMECHANIC_CONF_SYSTEME="$D/conf" FAKE_LOG="$D/calls.log" \
		FAKE_KEY="$CLE_FACTICE" "$@" "$ROOT/bibliotheque/dns/dns.sh" 2>&1)"
	RC=$?
	JOURNAL="$(cat "$LOGDNS" 2>/dev/null)"
}
dans_journal() { grep -qF -- "$1" <<<"$JOURNAL"; }
appels() { grep -c -- "$1" "$D/calls.log"; }
BASE_DNS='DNS_DELAI=1; DNS_WG_INTERFACES=(wg0); DNS_RESOLVEURS=("192.0.2.53:5335" "192.0.2.54"); DNS_BLOCAGE_DOMAINES=(bloque.example)'

lancer_dns ''
check "dns : sans reglage, code 0" eq "$RC" "0"
check "dns : sans reglage, message clair" dans_journal "aucun reglage"
check "dns : sans reglage, rien n'est lance" eq "$(wc -l <"$D/calls.log")" "0"
# Une chaine vide dans un tableau est ignoree, sans echec.
lancer_dns 'DNS_WG_INTERFACES=(""); DNS_RESOLVEURS=(""); DNS_BLOCAGE_DOMAINES=("")'
check "dns : chaines vides ignorees, comme sans reglage" eq "$RC/$(wc -l <"$D/calls.log")" "0/0"
check "dns : chaines vides ignorees, message clair" dans_journal "aucun reglage"
lancer_dns 'DNS_DELAI=1; DNS_WG_INTERFACES=("" wg0); DNS_RESOLVEURS=("" 192.0.2.53); DNS_BLOCAGE_DOMAINES=("" bloque.example)'
check "dns : chaines vides ignorees entre de vraies valeurs" eq "$RC/$(appels '^ip')/$(appels '^dig')" "0/1/2"

lancer_dns "$BASE_DNS"
check "dns : tout va bien, code 0" eq "$RC" "0"
check "dns : tout va bien, tunnel actif dit" dans_journal "tunnel wg0 actif"
check "dns : dig : -r en premier, puis -q <nom>" eq "$(grep -c '^dig -r -q [^ ]* @' "$D/calls.log")/$(appels '^dig')" "3/3"
check "dns : adresse sans port : 53 par defaut" eq "$(appels '^dig -r -q example.com @192.0.2.54 -p 53 ')" "1"
check "dns : domaine de reference par defaut" grep -q '^dig -r -q example.com @192.0.2.53 -p 5335 ' "$D/calls.log"
check "dns : aucune cle WireGuard affichee ni journalisee" not grep -qF "FAKEPUBKEY" <<<"$OUT$JOURNAL"
check "dns : sudo seulement -n wg show <iface> latest-handshakes" \
	eq "$(grep '^sudo' "$D/calls.log" | sort -u)" "sudo -n wg show wg0 latest-handshakes"
check "dns : wg seulement en lecture (show)" eq "$(grep '^wg' "$D/calls.log" | grep -vc '^wg show ')" "0"
check "dns : seuls dig, ip, sudo, wg sont appeles" \
	eq "$(awk '{print $1}' "$D/calls.log" | sort -u | tr '\n' ' ')" "dig ip sudo wg "

lancer_dns "$BASE_DNS; DNS_DOMAINE_REFERENCE=ref.example"
check "dns : domaine de reference regle" grep -q '^dig -r -q ref.example @192.0.2.54 -p 53 ' "$D/calls.log"

lancer_dns "$BASE_DNS" FAKE_IFACE_ABSENTE=wg0
check "dns : interface absente, etape en echec" not test "$RC" -eq 0
check "dns : interface absente, message" dans_journal "tunnel wg0 : interface absente"
check "dns : interface absente, pas de sudo" eq "$(appels '^sudo')" "0"
lancer_dns "$BASE_DNS" FAKE_IP_HANG=oui
check "dns : ip bloque : delai, pas interface absente" eq "$(dans_journal "en verifiant l'interface" && echo delai)/$(dans_journal "interface absente" && echo absente)" "delai/"

lancer_dns "$BASE_DNS" FAKE_HS_AGE=900
check "dns : handshake trop ancien, echec" not test "$RC" -eq 0
check "dns : handshake trop ancien, age dit (900 s, a la seconde pres)" dans_journal "dernier handshake il y a 90"
lancer_dns "$BASE_DNS; DNS_HANDSHAKE_MAX=1000" FAKE_HS_AGE=900
check "dns : DNS_HANDSHAKE_MAX releve, handshake accepte" eq "$RC" "0"
lancer_dns "$BASE_DNS" FAKE_HS_AGE=jamais
check "dns : aucun handshake, echec" dans_journal "aucun handshake enregistre"
# Horodatage du futur : petite derive tolere (5 s), au-dela echec.
lancer_dns "$BASE_DNS" FAKE_HS_AGE=-3
check "dns : handshake 3 s dans le futur : derive toleree" eq "$RC" "0"
lancer_dns "$BASE_DNS" FAKE_HS_AGE=-60
check "dns : handshake dans le futur : echec" not test "$RC" -eq 0
check "dns : handshake dans le futur : horloge a verifier" dans_journal "handshake date du futur"
check "dns : handshake dans le futur : message horloge" dans_journal "horloge a verifier"
# Horodatage a plus de 10 chiffres : ignore.
lancer_dns "$BASE_DNS" FAKE_TS_BRUT=99999999999
check "dns : horodatage de 11 chiffres ignore" dans_journal "aucun handshake enregistre"
# Plusieurs pairs : le plus recent compte, dans les deux ordres.
lancer_dns "$BASE_DNS" FAKE_HS_AGE=900 FAKE_HS_AGE2=10
check "dns : deux pairs, le plus recent (second) compte" eq "$RC" "0"
lancer_dns "$BASE_DNS" FAKE_HS_AGE=10 FAKE_HS_AGE2=900
check "dns : deux pairs, le plus recent (premier) compte" eq "$RC" "0"
lancer_dns "$BASE_DNS" FAKE_HS_AGE=900 FAKE_HS_AGE2=800
check "dns : deux pairs anciens : echec, age du plus recent (800 s)" dans_journal "dernier handshake il y a 80"
check "dns : deux pairs : aucune cle affichee ni journalisee" not grep -qF "FAKEPUBKEY" <<<"$OUT$JOURNAL"

lancer_dns "$BASE_DNS" FAKE_SUDO=non
check "dns : sudo sans mot de passe indisponible, echec propre" dans_journal "sudo -n indisponible"
check "dns : sudo indisponible, code non nul" not test "$RC" -eq 0
check "dns : sudo indisponible, les autres controles tournent" eq "$(appels '^dig')" "3"

lancer_dns "$BASE_DNS" FAKE_WG_HANG=oui
check "dns : wg bloque, coupe par le delai, echec" dans_journal "delai depasse"

lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.54" FAKE_DIG_DOWN="192.0.2.53:5335"
check "dns : resolveur muet, echec nomme" dans_journal "resolveur 192.0.2.53:5335 : pas de reponse pour example.com"
check "dns : resolveur muet, code 1" eq "$RC" "1"
lancer_dns "$BASE_DNS" FAKE_DIG_DOWN="192.0.2.53:5335"
check "dns : resolveur muet aussi resolveur de blocage : blocage non verifiable, 2 echecs" eq "$RC" "2"
lancer_dns "$BASE_DNS" FAKE_DIG_EMPTY="192.0.2.54:53"
check "dns : resolveur qui repond vide, echec" dans_journal "resolveur 192.0.2.54:53 : pas de reponse"
lancer_dns "$BASE_DNS" FAKE_DIG_HANG="192.0.2.53:5335"
check "dns : dig bloque, coupe par le delai, echec nomme" dans_journal "resolveur 192.0.2.53:5335 : pas de reponse"
# Un resolveur qui repond SERVFAIL ou REFUSED ne repond pas ; un domaine de
# reference NXDOMAIN ou ne rendant que 127.0.0.1 / 0.0.0.0 non plus.
for st in SERVFAIL REFUSED; do
	lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.54" FAKE_DIG_$st="192.0.2.53:5335"
	check "dns : resolveur $st, echec avec le statut" dans_journal "resolveur 192.0.2.53:5335 : pas de reponse pour example.com (statut $st"
	check "dns : resolveur $st, un seul echec" eq "$RC" "1"
done
lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.54" FAKE_NX=example.com
check "dns : domaine de reference NXDOMAIN, echec" eq "$RC" "2"
lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.54" FAKE_BLOQUE=example.com
check "dns : reference resolue en 127.0.0.1 seulement, echec" eq "$RC" "2"
lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.54" FAKE_ZERO=example.com
check "dns : reference resolue en 0.0.0.0 seulement, echec" eq "$RC" "2"

lancer_dns "$BASE_DNS" FAKE_BLOQUE=bloque.example
check "dns : domaine resolu en 127.0.0.1, echec" dans_journal "bloque.example resout en 127.0.0.1"
check "dns : domaine resolu en 127.0.0.1, code 1" eq "$RC" "1"
lancer_dns "$BASE_DNS" FAKE_NX=bloque.example
check "dns : NXDOMAIN est une reponse, pas un blocage" eq "$RC" "0"
check "dns : blocage interroge le premier resolveur par defaut" grep -q '^dig -r -q bloque.example @192.0.2.53 -p 5335 ' "$D/calls.log"
# SERVFAIL / REFUSED / panne du resolveur de blocage : verification impossible.
for st in SERVFAIL REFUSED; do
	lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.55" FAKE_DIG_$st="192.0.2.55:53"
	check "dns : blocage, resolveur $st : verification impossible" dans_journal "bloque.example : verification impossible (resolveur 192.0.2.55:53 : statut $st"
	check "dns : blocage, resolveur $st : echec" eq "$RC" "1"
done
lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.55" FAKE_DIG_DOWN="192.0.2.55:53"
check "dns : blocage, resolveur en panne : verification impossible" dans_journal "bloque.example : verification impossible (resolveur 192.0.2.55:53 : statut aucun)"
lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=192.0.2.54" FAKE_BLOQUE=bloque.example
check "dns : DNS_BLOCAGE_RESOLVEUR choisi" grep -q '^dig -r -q bloque.example @192.0.2.54 -p 53 ' "$D/calls.log"
lancer_dns 'DNS_DELAI=1; DNS_BLOCAGE_DOMAINES=(bloque.example)'
check "dns : blocage sans resolveur, ignore avec raison" dans_journal "aucun resolveur"
check "dns : blocage sans resolveur, code 0" eq "$RC" "0"

lancer_dns "$BASE_DNS" FAKE_IFACE_ABSENTE=wg0 FAKE_DIG_DOWN="192.0.2.53:5335" FAKE_BLOQUE=bloque.example
check "dns : trois pannes, code 3" eq "$RC" "3"

# Reglages invalides : refus avant usage (aucune commande lancee pour la
# valeur refusee), jamais d'evaluation, valeur citee avec printf %q.
rm -f "$D/pwned"
lancer_dns "DNS_DELAI=1; DNS_WG_INTERFACES=('wg0;touch $D/pwned' '\$(touch $D/pwned)' '-x' 'interface-trop-longue-16')"
check "dns : interface invalide, echec" not test "$RC" -eq 0
check "dns : interface invalide, reglage nomme" dans_journal "reglage invalide : DNS_WG_INTERFACES"
check "dns : interface invalide, rien lance ni evalue" eq "$(wc -l <"$D/calls.log")/$(test -e "$D/pwned" && echo pwned)" "0/"
check "dns : 4 interfaces invalides, 4 echecs" eq "$RC" "4"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("a b" "192.0.2.1:99999" "192.0.2.1:0" "999.1.1.1" "-oDirect" "host:80:90" "é.example")'
check "dns : resolveurs invalides, tous refus, rien lance" eq "$RC/$(wc -l <"$D/calls.log")" "7/0"
check "dns : resolveur invalide, reglage nomme" dans_journal "reglage invalide : DNS_RESOLVEURS"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.1 resolveur.example:5353 resolveur.example)'
check "dns : resolveurs valides (IPv4, nom d'hote, port)" eq "$RC" "0"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.1); DNS_DOMAINE_REFERENCE="a b"'
check "dns : domaine de reference invalide, refuse, rien lance" eq "$RC/$(appels '^dig')" "1/0"
check "dns : domaine de reference invalide, reglage nomme" dans_journal "reglage invalide : DNS_DOMAINE_REFERENCE"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.1); DNS_BLOCAGE_DOMAINES=("-x.example" "a_b.example" "x..example")'
check "dns : domaines de blocage invalides, refuses" eq "$RC" "3"
check "dns : domaine de blocage invalide, reglage nomme" dans_journal "reglage invalide : DNS_BLOCAGE_DOMAINES"
# DNS_BLOCAGE_RESOLVEUR invalide : validation avec les reglages uniques,
# arret en echec, rien lance.
lancer_dns "$BASE_DNS; DNS_BLOCAGE_RESOLVEUR=\"a b\""
check "dns : resolveur de blocage invalide, arret en echec, rien lance" eq "$RC/$(wc -l <"$D/calls.log")" "1/0"
check "dns : resolveur de blocage invalide, reglage nomme" dans_journal "reglage invalide : DNS_BLOCAGE_RESOLVEUR"
check "dns : resolveur de blocage invalide, pas de message trompeur" not dans_journal "aucun resolveur"
for v in 'DNS_DELAI=0' 'DNS_DELAI=abc' 'DNS_DELAI=61' 'DNS_HANDSHAKE_MAX=-5' 'DNS_HANDSHAKE_MAX=1e3'; do
	lancer_dns "DNS_RESOLVEURS=(192.0.2.1); DNS_DELAI=1; $v"
	check "dns : $v refuse, rien lance" eq "$RC/$(wc -l <"$D/calls.log")" "1/0"
	check "dns : $v refuse, reglage nomme" dans_journal "reglage invalide : ${v%%=*}"
done
lancer_dns 'DNS_RESOLVEURS=(192.0.2.1); DNS_DELAI=60'
check "dns : DNS_DELAI=60 accepte" eq "$RC" "0"
# Plages de caracteres : jamais selon la locale (accent refuse sous fr_FR.UTF-8).
if locale -a 2>/dev/null | grep -qix 'fr_FR.utf-\?8'; then
	lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("é.example")' LC_ALL=fr_FR.UTF-8
	check "dns : accent refuse (resolveur) sous fr_FR.UTF-8" eq "$RC/$(wc -l <"$D/calls.log")" "1/0"
	lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.1); DNS_DOMAINE_REFERENCE="é.example"' LC_ALL=fr_FR.UTF-8
	check "dns : accent refuse (domaine de reference) sous fr_FR.UTF-8" eq "$RC/$(wc -l <"$D/calls.log")" "1/0"
	lancer_dns 'DNS_DELAI=1; DNS_WG_INTERFACES=("é")' LC_ALL=fr_FR.UTF-8
	check "dns : accent refuse (interface) sous fr_FR.UTF-8" eq "$RC/$(wc -l <"$D/calls.log")" "1/0"
fi
lancer_dns "$BASE_DNS; DNS_RESOLVEURS=(192.0.2.53 \"x y\")"
check "dns : un reglage invalide n'empeche pas les autres controles" eq "$RC/$(appels '^ip')" "1/1"

# --- IPv6 : « adresse » (port 53) ou « [adresse]:port » ; IPv4 embarquee refusee ---
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(2001:db8::53)'
check "dns : IPv6 sans crochets, port 53, code 0" eq "$RC" "0"
check "dns : IPv6 : dig @<ipv6> sans crochets, -p 53" eq "$(appels '^dig -r -q example.com @2001:db8::53 -p 53 ')" "1"
check "dns : IPv6 : affichage [adresse]:port" dans_journal "resolveur [2001:db8::53]:53 repond pour example.com"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("[2001:db8::53]:5335")'
check "dns : IPv6 entre crochets avec port, code 0" eq "$RC" "0"
check "dns : IPv6 avec port : dig @<ipv6> -p 5335, sans crochets" eq "$(appels '^dig -r -q example.com @2001:db8::53 -p 5335 ')/$(appels '@\[')" "1/0"
check "dns : IPv6 avec port : affichage [adresse]:port" dans_journal "resolveur [2001:db8::53]:5335 repond"
# Crochets oublies : le port est lu comme un groupe (inherent a la notation, dit dans la doc).
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(2001:db8::53:5335)'
check "dns : IPv6 sans crochets : le dernier groupe n'est pas un port" eq "$(appels '^dig -r -q example.com @2001:db8::53:5335 -p 53 ')" "1"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("[2001:db8::53]")'
check "dns : [IPv6] sans port : 53" eq "$RC/$(appels '^dig -r -q example.com @2001:db8::53 -p 53 ')" "0/1"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("[2001:db8::53]:05335")'
check "dns : port IPv6 normalise (zeros de tete)" eq "$RC/$(appels ' -p 5335 ')" "0/1"
for v in 2001:db8:0:0:0:0:0:53 2001:db8:: ::2001:db8 2001:db8:1:2:3:4::5 2001:DB8::53 ::; do
	lancer_dns "DNS_DELAI=1; DNS_RESOLVEURS=($v)"
	check "dns : IPv6 valide $v" eq "$RC/$(appels '^dig')" "0/1"
done
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.1 2001:db8::53 "[2001:db8::54]:5353" resolveur.example:53)'
check "dns : liste mixte IPv4, IPv6, nom d'hote" eq "$RC/$(appels '^dig')" "0/4"
# Valeurs refusees : rien lance, rien evalue, valeur citee avec printf %q.
rm -f "$D/pwned"
for v in 2001:db8:12345::1 2001:db8::1::2 1:2:3:4:5:6:7:8:9 1:2:3:4:5:6:7 1:2:3:4::5:6:7:8 \
	'[2001:db8::53' '2001:db8::53]:5335' '[2001:db8::53]:0' '[2001:db8::53]:65536' '[2001:db8::53]:' \
	'[2001:db8::53]:5335:1' '[2001:db8::53]x' '[2001:db8::53]:abc' 2001:db8::53%eth0 '[2001:db8::53%eth0]:53' \
	:2001:db8::1 2001:db8::1: 2001:db8:::1 ::ffff:192.0.2.1 '[::ffff:192.0.2.1]:53' 2001:db8::g \
	'[]:53' '[[2001:db8::53]]:53' '[192.0.2.1]:53' '[resolveur.example]:53' 2001:db8::53:5335:99999 \
	"2001:db8::53;touch $D/pwned" "\$(touch $D/pwned)::1" '-oDirect::1' $'2001:db8::53\n::1' '[2001:db8::53]:53 -x' \
	"[2001:db8::53]:53;touch $D/pwned"; do
	printf -v q '%q' "$v"
	lancer_dns "DNS_DELAI=1; DNS_RESOLVEURS=($q)"
	check "dns : IPv6 refusee ${v:0:30}" eq "$RC/$(wc -l <"$D/calls.log")/$(test -e "$D/pwned" && echo pwned)" "1/0/"
done
check "dns : IPv6 refusee, reglage nomme" dans_journal "reglage invalide : DNS_RESOLVEURS"
check "dns : IPv6 refusee, format attendu cite" dans_journal "[adresse]:port"

# IPv6 muette = echec, nomme au format [adresse]:port.
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(2001:db8::53)' FAKE_DIG_DOWN="[2001:db8::53]:53"
check "dns : IPv6 muette, echec" eq "$RC" "1"
check "dns : IPv6 muette, nommee [adresse]:port" dans_journal "resolveur [2001:db8::53]:53 : pas de reponse pour example.com"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("[2001:db8::53]:5335")' FAKE_DIG_HANG="[2001:db8::53]:5335"
check "dns : IPv6 qui ne repond pas (dig bloque), echec" eq "$RC" "1"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(2001:db8::53)' FAKE_DIG_SERVFAIL="[2001:db8::53]:53"
check "dns : IPv6 SERVFAIL, echec avec statut" dans_journal "resolveur [2001:db8::53]:53 : pas de reponse pour example.com (statut SERVFAIL"

# Blocage par un resolveur IPv6.
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.54); DNS_BLOCAGE_DOMAINES=(bloque.example); DNS_BLOCAGE_RESOLVEUR=2001:db8::54' FAKE_BLOQUE=bloque.example
check "dns : blocage via IPv6, detecte (code 1)" eq "$RC" "1"
check "dns : blocage via IPv6, dig @<ipv6> -p 53" grep -q '^dig -r -q bloque.example @2001:db8::54 -p 53 ' "$D/calls.log"
check "dns : blocage via IPv6, affichage [adresse]:port" dans_journal "bloque.example resout en 127.0.0.1 (via [2001:db8::54]:53)"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.54); DNS_BLOCAGE_DOMAINES=(bloque.example); DNS_BLOCAGE_RESOLVEUR="[2001:db8::54]:5353"'
check "dns : blocage via [IPv6]:port, rien de bloque, code 0" eq "$RC/$(appels '^dig -r -q bloque.example @2001:db8::54 -p 5353 ')" "0/1"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.54); DNS_BLOCAGE_DOMAINES=(bloque.example); DNS_BLOCAGE_RESOLVEUR=2001:db8::54' FAKE_DIG_DOWN="[2001:db8::54]:53"
check "dns : blocage via IPv6 muette : verification impossible" dans_journal "bloque.example : verification impossible (resolveur [2001:db8::54]:53 : statut aucun)"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=("[2001:db8::53]:5335" 192.0.2.54); DNS_BLOCAGE_DOMAINES=(bloque.example)' FAKE_BLOQUE=bloque.example
check "dns : blocage par defaut : premier resolveur IPv6" eq "$RC/$(appels '^dig -r -q bloque.example @2001:db8::53 -p 5335 ')" "1/1"
lancer_dns 'DNS_DELAI=1; DNS_RESOLVEURS=(192.0.2.54); DNS_BLOCAGE_DOMAINES=(bloque.example); DNS_BLOCAGE_RESOLVEUR="2001:db8::1::2"'
check "dns : resolveur de blocage IPv6 invalide, arret en echec, rien lance" eq "$RC/$(wc -l <"$D/calls.log")" "1/0"
check "dns : resolveur de blocage IPv6 invalide, reglage nomme" dans_journal "reglage invalide : DNS_BLOCAGE_RESOLVEUR"

echo "session-graphique (depot git + correctifs)"
N="$TMP/nwg"; mkdir -p "$N"
nouveau_depot demo-outil
git -C "$G/demo-outil.src" tag v1.0
( cd "$G/demo-outil.src" && git checkout -q -b correctif-a && echo a >f && git commit -qam a &&
	git checkout -q main && git checkout -q -b correctif-b && echo b >f && git commit -qam b && git checkout -q main )
git -C "$G/demo-outil.src" push -q origin correctif-a correctif-b --tags
git -C "$G/demo-outil" fetch -q origin 'refs/heads/correctif-*:refs/heads/correctif-*' --tags
cat >"$N/local.conf" <<EOS
SESSION_GRAPHIQUE_PIP_GIT=(demo-outil)
DEMO_OUTIL_SRC="$G/demo-outil"
DEMO_OUTIL_CORRECTIFS=(correctif-a correctif-b)
EOS
cp -r "$ROOT/lib" "$ROOT/config.sh" "$ROOT/locale" "$N/"; mkdir -p "$N/bibliotheque"; cp -r "$ROOT/bibliotheque/session-graphique" "$N/bibliotheque/"
env -u ACMECHANIC_HOME SESSION_GRAPHIQUE_ETAT="$N/etat" "$N/bibliotheque/session-graphique/session-graphique.sh" >/dev/null 2>&1; rc=$?
out="$(cat "$LOG_DIR/session-graphique.log")"
check "session-graphique : code 0" eq "$rc" "0"
check "session-graphique : conflit de correctifs => point d'attention, rien d'installe" grep -q "correctif-b ne s'applique plus sur v1.0" <<<"$out"
check "session-graphique : dossier jetable supprime" eq "$(git -C "$G/demo-outil" worktree list | wc -l)" "1"
sed -i 's/^SESSION_GRAPHIQUE_PIP_GIT=/BUREAU_PIP_GIT=/' "$N/local.conf"; : >"$LOG_DIR/session-graphique.log"
env -u ACMECHANIC_HOME SESSION_GRAPHIQUE_ETAT="$N/etat" "$N/bibliotheque/session-graphique/session-graphique.sh" >/dev/null 2>&1
check "session-graphique : ancien reglage BUREAU_PIP_GIT encore lu" grep -q "correctif-b ne s'applique plus sur v1.0" "$LOG_DIR/session-graphique.log"

echo "configuration"
mkdir -p "$TMP/home"
cp "$ROOT/config.sh" "$TMP/home/"
echo 'DELAI_SERVICE=42; SERVICES_CONNUS=(demo)' >"$TMP/home/local.conf"
val="$(env -u BACKUP_ROOT ACMECHANIC_HOME="$TMP/home" bash -c \
	'source "$ACMECHANIC_HOME/config.sh"; echo "$DELAI_SERVICE ${SERVICES_CONNUS[*]} $DELAI_SYSTEME"')"
check "local.conf surcharge les defauts" eq "$val" "42 demo 1800"
val="$(ACMECHANIC_HOME="$ROOT" bash -c 'source "$ACMECHANIC_HOME/config.sh"; config_service x type')"
check "config_service par defaut : vide" eq "$val" ""
# Fichier systeme : celui de ACMECHANIC_CONF_SYSTEME, lu avant local.conf.
echo 'DELAI_SYSTEME=77; DELAI_SERVICE=99' >"$TMP/conf-systeme"
val="$(ACMECHANIC_CONF_SYSTEME="$TMP/conf-systeme" ACMECHANIC_HOME="$TMP/home" bash -c \
	'source "$ACMECHANIC_HOME/config.sh"; echo "$DELAI_SERVICE $DELAI_SYSTEME"')"
check "fichier systeme : ACMECHANIC_CONF_SYSTEME lu, local.conf prime" eq "$val" "42 77"

echo "affichage (lib/tableau.sh)"
# shellcheck source=../lib/tableau.sh
source "$ROOT/lib/tableau.sh"
_tableau_disposition 4 24 80
check "80x24, 4 services : 1 colonne, 6 lignes minimum, ascenseur" eq "$_NCOL/$_NRANG/$_K/$_DEFIL" "1/4/6/oui"
ACMECHANIC_LIGNES_MIN=2 _tableau_disposition 4 24 80
check "ACMECHANIC_LIGNES_MIN=2 : tout tient" eq "$_K/$_DEFIL" "3/non"
_tableau_disposition 9 50 200
check "200x50, 9 services : 3 colonnes, detail plafonne a 12" eq "$_NCOL/$_NRANG/$_K/$_DEFIL" "3/3/12/non"
_DEFIL_AUTO=12 _DEFIL_VUE=10 _DEFIL_MAN=""
_tableau_touche "[<65;40;12M"
check "molette vers le bas : +3 lignes depuis la position automatique" eq "$_DEFIL_MAN" "15"
_tableau_touche "[<64;40;12M"; _tableau_touche "[<64;40;12M"
check "molette vers le haut : -3 lignes par cran" eq "$_DEFIL_MAN" "9"
_tableau_touche "[5~"
check "Page precedente : une hauteur d'ecran" eq "$_DEFIL_MAN" "-1"
_tableau_touche "[F"
check "Fin : retour au suivi automatique" eq "$_DEFIL_MAN" ""
_tableau_touche "[<35;1;1M"
check "mouvement de souris sans bouton : ignore" eq "$_DEFIL_MAN" ""
D_ANT="$TMP/anticipe"; mkdir -p "$D_ANT"
printf '\x1fETAPE\x1fAnticipé pendant les services : nala update\nFetched 42 kB\n' >"$D_ANT/systeme.anticipe"
( TABLEAU_DOSSIER="$D_ANT" TABLEAU_SORTIES="$D_ANT" _K=4 _LARG=60 _BRUIT=""
  _tableau_cadre systeme 0; printf '%s\n' "${_CADRE_L[@]}" ) >"$TMP/cadre-anticipe" 2>&1
check "tache anticipee visible dans une case en attente" grep -q 'Fetched 42 kB' "$TMP/cadre-anticipe"
check "tache anticipee : son etape affichee" grep -q 'nala update' "$TMP/cadre-anticipe"
_tableau_cadrer "école" 8
check "cadrage en caracteres (accents)" eq "${#_CADRE}" "8"
_tableau_duree 125
check "duree 125 s" eq "$_DUREE" "2m05s"
_tableau_duree 42s
check "duree 42 s" eq "$_DUREE" "42s"

_version_diff "Hermes Agent v0.21.5+3851.g4569bb8 (2026.9.24)" "Hermes Agent v0.21.5+4533.g39faafb (2026.9.24)"
check "versions : partie commune (facon nala)" eq "$_VC" "Hermes Agent v0.21.5"
check "versions : partie qui change, avant" eq "$_VA" "+3851.g4569bb8 (2026.9.24)"
check "versions : partie qui change, apres" eq "$_VB" "+4533.g39faafb (2026.9.24)"
_version_diff "img:unstable (build 2026-09-21)" "img:unstable (build 2026-09-28)"
check "versions : date de build" eq "$_VA/$_VB" "21)/28)"
_version_diff "5.2.3" "5.2.10"
check "versions : dernier nombre seulement" eq "$_VC|$_VA|$_VB" "5.2.|3|10"
printf 'lent 300\nrapide 5\nmoyen 40\n' >"$TMP/durees"
check "ordre des cadres : du plus rapide au plus lent, inconnus a la fin" \
	eq "$(tableau_ordonner "$TMP/durees" lent inconnu rapide moyen | tr '\n' ' ')" "rapide moyen lent inconnu "
mkdir -p "$TMP/etat"; echo "MAJ|12s" >"$TMP/etat/lent.fin"; echo "IGNORE|-" >"$TMP/etat/moyen.fin"
TABLEAU_DOSSIER="$TMP/etat" tableau_memoriser_durees "$TMP/durees"
check "durees memorisees (mesuree, gardee, ignoree)" eq "$(tr '\n' ' ' <"$TMP/durees")" "lent 12 moyen 40 rapide 5 "

echo "langues (lib/i18n.sh, locale/)"
cles() { bash -c 'declare -A MSG=(); source "$1"; printf "%s\n" "${!MSG[@]}" | sort' _ "$1"; }
for c in "$ROOT"/locale/*.sh; do
	[ "$(basename "$c")" = fr.sh ] && continue
	check "locale/$(basename "$c") : memes cles que fr.sh" eq "$(cles "$c" | tr '\n' ' ')" "$(cles "$ROOT/locale/fr.sh" | tr '\n' ' ')"
done
check "anglais par defaut sous LANG=C" eq "$(env -u ACMECHANIC_LANGUE LC_ALL=C bash -c 'source "$1/lib/i18n.sh"; t fin_ok' _ "$ROOT")" "Curtain! Everything's shipshape."
check "ACMECHANIC_LANGUE=fr" eq "$(ACMECHANIC_LANGUE=fr bash -c 'source "$1/lib/i18n.sh"; t fin_echec 2' _ "$ROOT")" "Patatras ! 2 étape(s) en échec."
check "langue sans catalogue : anglais" eq "$(ACMECHANIC_LANGUE=de bash -c 'source "$1/lib/i18n.sh"; echo "$I18N_LANGUE"' _ "$ROOT")" "en"

echo "themes (locale/themes)"
for d in "$ROOT"/locale/themes/*/; do
	th="$(basename "$d")"
	n="$(bash -c 'source "$1/style.sh"; echo "${#THEME_ARC[@]}/${#THEME_ICONE}"' _ "$d" 2>/dev/null)"
	check "theme $th : style (10 couleurs, une icone)" eq "$n" "10/1"
	for c in fr en; do
		check "theme $th : $c.sh present" test -r "$d/$c.sh"
		extra="$(comm -23 <(cles "$d/$c.sh") <(cles "$ROOT/locale/fr.sh"))"
		check "theme $th/$c : seulement des cles connues" eq "$extra" ""
		check "theme $th/$c : %d garde dans fin_echec" grep -q 'fin_echec\]=".*%d' "$d/$c.sh"
	done
done
check "theme applique par-dessus la langue" eq "$(ACMECHANIC_LANGUE=fr ACMECHANIC_THEME=godzilla bash -c 'source "$1/lib/i18n.sh"; echo "${MSG[bruit_maj]}|${MSG[journal]}|${#THEME_ARC[@]}"' _ "$ROOT")" "Souffle atomique !|Journal complet : %s|10"
check "theme inconnu : sans effet" eq "$(ACMECHANIC_LANGUE=fr ACMECHANIC_THEME=nimporte bash -c 'source "$1/lib/i18n.sh"; t fin_ok' _ "$ROOT")" "Rideau ! Tout est en ordre."
check "--themes liste les themes" grep -q 'enterprise' <("$ROOT/acmechanic.sh" --themes)
out="$(for i in $(seq 1 40); do ACMECHANIC_LANGUE=fr ACMECHANIC_THEME=hasard bash -c 'source "$1/lib/i18n.sh"; echo "$ACMECHANIC_THEME"' _ "$ROOT"; done | sort -u)"
check "theme au hasard : plusieurs themes tires" test "$(wc -l <<<"$out")" -ge 3
check "theme au hasard : seulement des themes existants" eq "$(grep -vxF -f <(ACMECHANIC_THEME='' bash -c 'source "$1/lib/i18n.sh"; i18n_themes' _ "$ROOT") <<<"$out")" ""
check "theme au hasard : tirage stable (rechargement)" eq "$(ACMECHANIC_LANGUE=fr ACMECHANIC_THEME=hasard bash -c 'source "$1/lib/i18n.sh"; a=$ACMECHANIC_THEME; i18n_charger; i18n_charger; [ "$a" = "$ACMECHANIC_THEME" ] && echo stable' _ "$ROOT")" "stable"
out="$(for i in $(seq 1 30); do ACMECHANIC_LANGUE=hasard bash -c 'source "$1/lib/i18n.sh"; echo "$I18N_LANGUE"' _ "$ROOT"; done | sort -u | tr '\n' ' ')"
check "langue au hasard : fr et en tirees" eq "$out" "en fr "

echo "points d'attention"
out="$(bash -c '
	SERVICE_NAME=att; source "$ACMECHANIC_HOME/lib/common.sh"
	export ACMECHANIC_ATTENTION_FICHIER="'"$TMP"'/att"
	point_attention "EEPROM a mettre a jour" "sudo rpi-eeprom-update -a" "correctifs non appliques" "flash au prochain demarrage"
	cat "$ACMECHANIC_ATTENTION_FICHIER"
' 2>/dev/null | tail -1)"
check "point_attention : fichier partage (service, message, commande, pourquoi, attendu)" eq "$(tr '\037' '|' <<<"$out")" "att|EEPROM a mettre a jour|sudo rpi-eeprom-update -a|correctifs non appliques|flash au prochain demarrage"
out="$(bash -c 'SERVICE_NAME=att; source "$ACMECHANIC_HOME/lib/common.sh"; point_attention "A faire" "curl x | sh" >/dev/null; rapport_attention ""' 2>/dev/null)"
check "rapport_attention : message et commande" grep -q 'A faire' <<<"$out"
check "rapport_attention : commande avec | intacte" grep -qF 'curl x | sh' <<<"$out"
out="$(bash -c 'SERVICE_NAME=att; source "$ACMECHANIC_HOME/lib/common.sh"; point_attention "A faire" "cmd-x" "risque-y" "effet-z" >/dev/null; rapport_attention ""' 2>/dev/null)"
check "rapport_attention : commande seule, sans pourquoi ni attendu" \
	eq "$(grep -c 'cmd-x' <<<"$out")/$(grep -c 'risque-y\|effet-z' <<<"$out")" "1/0"

A="$TMP/actions"
{
	printf 'svc\x1fRedemarrage requis\x1fsudo reboot\n'
	printf 'svc\x1fA faire\x1ftouch %s/fait1\n' "$TMP"
	printf 'svc\x1fAutre\x1ftouch %s/fait2\n' "$TMP"
	printf 'svc\x1fDoublon\x1ftouch %s/fait1\n' "$TMP"
	printf 'svc\x1fSans commande\x1f\n'
} >"$A"
out="$(printf 'o\nn\nn\n' | ACMECHANIC_PROPOSER=force ACMECHANIC_LANGUE=fr bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; proposer_actions "$1"' _ "$A" 2>/dev/null)"
check "actions : acceptee => lancee" test -e "$TMP/fait1"
check "actions : refusee => rien" not test -e "$TMP/fait2"
check "actions : redemarrage propose en dernier" eq "$(grep -o 'Lancer « [^»]*»' <<<"$out" | tr '\n' ';')" "Lancer « touch $TMP/fait1 »;Lancer « touch $TMP/fait2 »;Lancer « sudo reboot »;"
out="$(ACMECHANIC_PROPOSER=oui bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; proposer_actions "$1"' _ "$A" </dev/null 2>&1)"
check "actions : rien demande hors terminal" eq "$out" ""
printf 'svc\x1fLent\x1ftouch %s/fait3\n' "$TMP" >"$A"
out="$(sleep 2 | ACMECHANIC_DELAI_REPONSE=1 ACMECHANIC_PROPOSER=force ACMECHANIC_LANGUE=fr bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; proposer_actions "$1"' _ "$A" 2>/dev/null)"
check "actions : delai ecoule => reponse par defaut (non)" not test -e "$TMP/fait3"
check "actions : delai ecoule annonce" grep -q 'Délai écoulé' <<<"$out"
check "actions : decompte affiche dans la question" grep -qF '[  1 s]' <<<"$out"
# Pourquoi et attendu : montres avant la question, sous l'en-tete
# (rang, service, constat) ; absents, aucune ligne vide a leur place.
{
	printf 'svc\x1fConstat-un\x1ftrue\x1fRisque-un\x1fEffet-un\n'
	printf 'svc\x1fConstat-deux\x1ftrue --deux\x1f\x1f\n'
	printf 'autre\x1fConstat-trois\x1ftrue\x1fRisque-trois\x1fEffet-trois\n'
} >"$A"
out="$(printf 'n\nn\n' | ACMECHANIC_DELAI_REPONSE=0 ACMECHANIC_PROPOSER=force ACMECHANIC_LANGUE=fr bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"; proposer_actions "$1"' _ "$A" 2>/dev/null)"
check "actions : en-tete avec rang, service et constat" grep -qF '1/2  svc — Constat-un' <<<"$out"
check "actions : pourquoi puis attendu, avant la question" \
	eq "$(grep -oE 'Pourquoi : Risque-un|Attendu  : Effet-un|Lancer « true »' <<<"$out" | tr '\n' ';')" \
	"Pourquoi : Risque-un;Attendu  : Effet-un;Lancer « true »;"
check "actions : meme commande, autre pourquoi => proposee une fois" not grep -q 'Constat-trois' <<<"$out"
check "actions : sans pourquoi ni attendu, rien a leur place" \
	eq "$(grep -A1 'Constat-deux' <<<"$out" | tail -1 | grep -c 'Lancer « true --deux »')" "1"

echo "sauvegardes (lib/backup.sh)"
out="$(bash -c '
	SERVICE_NAME=test
	source "$ACMECHANIC_HOME/lib/common.sh"
	source "$ACMECHANIC_HOME/lib/backup.sh"
	src="'"$TMP"'/src"; mkdir -p "$src/config"; echo secret-de-test >"$src/config/a.txt"
	BACKUP_GARDER=2
	for i in 1 2 3; do creer_sauvegarde demo "$src" config >/dev/null 2>&1 || exit 1; sleep 1; done
	n=$(find "$BACKUP_ROOT/demo" -name "demo_*.tar.gz" | wc -l)
	a=$(find "$BACKUP_ROOT/demo" -name "demo_*.tar.gz" | sort | tail -1)
	verifier_sauvegarde "$a" >/dev/null 2>&1 && echo "$n ok" || echo "$n ko"
')"
check "rotation (garder 2) + verification SHA-256" eq "$out" "2 ok"

echo "Docker : pulls et prune en parallele (incident du 07/10/2026)"
unset DELAI_VERROU_EXCLUSIF DELAI_VERROU_PARTAGE
# Les detenteurs du verrou posent un temoin SOUS le verrou : on attend
# le temoin (10 s au plus) plutot qu'un delai fixe (machine chargee).
ATTENDRE='attendre() {
	local i
	for i in $(seq 200); do [ -e "$1" ] && return 0; sleep 0.05; done
	echo "temoin absent : $1" >&2; exit 1
}'
rm -f "$TMP/tient" "$TMP/prune-lance" "$TMP/docker-reel"
out="$(bash -c "$ATTENDRE"'
	SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
	avec_verrou_images partage bash -c "touch \"\$1/tient\"; sleep 2; echo pull" _ "$1" &
	attendre "$1/tient"
	DELAI_VERROU_EXCLUSIF=30 avec_verrou_images exclusif echo prune
	wait
' _ "$TMP" 2>/dev/null)"
check "prune (exclusif) attend la fin du pull en cours (partage)" eq "$out" $'pull\nprune'
rm -f "$TMP/tient"
out="$(bash -c "$ATTENDRE"'
	SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
	t="$1"; docker() { echo "docker $*" >>"$t/docker-reel"; }   # jamais le vrai Docker
	avec_verrou_images partage bash -c "touch \"\$1/tient\"; sleep 2" _ "$1" &
	attendre "$1/tient"
	DELAI_VERROU_PARTAGE=0 avec_verrou_images partage true; echo "partage=$?"
	DELAI_VERROU_EXCLUSIF=0 avec_verrou_images exclusif touch "$1/prune-lance"; echo "exclusif=$?"
	DELAI_VERROU_EXCLUSIF=0 nettoyer_images; echo "prune-reporte=$?"
	wait
	DELAI_VERROU_EXCLUSIF=0 avec_verrou_images exclusif true; echo "libere=$?"
	avec_verrou_images partage bash -c "sleep 2 &"
	DELAI_VERROU_EXCLUSIF=0 avec_verrou_images exclusif true; echo "non-legue=$?"
	avec_verrou_images exclusive true; echo "mode=$?"
' _ "$TMP" 2>/dev/null)"
check "un second pull (partage) passe pendant un pull" grep -qx 'partage=0' <<<"$out"
check "un prune (exclusif) ne passe pas pendant un pull (code 75)" grep -qx 'exclusif=75' <<<"$out"
check "commande non lancee sans le verrou" not test -e "$TMP/prune-lance"
check "prune reporte sans echec quand des pulls tournent" grep -qx 'prune-reporte=0' <<<"$out"
check "prune reporte : Docker jamais appele" not test -e "$TMP/docker-reel"
check "verrou libere a la fin de la commande" grep -qx 'libere=0' <<<"$out"
check "verrou non legue aux processus laisses derriere (8>&-)" grep -qx 'non-legue=0' <<<"$out"
check "mode de verrou invalide refuse (code 2)" grep -qx 'mode=2' <<<"$out"
# Delais d'etape = attente du verrou + delai de l'operation (sinon
# run_etape couperait une etape qui attend encore le verrou).
out="$(DELAI_VERROU_PARTAGE=7 DELAI_PULL=100 bash -c 'SERVICE_NAME=t
	source "$ACMECHANIC_HOME/lib/common.sh"
	echo "$(delai_etape_pull) $(delai_etape_up) $(delai_etape_prune) $(delai_etape_prune 5)"
	DELAI_VERROU_EXCLUSIF=11; delai_etape_prune')"
check "delais d'etape : attente du verrou comprise" eq "$out" $'107 187 400 305\n311'
out="$(bash -c 'SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
	docker() { return 3; }; nettoyer_images 2>/dev/null; echo "rc=$?"')"
check "prune en echec (verrou obtenu) : code de Docker remonte" eq "$out" "rc=3"
# Bouchons : conteneur actif sur une autre image que celle du tag cible
# (changement de tag), registre joignable. etat_verrou : vu de dehors.
MSD_BOUCHONS="$ATTENDRE"'
	SERVICE_NAME=t; source "$ACMECHANIC_HOME/lib/common.sh"
	conteneur_actif() { return 0; }; conteneur_a_jour() { return 1; }
	version_docker() { echo v1; }; digest_image() { echo; }
	digest_registre() { echo sha256:neuf; }; etat_sante() { echo healthy; }
	config_a_jour() { return 0; }
	etat_verrou() {   # libre | partage | exclusif
		local f="$VERROU_DIR/maintenance-docker-prune.lock" x=0 s=0
		flock -n -x "$f" true || x=$?
		flock -n -s "$f" true || s=$?
		if [ "$x" -eq 0 ]; then echo libre
		elif [ "$x" -eq 1 ] && [ "$s" -eq 0 ]; then echo partage
		elif [ "$x" -eq 1 ] && [ "$s" -eq 1 ]; then echo exclusif
		else echo "erreur $x/$s"; fi
	}'
rm -f "$TMP/compose.log"
out="$(bash -c "$MSD_BOUCHONS"'
	docker() { return 1; }   # image cible absente en local
	compose() { echo "$*" >>"$1/compose.log"; [ "$2" != pull ]; }
	maintenir_service_docker "$1" svc "" editeur/app:latest non /d >/dev/null 2>&1
	echo "echecs=$NB_ECHEC"' _ "$TMP")"
check "pull en echec : un seul echec compte" eq "$out" "echecs=1"
check "pull en echec : le pull a bien ete tente" grep -qE ' pull svc$' "$TMP/compose.log"
check "pull en echec, image cible absente : conteneur actif jamais arrete" \
	not grep -qE ' (down|up) ' "$TMP/compose.log"
# Conteneur deja arrete : la garde ne s'applique pas, on tente la creation.
rm -f "$TMP/compose.log"
bash -c "$MSD_BOUCHONS"'
	conteneur_actif() { return 1; }
	docker() { return 1; }
	compose() { echo "$*" >>"$1/compose.log"; [ "$2" != pull ]; }
	maintenir_service_docker "$1" svc "" editeur/app:latest non /d' _ "$TMP" >/dev/null 2>&1
check "conteneur arrete : creation tentee malgre le pull en echec" \
	grep -qE ' up -d --remove-orphans svc$' "$TMP/compose.log"
rm -f "$TMP/compose.log"
out="$(bash -c "$MSD_BOUCHONS"'
	docker() { [ "$1 $2" = "image prune" ]; }   # image absente ; prune OK
	compose() { echo "$*" >>"$1/compose.log"; }   # pull « reussi »
	maintenir_service_docker "$1" svc "" editeur/app:latest non /d >/dev/null 2>&1
	echo "echecs=$NB_ECHEC"' _ "$TMP")"
check "pull reussi mais image absente : echec signale" eq "$out" "echecs=1"
check "pull reussi mais image absente : conteneur jamais arrete" \
	not grep -qE ' (down|up) ' "$TMP/compose.log"
rm -f "$TMP/compose.log"
bash -c "$MSD_BOUCHONS"'
	docker() {   # image cible tiree ; le prune note l etat du verrou
		case "$1 $2" in
		"image prune") echo "image prune [$(etat_verrou)]" >>"$VERROU_DIR/compose.log" ;;
		esac
		return 0
	}
	compose() { echo "$* [$(etat_verrou)]" >>"$1/compose.log"; }
	maintenir_service_docker "$1" svc "" editeur/app:latest non /d' _ "$TMP" >/dev/null 2>&1
out="$(cat "$TMP/compose.log" 2>/dev/null)"
check "pull reussi : arret puis recreation" grep -qE ' down svc \[libre\]' <<<"$out"
check "pull sous verrou partage" grep -qE ' pull svc \[partage\]' <<<"$out"
check "up sous verrou partage (pull implicite des dependances)" grep -qE ' up -d .*svc \[partage\]' <<<"$out"
check "prune sous verrou exclusif" grep -qx 'image prune \[exclusif\]' <<<"$out"
# Redemarrage en echec : l'image precedente (devenue orpheline apres le pull)
# n'est pas purgee, elle sert de retour arriere ; nominal : purge inchangee.
for mode in echec ok; do
	rm -f "$TMP/compose.log"
	MODE=$mode bash -c "$MSD_BOUCHONS"'
		docker() { echo "docker $*" >>"$VERROU_DIR/compose.log"; return 0; }
		compose() { echo "$*" >>"$1/compose.log"; [ "$MODE" = ok ] || [ "$2" != up ]; }
		maintenir_service_docker "$1" svc "" editeur/app:latest non /d' _ "$TMP" >/dev/null 2>&1
	n="$(grep -c 'docker image prune' "$TMP/compose.log")"
	if [ "$mode" = echec ]; then check "redemarrage en echec : images non purgees" eq "$n" "0"
	else check "redemarrage reussi : images purgees" eq "$n" "1"; fi
done
# Un echec ANTERIEUR au redemarrage (NB_ECHEC deja a 1) ne bloque pas la purge :
# seul l'ecart pendant le redemarrage compte.
rm -f "$TMP/compose.log"
MODE=ok bash -c "$MSD_BOUCHONS"'
	docker() { echo "docker $*" >>"$VERROU_DIR/compose.log"; return 0; }
	compose() { echo "$*" >>"$1/compose.log"; }
	NB_ECHEC=1
	maintenir_service_docker "$1" svc "" editeur/app:latest non /d' _ "$TMP" >/dev/null 2>&1
check "echec anterieur, redemarrage reussi : images purgees" eq "$(grep -c 'docker image prune' "$TMP/compose.log")" "1"
# Delais passes a run_etape, a chaque appel : l'attente du verrou y est
# comprise (delai_etape_*), sinon l'etape serait coupee pendant qu'elle
# attend encore un prune. Le faux run_etape note <libelle>|<delai>.
ETAPES_BOUCHON='
	run_etape() { echo "$1|$2" >>"$ETAPES"; shift 2; "$@"; }
	docker() { return 0; }
	compose() { :; }'
delais_etapes() {  # delais_etapes <bouchons en plus> : etapes d un passage de maintenir_service_docker
	rm -f "$TMP/etapes.log"
	ETAPES="$TMP/etapes.log" DELAI_VERROU_PARTAGE=7 DELAI_PULL=100 ATTENTE_PRUNE_SERVICE=5 \
		bash -c "$MSD_BOUCHONS$ETAPES_BOUCHON$1"'
		maintenir_service_docker "$1" svc "" editeur/app:latest non /d' _ "$TMP" >/dev/null 2>&1
	cat "$TMP/etapes.log" 2>/dev/null
}
out="$(delais_etapes '')"
check "mise a jour : delai du pull, attente du verrou comprise" grep -qx "svc : pull de l'image|107" <<<"$out"
check "mise a jour : delai du redemarrage, attente du verrou comprise" grep -qx 'svc : redemarrage|187' <<<"$out"
check "mise a jour : delai du prune, attente courte comprise" \
	grep -qx 'svc : nettoyage images orphelines|305' <<<"$out"
out="$(delais_etapes '
	conteneur_a_jour() { return 0; }; digest_image() { echo sha256:neuf; }
	config_a_jour() { return 1; }')"
check "recreation : delai du up, attente du verrou comprise" grep -qx 'svc : recreation|187' <<<"$out"
out="$(delais_etapes '
	conteneur_actif() { return 1; }; version_docker() { return 1; }')"
check "conteneur absent : delai du pull, attente du verrou comprise" grep -qx "svc : pull de l'image|107" <<<"$out"
check "conteneur absent : delai du redemarrage, attente du verrou comprise" \
	grep -qx 'svc : redemarrage|187' <<<"$out"
check "conteneur absent : creation sans arret ni prune" not grep -qE 'arret|nettoyage' <<<"$out"
# Des prune tiennent l'exclusif au-dela de DELAI_VERROU_PARTAGE : le
# redemarrage qui suit un arret part quand meme (service jamais coupe).
rm -f "$TMP/compose.log" "$TMP/tient" "$TMP/liberer"
bash -c "$MSD_BOUCHONS"'
	docker() { return 0; }
	compose() { echo "$* [$(etat_verrou)]" >>"$1/compose.log"; }
	trap '\''touch "$1/liberer"'\'' EXIT   # le detenteur part toujours
	avec_verrou_images exclusif bash -c "touch \"\$1/tient\"
		for i in \$(seq 600); do [ -e \"\$1/liberer\" ] && break; sleep 0.05; done" _ "$1" &
	attendre "$1/tient"
	d=$SECONDS
	DELAI_VERROU_PARTAGE=0 DELAI_VERROU_EXCLUSIF=30 ATTENTE_PRUNE_SERVICE=0 \
		maintenir_service_docker "$1" svc "" editeur/app:latest non /d
	echo "duree=$((SECONDS - d))" >>"$1/compose.log"
	touch "$1/liberer"; wait' _ "$TMP" >/dev/null 2>&1
out="$(cat "$TMP/compose.log" 2>/dev/null)"
check "prune apres mise a jour : attente courte, pas DELAI_VERROU_EXCLUSIF" \
	test "$(sed -n 's/^duree=//p' <<<"$out")" -lt 15
check "prune en cours : arret puis redemarrage quand meme" \
	grep -qE ' down svc \[' <<<"$out"
check "prune en cours : le service est relance sans verrou" \
	grep -qE ' up -d --remove-orphans svc \[exclusif\]' <<<"$out"
# Recreation (configuration modifiee, image a jour) : sous verrou partage.
rm -f "$TMP/compose.log"
bash -c "$MSD_BOUCHONS"'
	conteneur_a_jour() { return 0; }; digest_image() { echo sha256:neuf; }
	config_a_jour() { return 1; }   # configuration modifiee : recreation
	docker() { return 0; }
	compose() { echo "$* [$(etat_verrou)]" >>"$1/compose.log"; }
	maintenir_service_docker "$1" svc "" editeur/app:latest non /d' _ "$TMP" >/dev/null 2>&1
check "recreation (configuration modifiee) sous verrou partage" \
	grep -qE ' up -d --force-recreate svc \[partage\]' "$TMP/compose.log"
# Fichier de verrou illisible (autre compte) : « non obtenu », jamais
# un redemarrage abandonne. Sans objet en root (lecture toujours permise).
if [ "$(id -u)" -ne 0 ]; then
	rm -f "$TMP/compose.log"
	out="$(VERROU_DIR="$TMP/illisible" bash -c "$MSD_BOUCHONS"'
		mkdir -p "$VERROU_DIR"; : >"$VERROU_DIR/maintenance-docker-prune.lock"
		chmod 000 "$VERROU_DIR/maintenance-docker-prune.lock"
		avec_verrou_images partage true 2>/dev/null; echo "rc=$?"
		compose() { echo "$*" >>"$1/compose.log"; }
		redemarrer_service "$1" svc >/dev/null 2>&1; echo "redemarrage=$?"' _ "$TMP")"
	check "verrou illisible : code 75" grep -qx 'rc=75' <<<"$out"
	check "verrou illisible : redemarrage reussi" grep -qx 'redemarrage=0' <<<"$out"
	check "verrou illisible : le redemarrage part sans verrou" \
		grep -qE ' up -d --remove-orphans svc$' "$TMP/compose.log"
fi

echo "systeme : fichiers de configuration modifies (dpkg)"
# Passage --systeme de bout en bout, avec un PATH reduit a un dossier de
# liens : le sudo et le gestionnaire de paquets y sont des bouchons (le
# faux sudo note ses arguments et n'execute rien), les vrais sont hors
# d'atteinte. Lance depuis une copie sans local.conf ni depot git : les
# reglages de la machine ne priment pas sur ceux du test.
C="$TMP/copie-systeme"
mkdir -p "$C"
cp -r "$ROOT/acmechanic.sh" "$ROOT/config.sh" "$ROOT/lib" "$ROOT/locale" "$C"/
P="$TMP/path-systeme"
mkdir -p "$P"
IFS=: read -ra dossiers_path <<<"$PATH"
for d in "${dossiers_path[@]}"; do cp -s "$d"/* "$P"/ 2>/dev/null; done
rm -f "$P/sudo" "$P/nala" "$P/apt-get"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"$SUDO_TEMOIN"\n' >"$P/sudo"
chmod +x "$P/sudo"
passage_systeme() {  # passage_systeme <gestionnaire> : affiche la ligne de mise a jour vue par sudo
	printf '#!/bin/sh\n' >"$P/$1"
	chmod +x "$P/$1"
	SUDO_TEMOIN="$TMP/sudo-$1" PATH="$P" SERVICES_DIR="$TMP/vide" ORDRE_DIR="$TMP/vide" \
		ACMECHANIC_AUTO_MAJ=non "$C/acmechanic.sh" --systeme </dev/null >/dev/null 2>&1
	rm -f "$P/$1"
	grep -E " $1 .*upgrade" "$TMP/sudo-$1"
}
for gest in nala apt-get; do
	ligne="$(passage_systeme "$gest")"
	check "$gest : mise a jour lancee, sans question (noninteractive, -y)" \
		grep -qE "^-n env DEBIAN_FRONTEND=noninteractive $gest .*-y" <<<"$ligne"
	check "$gest : fichier de configuration modifie garde (--force-confold)" \
		grep -q -- ' -o Dpkg::Options::=--force-confold' <<<"$ligne"
	check "$gest : choix par defaut de dpkg quand il existe (--force-confdef)" \
		grep -q -- ' -o Dpkg::Options::=--force-confdef' <<<"$ligne"
done

echo "verrou des images : ouverture en echec apres le controle"
# Le fichier est lisible, mais son ouverture sur le descripteur 8 echoue
# (limite de descripteurs) : meme classe que le fichier qui disparait
# entre le controle et l'ouverture. Attendu : « non obtenu » (75), donc
# un redemarrage qui part quand meme, sans verrou.
rm -f "$TMP/compose.log"
out="$(bash -c '
	SERVICE_NAME=test-ouverture
	source "$ACMECHANIC_HOME/lib/common.sh"
	: >"$VERROU_DIR/maintenance-docker-prune.lock"
	compose() { echo "$*" >>"$1/compose.log"; }
	exec 3>&- 4>&- 5>&- 6>&- 7>&-   # descripteurs legues par le lanceur
	ulimit -n 8
	avec_verrou_images partage true 2>/dev/null; echo "rc=$?"
	demarrer_service "$1" svc >/dev/null 2>&1; echo "demarrage=$?"' _ "$TMP")"
check "ouverture du verrou en echec : code 75" grep -qx 'rc=75' <<<"$out"
check "ouverture du verrou en echec : le service est relance" grep -qx 'demarrage=0' <<<"$out"
check "ouverture du verrou en echec : relance sans verrou" \
	grep -qE ' up -d svc$' "$TMP/compose.log"

echo "verrou : execution deja en cours"
# Le verrou est tenu par un autre processus : arret, et un conseil qui ne
# fait pas supprimer le fichier (un processus qui le tient encore
# garderait son verrou sur l'ancien fichier : exclusion rompue).
mkdir -p "$TMP/verrou-tenu"
# flock -o : le detenteur ne legue pas son descripteur au script refuse.
flock -x -o "$TMP/verrou-tenu/maintenance-test-tenu.lock" \
	env VERROU_DIR="$TMP/verrou-tenu" bash -c '
	SERVICE_NAME=test-tenu
	source "$ACMECHANIC_HOME/lib/common.sh"
	prendre_verrou
	echo "suite sans verrou" >"$VERROU_DIR/suite"' >/dev/null 2>&1
check "verrou tenu : arret, code 1" eq "$?" 1
check "verrou tenu : rien ne tourne sans verrou" not test -e "$TMP/verrou-tenu/suite"
check "verrou tenu : conseil de chercher le processus" \
	grep -q 'ERREUR .*fuser -v' "$LOG_DIR/test-tenu.log"
check "verrou tenu : ne conseille plus de supprimer le verrou" \
	not grep -q 'ou supprimez le verrou' "$LOG_DIR/test-tenu.log"
if command -v fuser >/dev/null 2>&1; then
	check "verrou tenu : seul le detenteur est liste, pas le script refuse" \
		grep -qE 'processus : [0-9]+\)$' "$LOG_DIR/test-tenu.log"
fi

echo "verrou : dossier des verrous absent"
out="$(VERROU_DIR="$TMP/absent" bash -c '
	SERVICE_NAME=test-verrou
	source "$ACMECHANIC_HOME/lib/common.sh"
	prendre_verrou
	echo "suite sans verrou"' 2>&1)"
rc=$?
check "dossier des verrous absent : arret, code 1" eq "$rc" 1
check "dossier des verrous absent : rien ne tourne sans verrou" not grep -q 'suite sans verrou' <<<"$out"
check "dossier des verrous absent : VERROU_DIR nomme au journal" \
	grep -q 'ERREUR .*VERROU_DIR' "$LOG_DIR/test-verrou.log"
# Fichier de verrou d'un autre compte (ici : sans droit d'ecriture), dans
# un dossier correct. Sans objet en root (ecriture toujours permise).
if [ "$(id -u)" -ne 0 ]; then
	mkdir -p "$TMP/verrou-autre" && : >"$TMP/verrou-autre/maintenance-test-autre.lock"
	chmod 444 "$TMP/verrou-autre/maintenance-test-autre.lock"
	VERROU_DIR="$TMP/verrou-autre" bash -c '
		SERVICE_NAME=test-autre
		source "$ACMECHANIC_HOME/lib/common.sh"
		prendre_verrou
		echo "suite sans verrou" >"$VERROU_DIR/suite"' >/dev/null 2>&1
	check "fichier de verrou d'un autre compte : arret, code 1" eq "$?" 1
	check "fichier de verrou d'un autre compte : rien ne tourne sans verrou" \
		not test -e "$TMP/verrou-autre/suite"
	check "fichier de verrou d'un autre compte : cause nommee au journal" \
		grep -q 'ERREUR .*autre compte' "$LOG_DIR/test-autre.log"
fi

echo "journal : sorties lisibles"
# Tache anticipee d'un passage --systeme : au journal, le marqueur
# d'etape est separe de son texte.
passage_systeme apt-get >/dev/null
check "tache anticipee : marqueur separe du texte au journal" \
	not grep -qE '^(ETAPE|OK|ERREUR)[^ ]' "$LOG_DIR/acmechanic.log"
check "tache anticipee : son etape est au journal" \
	grep -qE '^ETAPE : .*apt-get update' "$LOG_DIR/acmechanic.log"
# Service en echec : la fin de sa sortie est gardee au journal (le
# fichier <service>.sortie est ecrase au passage suivant).
SK="$TMP/services-ko"
mkdir -p "$SK/enpanne"
printf '#!/bin/bash\nSERVICE_NAME=enpanne\nsource "${ACMECHANIC_HOME}/lib/common.sh"\necho "${DELAI_SERVICE:-absent}" >"$DELAI_VU"\nprintf "\\037ERREUR\\037etape-en-panne\\n"\nfor i in $(seq 25); do echo "remplissage-$i"; done\nprintf "\\033]0;titre\\007\\033[31mtrace-de-la-panne\\033(B\\033[0m\\n"\nprintf "octet\\0nul\\n"\nexit 1\n' \
	>"$SK/enpanne/enpanne.sh"
chmod +x "$SK/enpanne/enpanne.sh"
# Bouchons en tete du PATH : ni sudo, ni Docker, ni reseau (un passage
# avec un service detecte prechauffe le cache du registre).
BK="$TMP/bouchons-ko"
mkdir -p "$BK"
for c in sudo docker curl; do
	printf '#!/bin/sh\necho "$0 $*" >>"%s/appels"\n' "$BK" >"$BK/$c"
	chmod +x "$BK/$c"
done
# Sous fr_FR.UTF-8 quand elle existe (la CI la genere) : les plages de
# sed dependent de la collation, et celle-ci refuse [0-?].
locale_reelle="$(locale -a 2>/dev/null | grep -iE '^fr_FR\.utf-?8$' | head -n 1)"
# DELAI_SERVICE pose par un fichier de reglages, pas par l'environnement :
# sinon le service en heriterait sans qu'Acmechanic le transmette.
echo 'DELAI_SERVICE=777' >"$TMP/conf-delai"
LC_ALL="${locale_reelle:-$LC_ALL}" PATH="$BK:$PATH" SERVICES_DIR="$SK" ORDRE_DIR="$TMP/vide" \
	ACMECHANIC_CONF_SYSTEME="$TMP/conf-delai" DELAI_VU="$TMP/delai-vu" \
	ACMECHANIC_AUTO_MAJ=non "$C/acmechanic.sh" --services </dev/null >/dev/null 2>"$TMP/enpanne.err"
check "service en echec : passage en echec" eq "$?" 1
# Un script prive ne relit pas config.sh : il recoit le budget du passage.
check "DELAI_SERVICE transmis au service" eq "$(cat "$TMP/delai-vu")" 777
check "service en echec : le sudo appele est le bouchon" grep -q "^$BK/sudo " "$BK/appels"
check "service en echec : le docker appele est le bouchon" grep -q "^$BK/docker " "$BK/appels"
check "service en echec : fin de sa sortie au journal, sans sequences de terminal" \
	grep -q '^    trace-de-la-panne$' "$LOG_DIR/acmechanic.log"
# L'etape en echec, loin de la fin (25 lignes apres elle), reste dans
# l'extrait ; les lignes sautees sont marquees.
check "service en echec : etape en echec gardee, loin de la fin" \
	grep -q '^    ERREUR : etape-en-panne$' "$LOG_DIR/acmechanic.log"
check "service en echec : saut marque" grep -q '^    \[\.\.\.\]$' "$LOG_DIR/acmechanic.log"
check "service en echec : lignes hors des 20 dernieres sautees" \
	not grep -q '^    remplissage-7$' "$LOG_DIR/acmechanic.log"
check "service en echec : 20 dernieres lignes gardees" \
	grep -q '^    remplissage-8$' "$LOG_DIR/acmechanic.log"
check "service en echec : octet nul retire" grep -q '^    octetnul$' "$LOG_DIR/acmechanic.log"
check "service en echec : octet nul retire avant bash, sans avertissement" \
	not grep -qiE 'null byte|octet nul' "$TMP/enpanne.err"

echo "restore.sh : redemarrage sous le verrou des images"
# Restauration de bout en bout d'un service Docker, depuis une copie avec
# son propre local.conf ; le faux docker (en tete du PATH) note chaque
# appel et l'etat du verrou des images vu de dehors.
R="$TMP/restore"
mkdir -p "$R/acm" "$R/bin" "$R/projet" "$R/donnees" "$R/source" "$R/sauvegardes/appli" "$R/verrou"
cp -r "$ROOT/restore.sh" "$ROOT/config.sh" "$ROOT/lib" "$ROOT/locale" "$R/acm"/
cat >"$R/acm/local.conf" <<FIN
SERVICES_CONNUS=(appli)
config_service() {
	case "\$2" in
	type) echo docker ;;
	cible) echo "$R/donnees" ;;
	projet) echo "$R/projet" ;;
	conteneur) echo appli ;;
	esac
}
FIN
echo ancien >"$R/donnees/fichier"
echo restaure >"$R/source/fichier"
tar czf "$R/sauvegardes/appli/appli_2026-01-01_00-00-00.tar.gz" -C "$R/source" fichier
cat >"$R/bin/docker" <<'FIN'
#!/usr/bin/env bash
f="$VERROU_DIR/maintenance-docker-prune.lock" etat=libre
if [ -e "$f" ] && ! flock -n -x "$f" true; then
	etat=exclusif
	flock -n -s "$f" true && etat=partage
fi
echo "$* [$etat]" >>"$DOCKER_TEMOIN"
FIN
chmod +x "$R/bin/docker"
DOCKER_TEMOIN="$R/docker.log" PATH="$R/bin:$PATH" BACKUP_ROOT="$R/sauvegardes" VERROU_DIR="$R/verrou" \
	"$R/acm/restore.sh" appli 1 <<<oui >/dev/null 2>&1
check "restore.sh : donnees restaurees" eq "$(cat "$R/donnees/fichier" 2>/dev/null)" restaure
check "restore.sh : conteneur arrete avant la restauration" \
	grep -qE '^compose .* stop appli \[' "$R/docker.log"
check "restore.sh : redemarrage sous verrou partage, sans rien retirer" \
	grep -qE '^compose .* up -d appli \[partage\]$' "$R/docker.log"
# Un prune en cours (verrou exclusif) : l'attente est dite a l'ecran. Le
# faux prune ne rend le verrou qu'une fois cette annonce vue (30 s au plus).
rm -f "$R/docker.log"
: >"$R/ecran"
flock -x "$R/verrou/maintenance-docker-prune.lock" timeout 30 bash -c '
	until grep -q "En attente du verrou" "$1"; do sleep 0.2; done' _ "$R/ecran" &
for _ in $(seq 100); do   # 10 s au plus : le faux prune tient le verrou
	flock -n -x "$R/verrou/maintenance-docker-prune.lock" true || break
	sleep 0.1
done
DOCKER_TEMOIN="$R/docker.log" PATH="$R/bin:$PATH" BACKUP_ROOT="$R/sauvegardes" VERROU_DIR="$R/verrou" \
	"$R/acm/restore.sh" appli 1 <<<oui >"$R/ecran" 2>&1
wait
check "restore.sh : attente du verrou annoncee a l'ecran" grep -q 'En attente du verrou' "$R/ecran"
check "restore.sh : redemarrage une fois le prune fini" \
	grep -qE '^compose .* up -d appli \[partage\]$' "$R/docker.log"

check "tests : le depot n'est pas salie (aucun .inspect, git status inchange)" \
	eq "$(test -e "$SOURCE/.inspect" && echo parasite)/$(git -C "$SOURCE" status --porcelain 2>/dev/null)" "/$ETAT_DEPOT"

echo
echo "Resultat : $PASS ok, $FAIL echec(s)"
[ "$FAIL" -eq 0 ]
