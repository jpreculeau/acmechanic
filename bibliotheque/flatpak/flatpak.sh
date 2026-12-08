#!/usr/bin/env bash
# flatpak.sh - Maintenance des applications Flatpak.
#
# Meme traitement que les services Docker : sauvegarde de la configuration
# avant mise a jour, mise a jour, puis verification.
#
# Les donnees d'une application Flatpak vivent dans
# ~/.var/app/<identifiant>/ : config (parametres), data (etat de
# l'application) et cache (jetable, non sauvegarde).
#
# Les applications a sauvegarder sont declarees dans FLATPAK_SAUVEGARDES
# (voir config.sh / local.conf). Les autres sont simplement mises a jour.
#
# Fermer une application peut gener des services qui s'en servent (un
# client torrent et son API) : FLATPAK_PAUSE suspend leurs minuteries
# systemd --user pendant la coupure, FLATPAK_CLIENT_TORRENT y tient le
# verrou du client torrent (lib/xseed.sh), et la relance est controlee
# (FLATPAK_LANCEUR, stabilite verifiee, second essai). Voir README.
#
# Installation : ln -s ../bibliotheque/flatpak services/flatpak
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -uo pipefail

SERVICE_NAME="flatpak"
: "${ACMECHANIC_HOME:=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)}"
# shellcheck source=../../lib/service.sh
source "${ACMECHANIC_HOME}/lib/service.sh"
# qbit_verrou / qbit_liberer : verrou du client torrent (voir FLATPAK_CLIENT_TORRENT).
# shellcheck source=../../lib/xseed.sh
source "${ACMECHANIC_HOME}/lib/xseed.sh"
: "${FLATPAK_CLIENT_TORRENT:=}" "${FLATPAK_PAUSE_DELAI:=900}"

titre "MAINTENANCE DES APPLICATIONS FLATPAK"

# Reglages de coupure (local.conf) : tableaux associatifs (declare -gA). Un
# tableau ordinaire ne se convertit pas, et ses cles seraient evaluees comme
# des expressions arithmetiques : arret explicite plutot qu'une panne obscure.
for _reglage in FLATPAK_PAUSE FLATPAK_LANCEUR; do
	if declare -p "$_reglage" >/dev/null 2>&1 && [[ "$(declare -p "$_reglage")" != "declare -A"* ]]; then
		err "$_reglage doit etre un tableau associatif (declare -gA $_reglage=(...)), arret."
		exit 1
	fi
done
unset _reglage
declare -gA FLATPAK_PAUSE FLATPAK_LANCEUR

# Valide avant toute action : une valeur non entiere ferait echouer le calcul
# de l'echeance et la mise a jour partirait sans sauvegarde a froid.
if [[ ! "$FLATPAK_PAUSE_DELAI" =~ ^[0-9]+$ ]]; then
	err "FLATPAK_PAUSE_DELAI invalide (« $FLATPAK_PAUSE_DELAI ») : entier de secondes attendu, arret."
	exit 1
fi

if ! command -v flatpak >/dev/null 2>&1; then
	err "Flatpak n'est pas installe, rien a faire."
	exit 0
fi

# --- Suivi des applications tuées pour la sauvegarde ---
# flatpak.sh ferme (flatpak kill) les applications declarees qui
# tournaient, afin de copier leur configuration a froid. On retient
# ici celles qu'ON a fermees, pour les relancer a la fin (toutes : elles
# etaient ouvertes, on les rouvre).
TYPES_APPS_TUEES=()

# --- Coupure : minuteries suspendues, verrou du client torrent ---
# Avant de fermer une application declaree : suspendre les minuteries qui
# en dependent (FLATPAK_PAUSE) et attendre la fin de leur passage, puis, pour
# le client torrent, prendre le verrou exclusif (les lecteurs de son API
# finissent, les suivants attendent la relance). Tout est rendu a la fin, ou
# a la sortie du script quelle qu'elle soit (trap EXIT ci-dessous).
UNITES_SUSPENDUES=()

# appli_active <appid> : l'application tourne (flatpak ps : un processus
# homonyme hors Flatpak, binaire natif ou conteneur, ne compte pas).
# grep sans -q : il lit toute la sortie. Avec -q, il sort a la premiere
# correspondance ; flatpak ps peut alors mourir de SIGPIPE et, sous
# pipefail, l'application active passerait pour arretee.
appli_active() {
	flatpak ps --columns=application 2>/dev/null | grep -xF -- "$1" >/dev/null
}

