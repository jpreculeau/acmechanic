# shellcheck shell=bash
################################################################################
# liens.sh - Configuration unique des liens physiques (liens.toml).
#
# Convention : un dossier cache « .liens » par systeme de fichiers (un lien
# physique ne traverse jamais un systeme de fichiers), un sous-dossier par
# outil :
#   <racine>/xseed/<tracker>/    liens crees par cross-seed (linkDirs)
#   <racine>/<outil>/...         ceux de tout autre outil declare dans [outils]
#                                (ex. « releases » : dossiers de release d'un
#                                gestionnaire de bibliotheque)
# Le fichier LIENS_CONFIG (TOML) liste les disques et, pendant une migration,
# les dossiers d'avant la convention :
#
#   version = 1
#   [outils]                     # cle = nom du sous-dossier ; xseed par defaut ;
#   xseed = "xseed"              # toute autre cle est traitee de la meme facon
#   releases = "releases"
#   [[disque]]
#   nom = "Disque1"
#   racine = "/chemin/du/disque/.liens"
#   systeme = "xfs"
#   inodes_fiables = true        # false : montage SMB noserverino (inodes inventes)
#   [anciens]                    # lus en plus tant qu'ils existent
#   xseed = ["/chemin/du/disque/xseed-links"]
#   releases = ["/chemin/du/disque/anciennes-releases"]
#
# Fournit :
#   liens_charger            lit le fichier (0 ; 1 absent ou illisible ; 2 TOML invalide,
#                            ou python3 absent ou < 3.11)
#   liens_racines            les racines des disques
#   liens_dossiers_outil <o> <racine>/<o> de chaque disque, puis les anciens de <o> qui existent
#   liens_dossiers           ceux de tous les outils
#   liens_protege <chemin>   vrai sous un dossier de liens : aucun menage n'y supprime
#   liens_controler          controle de coherence, en lecture seule
# Rien ici ne cree, ne modifie ni ne supprime quoi que ce soit.
#
# Reglages (surchargeables dans local.conf) :
#   LIENS_CONFIG               fichier TOML (defaut : ~/.config/liens/liens.toml)
#   Controle des dossiers de release (desactive par defaut) :
#   LIENS_RELEASES_CONTENEUR   conteneur qui connait ces dossiers (vide = controle
#                              saute ; absent, ou arrete : saute, avec un message)
#   LIENS_RELEASES_SCRIPT      script python de l'HOTE, envoye sur l'entree standard
#                              de « docker exec -i [-u <utilisateur>] <conteneur>
#                              python - » ; il imprime un dossier de release par
#                              ligne, tel que le conteneur le voit : « chemin », ou
#                              « etiquette<TAB>chemin ». Lecture seule : il ne doit
#                              rien modifier
#   LIENS_RELEASES_OUTIL       cle de [outils] sous laquelle ces dossiers sont
#                              attendus (defaut : releases)
#   LIENS_RELEASES_UTILISATEUR utilisateur du docker exec (vide : celui du conteneur)
#   LIENS_RELEASES_MONTAGES    « chemin-conteneur=chemin-hote » separes par « ; » :
#                              complete les montages lus par docker inspect
#   LIENS_DELAI                delai de docker inspect et de docker exec, en secondes
#                              (entier de 1 a 600, defaut : 60). Passe ce delai, le client
#                              docker est tue (timeout -k 5) mais PAS le processus lance
#                              dans le conteneur : le script fourni doit borner lui-meme
#                              sa duree
#   LIENS_PROPRIETAIRE_INTERDIT  compte qui ne doit posseder aucun dossier de
#                              liens (defaut : root)
#   LIENS_ACL                  non = pas de controle des ACL par defaut
#
# Dependances : python3 >= 3.11 (tomllib) pour lire le TOML ; getfacl (ACL,
# facultatif) ; docker (controle des releases, facultatif).
#
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Jean-Philippe Reculeau — voir LICENSE
################################################################################

[ -n "${_LIENS_SH_LOADED:-}" ] && return 0
_LIENS_SH_LOADED=1