# attendre_unite_finie <unite> <delai> : 0 quand l'unite est inactive ou en
# echec ; 1 au-dela du delai, ou etat illisible (dans le doute, on ne coupe pas).
attendre_unite_finie() {
	local unite="$1" delai="$2" debut=$SECONDS etat
	while :; do
		etat="$(systemctl --user show -p ActiveState --value "$unite" 2>/dev/null)"
		case "$etat" in
		inactive | failed) return 0 ;;
		"") warn "$unite : etat illisible (systemctl --user)"; return 1 ;;
		esac
		[ $((SECONDS - debut)) -lt "$delai" ] || return 1
		[ $((SECONDS - debut)) -eq 0 ] && log "$unite en cours ($etat) : attente de la fin de son passage (${delai}s au plus)..."
		sleep 5
	done
}

# suspendre_unites <appid> <echeance> : 0 si toutes les minuteries actives
# sont suspendues et leurs unites au repos avant <echeance> (valeur de
# SECONDS) ; 1 sinon (deja suspendues : rendues par reprendre_unites). Une
# minuterie deja arretee (a la main) est laissee telle quelle, jamais reprise ;
# son unite, lancee a la main peut-etre, est attendue quand meme.
suspendre_unites() {
	local minuterie unite reste charge etat filet
	local -a minuteries
	read -ra minuteries <<<"${FLATPAK_PAUSE[$1]:-}"
	for minuterie in "${minuteries[@]}"; do
		if [[ "$minuterie" != *.timer ]]; then
			warn "FLATPAK_PAUSE : « $minuterie » n'est pas une minuterie (.timer), ignoree."
			continue
		fi
		# Etat lu, pas devine : bus utilisateur injoignable (lancement hors
		# session) = etat vide = on ne coupe pas.
		charge="$(systemctl --user show -p LoadState --value "$minuterie" 2>/dev/null)"
		etat="$(systemctl --user show -p ActiveState --value "$minuterie" 2>/dev/null)"
		if [ -z "$charge" ] || [ -z "$etat" ]; then
			warn "$minuterie : etat illisible (systemctl --user) : coupure refusee."
			return 1
		elif [ "$charge" = not-found ]; then
			warn "$minuterie : minuterie inconnue de systemd --user, ignoree."
			continue
		elif [ "$etat" != active ]; then
			log "$minuterie deja arretee : laissee telle quelle."
		elif ! systemctl --user stop "$minuterie" 2>/dev/null; then
			warn "$minuterie : suspension impossible (systemctl --user stop)"
			return 1
		else
			UNITES_SUSPENDUES+=("$minuterie")
			# Filet si le script meurt sans trap (SIGKILL, OOM) : la minuterie
			# repart seule apres le pire cas de la coupure ; desarme a la reprise.
			# Un filet deja declenche reste charge : on le decharge d'abord.
			# Pire cas : tout le budget du service, plus l'attente de la coupure.
			filet=$((FLATPAK_PAUSE_DELAI * 2 + 3600))
			[[ "${DELAI_SERVICE:-}" =~ ^[1-9][0-9]*$ ]] &&
				[ $((DELAI_SERVICE + FLATPAK_PAUSE_DELAI + 600)) -gt "$filet" ] &&
				filet=$((DELAI_SERVICE + FLATPAK_PAUSE_DELAI + 600))
			systemctl --user stop "reprise-${minuterie%.timer}.timer" 2>/dev/null
			systemd-run --user --quiet --collect --unit="reprise-${minuterie%.timer}" \
				--on-active="$filet" \
				systemctl --user start "$minuterie" >/dev/null 2>&1 4>&- 9>&- ||
				warn "$minuterie : filet de reprise non arme (systemd-run)"
			log "$minuterie suspendue pendant la coupure."
		fi
		unite="$(systemctl --user show -p Unit --value "$minuterie" 2>/dev/null)"
		[ -n "$unite" ] || continue
		reste=$(($2 - SECONDS)); [ "$reste" -gt 0 ] || reste=0
		if ! attendre_unite_finie "$unite" "$reste"; then
			warn "$unite toujours en cours (attente de ${FLATPAK_PAUSE_DELAI}s au plus pour la coupure)."
			return 1
		fi
	done
	return 0
}

# reprendre_unites [debut] : relance les minuteries suspendues a partir du
# rang <debut> (0 : toutes), et les retire de la liste (idempotent).
reprendre_unites() {
	local minuterie debut="${1:-0}"
	for minuterie in "${UNITES_SUSPENDUES[@]:debut}"; do
		systemctl --user stop "reprise-${minuterie%.timer}.timer" 2>/dev/null
		if systemctl --user start "$minuterie" 2>/dev/null; then
			log "$minuterie reprise."
		else
			point_attention "flatpak : $minuterie n'a pas pu etre reprise" \
				"systemctl --user start $(printf '%q' "$minuterie")" \
				"tant qu'elle est arretee, son service ne tourne plus" \
				"la minuterie repart (systemctl --user list-timers)"
		fi
	done
	UNITES_SUSPENDUES=("${UNITES_SUSPENDUES[@]:0:debut}")
}

# preparer_coupure <nom> <appid> : suspensions puis verrou ; 1 = ne pas fermer.
# Une seule echeance : minuteries et verrou se partagent FLATPAK_PAUSE_DELAI
# (le budget du service ne s'additionne pas).
preparer_coupure() {
	local echeance=$((SECONDS + FLATPAK_PAUSE_DELAI)) reste
	suspendre_unites "$2" "$echeance" || return 1
	[ "$2" = "$FLATPAK_CLIENT_TORRENT" ] || return 0
	reste=$((echeance - SECONDS))
	[ "$reste" -gt 0 ] || reste=0
	if ! qbit_verrou exclusif "$reste"; then
		warn "$1 : verrou du client torrent non obtenu en ${reste}s (cross-seed ou nettoyage encore en cours ?)."
		return 1
	fi
	return 0
}

# =====================================================================
# Relance des applications fermees pour la sauvegarde (definie avant le
# trap : fin_de_coupure s'en sert)
# =====================================================================
# Sans cette etape, elles resteraient eteintes apres Acmechanic. Une relance
# lancee a l'aveugle (setsid, sortie jetee) peut mourir en quelques secondes
# sans que le passage le voie : des heures sans client torrent. Desormais :
#   - lancement par systemd-run --user : environnement de la session (Wayland,
#     D-Bus) quel que soit le terminal du passage, hors du cgroup du passage,
#     sortie gardee au journal (journalctl --user -u <unite>) ;
#   - reussite = active, puis toujours active STABILITE s plus tard ;
#   - un second essai, puis etape en ECHEC et point d'attention.
STABILITE=20

# lancer_application <nom> <appid> <etiquette> : un lancement, sans attente.
# Pose UNITE_LANCEE (vide hors systemd), TRACE (ou lire sa sortie) et
# COMMANDE_RELANCE (a proposer en action).
UNITE_LANCEE="" TRACE="" COMMANDE_RELANCE=""
# commande_lancement <appid> : pose le tableau CMD_LANCEMENT et
# COMMANDE_RELANCE (la meme, pour bash -c). FLATPAK_LANCEUR : chemin d'un
# executable, sans argument (jamais decoupe ni evalue).
commande_lancement() {
	local lanceur="${FLATPAK_LANCEUR[$1]:-}"
	if [ -n "$lanceur" ]; then CMD_LANCEMENT=("$lanceur"); else CMD_LANCEMENT=(flatpak run "$1"); fi
	COMMANDE_RELANCE="systemd-run --user --collect --$(printf ' %q' "${CMD_LANCEMENT[@]}")"
}
lancer_application() {
	local nom="$1" appid="$2"
	local -a cmd
	commande_lancement "$appid"
	cmd=("${CMD_LANCEMENT[@]}")
	# Fichiers de session d'un lancement avorte (lockfile, ipc-socket) :
	# seulement si aucune instance ne tourne (deux instances, un profil).
	appli_active "$appid" || rm -f "$HOME/.var/app/$appid/config/"*"/lockfile" \
		"$HOME/.var/app/$appid/config/"*"/ipc-socket" 2>/dev/null
	# Nom d'unite valide quel que soit le nom court declare.
	UNITE_LANCEE="relance-${nom//[^A-Za-z0-9_.-]/_}-$EPOCHSECONDS-$3"
	# 4>&- 9>&- : aucun verrou du script ne doit survivre dans l'application.
	if command -v systemd-run >/dev/null 2>&1 &&
		systemd-run --user --quiet --collect --unit="$UNITE_LANCEE" -- "${cmd[@]}" \
			</dev/null >/dev/null 2>&1 4>&- 9>&-; then
		TRACE="journalctl --user -u $UNITE_LANCEE"
	else
		UNITE_LANCEE=""
		setsid -f "${cmd[@]}" </dev/null >/dev/null 2>&1 4>&- 9>&-
		TRACE="aucune trace (lancement hors systemd)"
	fi
}