# xseed.sh (config.js, qBittorrent) et liens.sh se chargent mutuellement : les
# gardes ci-dessus et celles de xseed.sh coupent la boucle (shellcheck, avec
# external-sources, bouclerait : d'ou source=/dev/null de ce cote ; xseed.sh,
# lui, suit liens.sh).
# shellcheck source=/dev/null
source "$(dirname "${BASH_SOURCE[0]}")/xseed.sh"

: "${LIENS_CONFIG:=${XDG_CONFIG_HOME:-$HOME/.config}/liens/liens.toml}"
: "${LIENS_RELEASES_CONTENEUR:=}"
: "${LIENS_RELEASES_SCRIPT:=}"
: "${LIENS_RELEASES_OUTIL:=releases}"
: "${LIENS_RELEASES_UTILISATEUR:=}"
: "${LIENS_RELEASES_MONTAGES:=}"
: "${LIENS_DELAI:=60}"
: "${LIENS_PROPRIETAIRE_INTERDIT:=root}"
: "${LIENS_ACL:=oui}"

# --- Lecture du TOML ---------------------------------------------------------
# Une ligne par enregistrement, champs separes par une tabulation :
#   outil<TAB>cle<TAB>nom   disque<TAB>nom<TAB>racine<TAB>systeme<TAB>oui|non
#   ancien<TAB>cle<TAB>chemin
# Les entrees invalides sont ecartees : racine ou chemin non absolu (ou « / »),
# nom d'outil contenant « / » ou egal a « . » ou « .. », champ avec tabulation
# ou saut de ligne. inodes_fiables : « oui » seulement si le fichier dit true
# (prudence : un inode non fiable ne se regroupe pas).
_LIENS_PY='
import sys, tomllib, posixpath
try:
    with open(sys.argv[1], "rb") as f:
        d = tomllib.load(f)
except Exception:
    sys.exit(2)
def texte(s):
    return isinstance(s, str) and s != "" and not any(c in s for c in "\t\n\r\0")
def norm(s):
    n = posixpath.normpath(s)
    return "/" + n.lstrip("/")
def chemin(s):
    return texte(s) and s.startswith("/") and norm(s) != "/"
def outil(s):
    return texte(s) and "/" not in s and s not in (".", "..")
outils = d.get("outils")
outils = {k: v for k, v in outils.items() if texte(k) and outil(v)} if isinstance(outils, dict) else {}
outils.setdefault("xseed", "xseed")
for k, v in outils.items():
    print("outil", k, v, sep="\t")
disques = d.get("disque")
for e in disques if isinstance(disques, list) else []:
    if isinstance(e, dict) and chemin(e.get("racine")):
        r = norm(e["racine"])
        nom = e["nom"] if texte(e.get("nom")) else r
        sysf = e["systeme"] if texte(e.get("systeme")) else "?"
        print("disque", nom, r, sysf, "oui" if e.get("inodes_fiables") is True else "non", sep="\t")
anciens = d.get("anciens")
for k, l in anciens.items() if isinstance(anciens, dict) else []:
    for c in l if isinstance(l, list) else []:
        if texte(k) and chemin(c):
            print("ancien", k, norm(c), sep="\t")
'

LIENS_DISQUES=() LIENS_ANCIENS=() LIENS_OUTILS_CLES=() LIENS_OUTILS_NOMS=()
_LIENS_CHARGE="" _LIENS_RC=0