# relancer_application <nom> <appid> : 0 relancee et stable ; 1 sinon.
relancer_application() {
	local nom="$1" appid="$2" essai i total
	for essai in 1 2; do
		# Essai 2 : l'essai 1 a peut-etre seulement tarde ; on l'arrete
		# avant d'en lancer un autre. flatpak run place l'application dans
		# son propre scope (app-flatpak-<appid>-N) : arreter l'unite ne
		# suffit pas, flatpak kill l'atteint.
		if [ "$essai" -eq 2 ]; then
			[ -n "$UNITE_LANCEE" ] && systemctl --user stop "$UNITE_LANCEE" 2>/dev/null
			flatpak kill "$appid" 2>/dev/null
			# Instance unique : un lancement vers une instance mourante lui
			# passerait la main par IPC et se fermerait aussitot.
			for i in 1 2 3 4 5; do appli_active "$appid" || break; sleep 2; done
		fi
		lancer_application "$nom" "$appid" "$essai"
		# Montage du runtime (bwrap) lent sur ARM : 50-90 s mesurees.
		total=0
		for i in 3 4 4 5 5 6 7 8 8 10 12 15 20; do
			sleep "$i"; total=$((total + i))
			appli_active "$appid" && break
		done
		if appli_active "$appid"; then
			sleep "$STABILITE"
			if appli_active "$appid"; then
				ok "$nom relancee (active apres ~${total}s, stable ${STABILITE}s, essai $essai)"
				return 0
			fi
			warn "$nom : essai $essai, demarree puis arretee en moins de ${STABILITE}s ; sortie : $TRACE"
		else
			warn "$nom : essai $essai, pas active apres ${total}s ; sortie : $TRACE"
		fi
	done
	# Dans le sous-shell de run_etape : sous Acmechanic, le point d'attention
	# va dans le fichier partage ; lance seul, il n'est qu'au journal.
	point_attention "flatpak : $nom ne redemarre pas apres la maintenance (sortie : $TRACE)" \
		"$COMMANDE_RELANCE" \
		"tant qu'elle est arretee, les services qui en dependent ne font rien" \
		"$nom tourne de nouveau (flatpak ps)"
	return 1
}

# fermees_utilisateur : 0 si chaque application fermee est installee pour
# l'utilisateur (sa mise a jour est alors faite par l'etape --user).
fermees_utilisateur() {
	local entree liste
	liste="$(flatpak list --user --app --columns=application 2>/dev/null)"
	for entree in "${TYPES_APPS_TUEES[@]}"; do
		grep -xF -- "${entree##*|}" <<<"$liste" >/dev/null || return 1
	done
	return 0
}

# RELANCE_FAITE : non (pas commencee), en_cours (relance controlee lancee,
# peut-etre interrompue), oui (finie).
relancer_applications() {
	[ "$RELANCE_FAITE" = non ] || return 0
	[ ${#TYPES_APPS_TUEES[@]} -gt 0 ] || { RELANCE_FAITE=oui; return 0; }
	RELANCE_FAITE=en_cours
	echo
	log "Relance des applications fermees pour la sauvegarde :"
	local entree nom appid
	for entree in "${TYPES_APPS_TUEES[@]}"; do
		nom="${entree%%|*}"
		appid="${entree##*|}"
		if appli_active "$appid"; then
			log "  $nom : deja active, rien a faire."
			continue
		fi
		run_etape "$nom : relance" 400 relancer_application "$nom" "$appid"
	done
	RELANCE_FAITE=oui
}

# fin_de_coupure : client relance (ou relance abandonnee) : on rend tout.
# Sur une sortie avant la relance (interruption, delai du service depasse),
# les applications fermees sont
# relancees sans controle, et c'est signale. Sortie PENDANT la relance
# controlee : un lancement est peut-etre en cours (montage bwrap) ; on ne
# relance pas par-dessus, on signale avec la commande.
RELANCE_FAITE=non
fin_de_coupure() {
	local entree nom appid
	if [ "$RELANCE_FAITE" != oui ] && [ ${#TYPES_APPS_TUEES[@]} -gt 0 ]; then
		for entree in "${TYPES_APPS_TUEES[@]}"; do
			nom="${entree%%|*}" appid="${entree##*|}"
			appli_active "$appid" && continue
			if [ "$RELANCE_FAITE" = en_cours ]; then
				commande_lancement "$appid"
				point_attention "flatpak : relance de $nom interrompue, $nom peut-etre arretee" \
					"$COMMANDE_RELANCE" "la maintenance s'est arretee pendant la relance controlee" \
					"$nom tourne de nouveau (flatpak ps)"
				continue
			fi
			lancer_application "$nom" "$appid" interruption
			point_attention "flatpak : $nom relancee sans controle apres une interruption" \
				"flatpak ps" "la maintenance s'est arretee avant la relance controlee" \
				"$nom figure dans la liste"
		done
		RELANCE_FAITE=oui
	fi
	qbit_liberer
	reprendre_unites
}
trap 'fin_de_coupure; declare -F _maintenance_sortie >/dev/null && _maintenance_sortie' EXIT

# Capture des versions avant mise a jour (par application declaree).
declare -A VER_AVANT
for entree in "${FLATPAK_SAUVEGARDES[@]}"; do
	nom="${entree%%:*}"
	appid="${entree##*:}"
	VER_AVANT[$nom]="$(version_flatpak "$appid" 2>/dev/null || echo "?")"
done

# --- Inventaire ---
log "Applications installees :"
flatpak list --app --columns=application,version,branch 2>/dev/null | sed 's/^/    /'

# =====================================================================
# 0. Y a-t-il quelque chose a mettre a jour ?
# =====================================================================
# Fermer les applications declarees (sauvegarde a froid) puis les
# relancer coute ~50-90 s a CHAQUE run, meme quand rien n'a change.
# On demande donc d'abord au registre s'il existe des mises a jour :
# sinon on saute sauvegarde (donc la fermeture des applications), mise a
# jour, nettoyage et verification.
#
# `remote-ls --updates` liste ce qui a une version plus recente, runtimes
# inclus (un runtime obsolete peut empecher une application de
# demarrer). Sortie vide ou erreur (hors ligne) => rien
# a faire, et de toute facon `flatpak update` echouerait.
# Les deux interrogations (utilisateur / systeme) sont independantes :
# lancees en parallele, le temps d'attente est divise par 2.
fichier_temp _MAJ_USER
fichier_temp _MAJ_SYS
timeout 60 flatpak remote-ls --updates --user >"$_MAJ_USER" 2>/dev/null &
_pid_user=$!
timeout 60 flatpak remote-ls --updates --system >"$_MAJ_SYS" 2>/dev/null &
_pid_sys=$!
wait "$_pid_user" "$_pid_sys"
MAJ_LISTE="$(cat "$_MAJ_USER" "$_MAJ_SYS")"
if [ -n "${MAJ_LISTE//[[:space:]]/}" ]; then
	MAJ_DISPONIBLE=true
	log "Mises a jour Flatpak disponibles :"
	echo "$MAJ_LISTE" | sed '/^[[:space:]]*$/d; s/^/    /'
else
	MAJ_DISPONIBLE=false
	log "Aucune mise a jour Flatpak disponible."
fi

# Une mise a jour de RUNTIME ne justifie pas de fermer une application :
# on ne ferme (et donc sauvegarde a froid) que si la mise a jour concerne
# une application declaree dans FLATPAK_SAUVEGARDES.
# grep <<< plutot que echo | grep -q : sous pipefail, un grep -q qui sort
# tot ferait mourir echo de SIGPIPE (sortie > 64 Kio) et passer a tort.
MAJ_APPS_DECLAREES=false
for entree in "${FLATPAK_SAUVEGARDES[@]}"; do
	if grep -qF -- "${entree##*:}" <<<"$MAJ_LISTE"; then
		MAJ_APPS_DECLAREES=true
		break
	fi
done
if [ "$MAJ_DISPONIBLE" = true ] && [ "$MAJ_APPS_DECLAREES" != true ]; then
	log "Mises a jour limitees aux runtimes : aucune application n'est fermee."
fi

# =====================================================================
# 1. Sauvegarde des applications declarees
# =====================================================================
# Les identifiants Flatpak contiennent des points, inutilisables comme
# nom de service : on utilise le nom court declare dans FLATPAK_SAUVEGARDES.
sauvegarder_applications() {
	local entree nom appid dossier suspendues_avant
	for entree in "${FLATPAK_SAUVEGARDES[@]}"; do
		nom="${entree%%:*}"
		appid="${entree##*:}"
		dossier="$HOME/.var/app/$appid"

		if ! flatpak info "$appid" >/dev/null 2>&1; then
			ignorer_etape "$nom : sauvegarde" "application $appid non installee"
			continue
		fi

		if [ ! -d "$dossier" ]; then
			ignorer_etape "$nom : sauvegarde" "aucune donnee dans $dossier"
			continue
		fi

		# L'application doit etre fermee : ses fichiers de configuration
		# sont reecrits a la fermeture, une copie a chaud peut etre incoherente.
		if appli_active "$appid"; then
			suspendues_avant=${#UNITES_SUSPENDUES[@]}
			if ! preparer_coupure "$nom" "$appid"; then
				COUPURE_REFUSEE="$nom"
				return 1
			fi
			log "$nom est en cours d'execution, fermeture pour la sauvegarde..."
			# Notee AVANT le kill : une interruption juste apres la laisserait
			# arretee sans relance. Encore active a la relance : rien a faire.
			TYPES_APPS_TUEES+=("$nom|$appid")
			flatpak kill "$appid" 2>/dev/null
			sleep 3
			if appli_active "$appid"; then
				warn "$nom ne s'est pas ferme : la sauvegarde peut etre incoherente."
				# Toujours en marche : ni verrou ni minuteries a retenir (les
				# siennes seulement : une autre application peut etre coupee).
				[ "$appid" = "$FLATPAK_CLIENT_TORRENT" ] && qbit_liberer
				reprendre_unites "$suspendues_avant"
			else
				ok "$nom ferme"
			fi
		fi

		# cache exclu : entierement reconstructible.
		# ipc-socket et lockfile exclus : fichiers de session sans interet.
		BACKUP_EXCLURE=(
			'cache'
			'*/ipc-socket'
			'*/lockfile'
			'*/.*-ipc-socket'
		)

		run_etape "$nom : sauvegarde de la configuration" 600 \
			creer_sauvegarde "$nom" "$dossier" config data
	done
}

# =====================================================================
# 2. Verification de l'integrite
# =====================================================================
verifier_integrite() {
	# flatpak repair --dry-run signale les installations incoherentes
	# sans rien modifier. C'est une verification, pas une reparation.
	local sortie
	sortie="$(flatpak repair --user --dry-run 2>&1)"
	if grep -qiE 'wrong|invalid|missing|corrupt' <<<"$sortie"; then
		warn "Anomalies signalees par flatpak :"
		# shellcheck disable=SC2001 # indentation de chaque ligne
		echo "$sortie" | sed 's/^/    /'
		return 1
	fi
	log "Aucune anomalie signalee."
	return 0
}

# =====================================================================
# 3. Mise a jour, nettoyage, verification
# =====================================================================
# budget_maj : pose limite (variable de l'appelant), delai d'une etape de mise
# a jour : 1800 s au plus, et assez court pour que la relance controlee
# (400 s) et une marge tiennent avant le timeout d'Acmechanic, si une relance
# reste a faire. DELAI_SERVICE non entier ou 0 (timeout 0 : sans limite) :
# 1800 s.
budget_maj() {
	local reserve=0
	[ "$RELANCE_FAITE" != oui ] && [ ${#TYPES_APPS_TUEES[@]} -gt 0 ] && reserve=450
	limite=1800
	[[ "${DELAI_SERVICE:-}" =~ ^[1-9][0-9]*$ ]] && limite=$((DELAI_SERVICE - SECONDS - reserve))
	[ "$limite" -le 1800 ] || limite=1800
}

mettre_a_jour_flatpak() {
	echo
	# Les applications installees pour l'utilisateur : aucun privilege requis.
	# Chaque mise a jour (utilisateur, puis systeme) est bornee au budget
	# restant du service (budget_maj).
	local limite
	budget_maj
	if [ "$limite" -ge 120 ]; then
		run_etape "Mise a jour des applications utilisateur" "$limite" \
			flatpak update -y --noninteractive --user
	else
		ignorer_etape "Mise a jour des applications utilisateur" \
			"reportee : budget du passage epuise (${DELAI_SERVICE}s)"
	fi
	# Applications fermees toutes installees pour l'utilisateur : la coupure
	# s'arrete ici, sans attendre les etapes systeme. Une application systeme
	# n'est relancee qu'apres sa propre mise a jour (plus bas).
	if fermees_utilisateur; then
		relancer_applications
		fin_de_coupure
	fi

	# Celles installees pour tout le systeme : sudo necessaire.
	budget_maj
	if ! sudo_disponible; then
		ignorer_etape "Mise a jour des applications systeme" "sudo indisponible sans mot de passe"
	elif [ "$limite" -ge 120 ]; then
		run_etape "Mise a jour des applications systeme" "$limite" \
			sudo -n flatpak update -y --noninteractive --system
	else
		ignorer_etape "Mise a jour des applications systeme" \
			"reportee : budget du passage epuise (${DELAI_SERVICE}s)"
	fi
	# Applications systeme fermees : relancees des leur mise a jour faite
	# (sans effet si la relance a deja eu lieu plus haut).
	relancer_applications
	fin_de_coupure

	run_etape "Suppression des dependances inutilisees" 900 \
		flatpak uninstall --unused -y --noninteractive --user

	if sudo_disponible; then
		run_etape "Suppression des dependances systeme inutilisees" 900 \
			sudo -n flatpak uninstall --unused -y --noninteractive --system
	fi

	run_etape "Verification de l'integrite des installations" 300 verifier_integrite
}

COUPURE_REFUSEE=""
if [ "$MAJ_APPS_DECLAREES" = true ]; then
	# Une application declaree va etre mise a jour : sauvegarde a froid
	# (donc fermeture) avant de toucher a quoi que ce soit. Si une coupure
	# n'est pas possible maintenant, rien n'est mis a jour : report au
	# passage suivant (les applications deja fermees sont relancees plus bas).
	if ! sauvegarder_applications; then
		MAJ_DISPONIBLE=false
		ignorer_etape "Mise a jour des applications Flatpak" \
			"reportee : $COUPURE_REFUSEE ne peut pas etre ferme maintenant (voir ci-dessus)"
		point_attention "flatpak : mise a jour reportee, $COUPURE_REFUSEE occupe" \
			"bash $(printf '%q' "$(readlink -f "${BASH_SOURCE[0]}")")" \
			"la mise a jour de $COUPURE_REFUSEE attend le prochain passage" \
			"sauvegarde, mise a jour et relance quand il est libre"
	fi
else
	ignorer_etape "Sauvegarde des applications declarees" \
		"aucune mise a jour les concernant (laissees en place)"
fi

if [ "$MAJ_DISPONIBLE" = true ]; then
	mettre_a_jour_flatpak
else
	ignorer_etape "Mise a jour des applications Flatpak" \
		"tout est deja a jour"
fi

# Rappel des versions apres mise a jour.
echo
log "Versions apres mise a jour :"
flatpak list --app --columns=application,version 2>/dev/null | sed 's/^/    /'

# Enregistrement des versions avant -> apres pour le bilan Acmechanic.
for entree in "${FLATPAK_SAUVEGARDES[@]}"; do
	nom="${entree%%:*}"
	appid="${entree##*:}"
	ver_apres="$(version_flatpak "$appid" 2>/dev/null || echo "?")"
	enregistrer_version "$nom" "${VER_AVANT[$nom]:-?}" "$ver_apres"
	# Une application a ete mise a jour si sa version a change.
	if [ "${VER_AVANT[$nom]:-?}" != "$ver_apres" ]; then
		NB_MAJ=$((NB_MAJ + 1))
	fi
done

relancer_applications
fin_de_coupure

bilan_service "Bilan de la maintenance Flatpak"
exit $?