# liens_charger : lit LIENS_CONFIG dans LIENS_DISQUES (« nom<TAB>racine<TAB>
# systeme<TAB>oui|non »), LIENS_ANCIENS (« cle<TAB>chemin ») et
# LIENS_OUTILS_CLES / LIENS_OUTILS_NOMS. Lu une fois par fichier et par
# shell (cache : appeler dans le shell courant, pas dans $(...), pour qu'il
# serve). Racines et anciens sont normalises (« // », « /./ », « .. » resolus,
# sans suivre de lien). Codes : 0 lu ; 1 fichier absent ou illisible ; 2 TOML invalide, ou
# python3 absent ou trop ancien (tomllib : 3.11).
liens_charger() {
	local sortie type a b c d
	[ "$_LIENS_CHARGE" = "$LIENS_CONFIG" ] && return "$_LIENS_RC"
	_LIENS_CHARGE="$LIENS_CONFIG"
	LIENS_DISQUES=() LIENS_ANCIENS=() LIENS_OUTILS_CLES=() LIENS_OUTILS_NOMS=()
	_LIENS_RC=1
	[ -r "$LIENS_CONFIG" ] && [ -f "$LIENS_CONFIG" ] || return 1
	_LIENS_RC=2
	command -v python3 >/dev/null 2>&1 || return 2
	sortie="$(python3 -I -c "$_LIENS_PY" "$LIENS_CONFIG" 2>/dev/null)" || return 2
	while IFS=$'\t' read -r type a b c d; do
		case "$type" in
		outil) LIENS_OUTILS_CLES+=("$a"); LIENS_OUTILS_NOMS+=("$b") ;;
		disque) LIENS_DISQUES+=("$a"$'\t'"$b"$'\t'"$c"$'\t'"$d") ;;
		ancien) LIENS_ANCIENS+=("$a"$'\t'"$b") ;;
		esac
	done <<<"$sortie"
	_LIENS_RC=0
	return 0
}

# liens_racines : la racine de chaque disque, une par ligne.
liens_racines() {
	local e r
	liens_charger || return 0
	for e in "${LIENS_DISQUES[@]}"; do
		IFS=$'\t' read -r _ r _ <<<"$e"
		printf '%s\n' "$r"
	done
	return 0
}

# liens_dossiers_outil <cle> : <racine>/<nom de l'outil> de chaque disque
# (qu'il existe ou non), puis les anciens dossiers de cet outil qui existent.
liens_dossiers_outil() {
	local cle="$1" i e r k p nom=""
	liens_charger || return 0
	for i in "${!LIENS_OUTILS_CLES[@]}"; do
		[ "${LIENS_OUTILS_CLES[$i]}" = "$cle" ] && nom="${LIENS_OUTILS_NOMS[$i]}"
	done
	if [ -n "$nom" ]; then
		for e in "${LIENS_DISQUES[@]}"; do
			IFS=$'\t' read -r _ r _ <<<"$e"
			printf '%s/%s\n' "$r" "$nom"
		done
	fi
	for e in "${LIENS_ANCIENS[@]}"; do
		IFS=$'\t' read -r k p <<<"$e"
		if [ "$k" = "$cle" ] && [ -d "$p" ]; then printf '%s\n' "$p"; fi
	done
	return 0
}

# liens_dossiers : les dossiers de liens de tous les outils (voir ci-dessus).
liens_dossiers() {
	local cle e k p
	liens_charger || return 0
	for cle in "${LIENS_OUTILS_CLES[@]}"; do liens_dossiers_outil "$cle"; done
	# anciens dossiers d'une cle que [outils] ne declare pas
	for e in "${LIENS_ANCIENS[@]}"; do
		IFS=$'\t' read -r k p <<<"$e"
		case " ${LIENS_OUTILS_CLES[*]} " in *" $k "*) continue ;; esac
		[ -d "$p" ] && printf '%s\n' "$p"
	done
	return 0
}

# _liens_norm <chemin> : chemin normalise dans _LIENS_NORM, comme realpath -ms
# (« // », « /./ » et « .. » resolus, aucun lien suivi) mais sans fork.
_LIENS_NORM=""
_liens_norm() {
	local reste="$1" c
	local -a out=()
	while [ -n "$reste" ]; do
		if [[ "$reste" == */* ]]; then c="${reste%%/*}"; reste="${reste#*/}"; else c="$reste"; reste=""; fi
		case "$c" in
		"" | .) ;;
		..) [ "${#out[@]}" -eq 0 ] || unset 'out[${#out[@]}-1]' ;;
		*) out+=("$c") ;;
		esac
	done
	_LIENS_NORM=""
	for c in "${out[@]}"; do _LIENS_NORM+="/$c"; done
	[ -n "$_LIENS_NORM" ] || _LIENS_NORM="/"
}

# liens_protege <chemin> : vrai si <chemin> est sous un dossier de liens :
# une racine « .liens » de liens.toml, ou un ancien dossier qu'il declare
# (meme absent). Sans liens.toml, ou pour un disque qu'il ne declare pas, tout
# composant « .liens » ou « xseed-links » protege aussi (noms conventionnels).
# Un nom de plus sur un inode ne coute rien ; le retirer casse le seed ou la
# release qui l'utilise.
liens_protege() {
	local chemin e r p
	# Union : le chemin tel quel ET normalise (« // », « /./ », « .. » ne
	# contournent rien, et la normalisation ne retire aucune protection).
	_liens_norm "$1"
	for chemin in "${1%/}" "$_LIENS_NORM"; do
		[[ "/$chemin/" == */.liens/* ]] && return 0
		[[ "/$chemin/" == */xseed-links/* ]] && return 0
	done
	liens_charger || return 1
	# Parcours direct (aucun fork par fichier : le menage appelle ceci pour chaque fichier)
	for chemin in "${1%/}" "$_LIENS_NORM"; do
		for e in "${LIENS_DISQUES[@]}"; do
			r="${e#*$'\t'}"; r="${r%%$'\t'*}"
			[ "$chemin" = "$r" ] && return 0
			[[ "$chemin" == "$r"/* ]] && return 0
		done
		for e in "${LIENS_ANCIENS[@]}"; do
			p="${e#*$'\t'}"
			[ "$chemin" = "$p" ] && return 0
			[[ "$chemin" == "$p"/* ]] && return 0
		done
	done
	return 1
}

# --- Controle de coherence -----------------------------------------------------
# _liens_nom_outil <cle> : nom du sous-dossier de l'outil (vide si inconnu).
_liens_nom_outil() {
	local i
	for i in "${!LIENS_OUTILS_CLES[@]}"; do
		[ "${LIENS_OUTILS_CLES[$i]}" = "$1" ] && { printf '%s\n' "${LIENS_OUTILS_NOMS[$i]}"; return 0; }
	done
	return 0
}

# _liens_sous <chemin> <dossier> : vrai si <chemin> est <dossier> ou dessous.
# Le dossier « / » couvre tout chemin absolu.
_liens_sous() { [ "$1" = "$2" ] || [[ "$1" == "${2%/}"/* ]]; }

# 1. Chaque racine existe.
_liens_ctrl_racines() {
	local e nom r
	for e in "${LIENS_DISQUES[@]}"; do
		IFS=$'\t' read -r nom r _ <<<"$e"
		[ -d "$r" ] || point_attention "liens : racine absente : $r (disque $nom debranche, ou dossier .liens a creer)"
	done
}

# 2. linkDirs de config.js = <racine>/xseed de chaque disque ; un ancien dossier
# est tolere jusqu'a la migration.
_liens_ctrl_xseed() {
	local nom e r l a trouve
	local -a reel=() attendus=() anciens=()
	nom="$(_liens_nom_outil xseed)"
	if [ -z "$nom" ]; then
		log "liens : outil xseed non declare dans liens.toml : linkDirs non controles."
		return 0
	fi
	if [ ! -r "$CROSS_SEED_CONFIG" ]; then
		log "liens : config.js illisible ($CROSS_SEED_CONFIG) : linkDirs non controles."
		return 0
	fi
	mapfile -t reel < <(xseed_liens_dossiers)
	for e in "${LIENS_DISQUES[@]}"; do
		IFS=$'\t' read -r _ r _ <<<"$e"
		attendus+=("$r/$nom")
	done
	for e in "${LIENS_ANCIENS[@]}"; do
		IFS=$'\t' read -r l a <<<"$e"
		[ "$l" = xseed ] && anciens+=("$a")
	done
	for a in "${attendus[@]}"; do
		trouve=non
		for l in "${reel[@]}"; do _liens_norm "$l"; [ "$_LIENS_NORM" = "$a" ] && trouve=oui; done
		[ "$trouve" = oui ] ||
			point_attention "liens : dossier attendu absent des linkDirs de config.js : $a (cross-seed n'y creera aucun lien ; a ajouter a linkDirs)"
	done
	for l in "${reel[@]}"; do
		_liens_norm "$l"; l="$_LIENS_NORM"
		trouve=non
		for a in "${attendus[@]}" "${anciens[@]}"; do [ "$l" = "$a" ] && trouve=oui; done
		[ "$trouve" = oui ] ||
			point_attention "liens : linkDir de config.js absent de liens.toml : $l (ni <racine>/$nom d'un disque, ni ancien dossier declare)"
	done
}

# _liens_vers_hote <chemin conteneur> : chemin de l'hote, d'apres les montages
# du conteneur (MONTAGES_SRC / MONTAGES_DST, le plus long prefixe l'emporte).
# Rend 1 si aucun montage ne le couvre.
_liens_vers_hote() {
	local chemin="$1" i meilleur=-1 longueur=0
	for i in "${!_LIENS_MONT_DST[@]}"; do
		if _liens_sous "$chemin" "${_LIENS_MONT_DST[$i]}" && [ "${#_LIENS_MONT_DST[$i]}" -gt "$longueur" ]; then
			meilleur=$i; longueur=${#_LIENS_MONT_DST[$i]}
		fi
	done
	[ "$meilleur" -ge 0 ] || return 1
	printf '%s%s\n' "${_LIENS_MONT_SRC[$meilleur]%/}" "${chemin#"${_LIENS_MONT_DST[$meilleur]%/}"}"
}

# _liens_montages_extra : ajoute les entrees « conteneur=hote » de
# LIENS_RELEASES_MONTAGES (separees par « ; » ou un saut de ligne : un chemin peut
# contenir des espaces) a _LIENS_MONT_SRC / _LIENS_MONT_DST. Jamais de
# developpement de chemin : un « * » reste un « * » (read -a, pas de mot non cite).
_liens_montages_extra() {
	local m d s
	local -a entrees=() parts=()
	while IFS= read -r m; do
		IFS=';' read -ra parts <<<"$m"
		entrees+=("${parts[@]}")
	done <<<"$LIENS_RELEASES_MONTAGES"
	for m in "${entrees[@]}"; do
		[[ "$m" == /*=/* ]] || continue
		# Deux cotes normalises (« / » final, « // », « /./ » ; « / » seul garde) :
		# sinon un faux « aucun volume ne le couvre »
		_liens_norm "${m%%=*}"; d="$_LIENS_NORM"
		_liens_norm "${m#*=}"; s="$_LIENS_NORM"
		_LIENS_MONT_DST+=("$d"); _LIENS_MONT_SRC+=("$s")
	done
}

# 3. Dossiers de release (lecture seule ; desactive tant que LIENS_RELEASES_CONTENEUR est vide).
# Le script LIENS_RELEASES_SCRIPT, lance dans le conteneur, donne un dossier par
# ligne (« chemin » ou « etiquette<TAB>chemin ») ; rien d'autre n'est lu.
_LIENS_MONT_SRC=() _LIENS_MONT_DST=()
# _liens_delai_valide <v> : entier de 1 a 600 (secondes).
_liens_delai_valide() {
	local LC_ALL=C
	[[ "$1" =~ ^([1-9]|[1-9][0-9]|[1-5][0-9][0-9]|600)$ ]]
}
_liens_ctrl_releases() {
	local conteneur="$LIENS_RELEASES_CONTENEUR" script="$LIENS_RELEASES_SCRIPT" montages sortie champ chemin hote src dst e k p nom base rc
	local conformes=0 tolerees=0 ecarts=0 ok_
	local -a bases=() anciens=() utilisateur=()
	if [ -z "$conteneur" ]; then
		log "liens : controle des dossiers de release desactive (LIENS_RELEASES_CONTENEUR vide)."
		return 0
	fi
	nom="$(_liens_nom_outil "$LIENS_RELEASES_OUTIL")"
	if [ -z "$nom" ]; then
		log "liens : outil $LIENS_RELEASES_OUTIL non declare dans [outils] de liens.toml : dossiers de release non controles."
		return 0
	fi
	if [ -z "$script" ] || [ ! -r "$script" ]; then
		log "liens : script de lecture des releases illisible (LIENS_RELEASES_SCRIPT) : dossiers de release non controles."
		return 0
	fi
	if ! _liens_delai_valide "$LIENS_DELAI"; then
		warn "liens : LIENS_DELAI invalide ($LIENS_DELAI : entier de 1 a 600 attendu, en secondes) : dossiers de release non controles."
		return 0
	fi
	if ! command -v docker >/dev/null 2>&1; then
		log "liens : docker absent : dossiers de release non controles."
		return 0
	fi
	# Conteneurs seulement (pas une image du meme nom), et borne dans le temps
	montages="$(timeout -k 5 "$LIENS_DELAI" docker container inspect \
		--format '{{range .Mounts}}{{.Source}}{{"\t"}}{{.Destination}}{{"\n"}}{{end}}' -- "$conteneur" 2>/dev/null)"; rc=$?
	if [ "$rc" -eq 124 ]; then
		warn "liens : delai depasse (${LIENS_DELAI} s, LIENS_DELAI) pour interroger Docker sur $conteneur : dossiers de release non controles."
		return 0
	elif [ "$rc" -ne 0 ]; then
		log "liens : conteneur $conteneur absent (ou Docker arrete) : dossiers de release non controles."
		return 0
	fi
	[ -z "$LIENS_RELEASES_UTILISATEUR" ] || utilisateur=(-u "$LIENS_RELEASES_UTILISATEUR")
	sortie="$(timeout -k 5 "$LIENS_DELAI" docker exec -i "${utilisateur[@]}" "$conteneur" python - <"$script" 2>/dev/null | tr -d '\0'; exit "${PIPESTATUS[0]}")"; rc=$?
	if [ "$rc" -eq 124 ]; then
		warn "liens : delai depasse (${LIENS_DELAI} s, LIENS_DELAI) pour lire les dossiers de release dans $conteneur : non controles."
		return 0
	elif [ "$rc" -ne 0 ]; then
		warn "liens : lecture des dossiers de release impossible dans $conteneur (code $rc : conteneur arrete, script en erreur) : non controles."
		return 0
	fi
	# Sortie du conteneur = donnee non fiable : ni sequence ANSI ni caractere de
	# controle (hors tabulation et saut de ligne) dans le journal et les points d'attention.
	sortie="$(printf '%s\n' "$sortie" | LC_ALL=C sed -e $'s|\x1b\\[[0-?]*[ -/]*[@-~]||g' -e $'s/[\\x00-\\x08\\x0b-\\x1f\\x7f]//g')"
	_LIENS_MONT_SRC=() _LIENS_MONT_DST=()
	_liens_montages_extra
	while IFS=$'\t' read -r src dst; do
		[ -n "$dst" ] || continue
		_LIENS_MONT_SRC+=("$src"); _LIENS_MONT_DST+=("$dst")
	done <<<"$montages"
	for e in "${LIENS_DISQUES[@]}"; do
		IFS=$'\t' read -r _ p _ <<<"$e"
		bases+=("$p/$nom")
	done
	for e in "${LIENS_ANCIENS[@]}"; do
		IFS=$'\t' read -r k p <<<"$e"
		[ "$k" = "$LIENS_RELEASES_OUTIL" ] && anciens+=("$p")
	done
	while IFS=$'\t' read -r champ chemin; do
		[ -n "$champ" ] || continue
		if [ -z "$chemin" ]; then chemin="$champ"; champ="release"; fi
		if ! hote="$(_liens_vers_hote "$chemin")"; then
			point_attention "liens : releases $champ = $chemin : aucun volume du conteneur ne le couvre (non traduisible en chemin de l'hote)"
			ecarts=$((ecarts + 1)); continue
		fi
		_liens_norm "$hote"; hote="$_LIENS_NORM"   # « .. » ne doit pas sortir de <racine>/<outil>
		ok_=non
		for base in "${bases[@]}"; do
			if _liens_sous "$hote" "$base"; then ok_=conforme; break; fi
		done
		if [ "$ok_" = non ]; then
			for base in "${anciens[@]}"; do
				if _liens_sous "$hote" "$base"; then ok_=ancien; break; fi
			done
		fi
		case "$ok_" in
		conforme) conformes=$((conformes + 1)) ;;
		ancien) tolerees=$((tolerees + 1)); log "liens : releases $champ : ancien dossier ($hote), tolere jusqu'a la migration." ;;
		*)
			point_attention "liens : releases $champ = $hote : hors de <racine>/$nom d'un disque de liens.toml (et d'aucun ancien dossier declare)"
			ecarts=$((ecarts + 1)) ;;
		esac
	done <<<"$sortie"
	noter_bilan "liens : releases" "$conformes conforme(s), $tolerees ancien(s) toleres, $ecarts ecart(s)"
}

# 4. Droits : aucun dossier de liens ne doit appartenir au compte interdit
# (root : cross-seed tourne en root et en a deja cree) ; les ACL par defaut
# posees sur la racine et sur <racine>/<outil> doivent rester (elles font
# heriter les droits de l'utilisateur aux dossiers que root y cree).
_liens_ctrl_droits() {
	local d n premier e r fiables o nom k p
	local -a dossiers=() acl=()
	local -A vus=()
	local rappel=""
	[ "$LIENS_PROPRIETAIRE_INTERDIT" != root ] || rappel=" cross-seed tourne en root ;"
	if ! id -u "$LIENS_PROPRIETAIRE_INTERDIT" >/dev/null 2>&1; then
		log "liens : compte $LIENS_PROPRIETAIRE_INTERDIT inconnu : proprietaires non controles."
	else
		# Racines et anciens dossiers seulement : <racine>/<outil>/<tracker> est a
		# profondeur 3 ; un dossier n'est ainsi signale qu'une fois.
		for d in "${LIENS_DISQUES[@]}"; do IFS=$'\t' read -r _ r _ <<<"$d"; dossiers+=("$r"); done
		for e in "${LIENS_ANCIENS[@]}"; do IFS=$'\t' read -r k p <<<"$e"; dossiers+=("$p"); done
		for d in "${dossiers[@]}"; do
			if [ ! -d "$d" ] || [ -n "${vus[$d]:-}" ]; then continue; fi
			vus[$d]=1
			n=0 premier=""
			while IFS= read -r -d '' e; do
				[ -n "$premier" ] || premier="$e"
				n=$((n + 1))
			done < <(find "$d" -maxdepth 3 -type d -user "$LIENS_PROPRIETAIRE_INTERDIT" -print0 2>/dev/null)
			[ "$n" -eq 0 ] ||
				point_attention "liens : $n dossier(s) appartenant a $LIENS_PROPRIETAIRE_INTERDIT sous $d (par ex. $premier) :${rappel} verifier le proprietaire et les ACL par defaut"
		done
	fi
	[ "$LIENS_ACL" = oui ] || return 0
	command -v getfacl >/dev/null 2>&1 || { log "liens : getfacl absent : ACL par defaut non controlees."; return 0; }
	for e in "${LIENS_DISQUES[@]}"; do
		IFS=$'\t' read -r _ r _ fiables <<<"$e"
		[ "$fiables" = oui ] || continue   # montage SMB : pas d'ACL POSIX
		acl=("$r")
		for o in "${LIENS_OUTILS_CLES[@]}"; do
			nom="$(_liens_nom_outil "$o")"
			[ -n "$nom" ] && acl+=("$r/$nom")
		done
		for d in "${acl[@]}"; do
			[ -d "$d" ] || continue
			getfacl -p -d -- "$d" 2>/dev/null | grep -q '^user::' ||
				point_attention "liens : sans ACL par defaut : $d (les dossiers que root y cree n'heriteraient plus des droits de l'utilisateur)"
		done
	done
}

# 5. Rapport d'espace par disque et par outil.
# _liens_ligne_espace <libelle> <oui|non : inodes fiables> <dossier>
# Fichiers, espace reel (chaque inode une fois : espace_reel_h), et espace
# propre : celui des inodes dont tous les noms sont dans ce dossier (les
# retirer libere de la place ; un lien vers des donnees d'ailleurs ne coute rien).
_liens_ligne_espace() {
	local libelle="$1" fiables="$2" d="$3" n propre reel
	reel="$(espace_reel_h "$d")"
	# find : numero d'inode, nombre de noms, blocs de 512 octets ; awk : nombre de
	# fichiers, Kio des inodes dont tous les noms sont dans ce dossier.
	read -r n propre < <(find "$d" -type f -printf '%i %n %b\n' 2>/dev/null | LC_ALL=C awk '
		{ c[$1]++; nl[$1] = $2; b[$1] = $3; f++ }
		END { for (i in c) if (c[i] == nl[i]) p += b[i] / 2; printf "%d %d\n", f, p }')
	if [ "$fiables" = oui ]; then
		noter_bilan "$libelle" "$n fichier(s), $reel (dedoublonne), dont $(kio_h "$propre") a eux seuls (aucun autre nom hors du dossier)"
	else
		noter_bilan "$libelle" "$n fichier(s), $reel (dedoublonne) ; inodes non fiables : espace propre non calcule"
	fi
}

_liens_rapport_espace() {
	local e nom r fiables i cle onom d k p
	local -a dossiers
	for e in "${LIENS_DISQUES[@]}"; do
		IFS=$'\t' read -r nom r _ fiables <<<"$e"
		dossiers=()
		for i in "${!LIENS_OUTILS_CLES[@]}"; do
			cle="${LIENS_OUTILS_CLES[$i]}" onom="${LIENS_OUTILS_NOMS[$i]}"
			d="$r/$onom"
			[ -d "$d" ] || continue
			dossiers+=("$d")
			_liens_ligne_espace "liens $nom $cle" "$fiables" "$d"
		done
		[ "${#dossiers[@]}" -gt 1 ] && noter_bilan "liens $nom (total)" "$(espace_reel_h "${dossiers[@]}")"
	done
	# Un ancien dossier prend le nom et la fiabilite des inodes du disque (de
	# liens.toml) qui porte le meme systeme de fichiers ; sans disque trouve,
	# par prudence, inodes non fiables.
	for e in "${LIENS_ANCIENS[@]}"; do
		IFS=$'\t' read -r k p <<<"$e"
		[ -d "$p" ] || continue
		nom="?" fiables=non
		for d in "${LIENS_DISQUES[@]}"; do
			IFS=$'\t' read -r onom r _ cle <<<"$d"
			if meme_fs "$p" "$r"; then nom="$onom" fiables="$cle"; break; fi
		done
		_liens_ligne_espace "liens $nom ancien $k $p" "$fiables" "$p"
	done
	return 0
}

# liens_controler : controle de coherence entre liens.toml et ce qui s'en sert,
# en lecture seule. Tout ecart est un point d'attention, jamais un echec ;
# configuration absente ou illisible : etape ignoree, avec la raison.
# A appeler hors run_etape (les points d'attention doivent rester dans ce shell).
liens_controler() {
	local libelle="liens physiques : coherence" rc
	liens_charger; rc=$?
	case $rc in
	0) ;;
	1) ignorer_etape "$libelle" "configuration absente ou illisible : $LIENS_CONFIG (LIENS_CONFIG)"; return 0 ;;
	*) ignorer_etape "$libelle" "configuration invalide (TOML), ou python3 >= 3.11 absent : $LIENS_CONFIG"; return 0 ;;
	esac
	if [ ${#LIENS_DISQUES[@]} -eq 0 ]; then
		ignorer_etape "$libelle" "aucun [[disque]] dans $LIENS_CONFIG"
		return 0
	fi
	step "$libelle (${#LIENS_DISQUES[@]} disque(s))"
	_liens_ctrl_racines
	_liens_ctrl_xseed
	_liens_ctrl_releases
	_liens_ctrl_droits
	_liens_rapport_espace
	ok "$libelle -- controles faits"
}
