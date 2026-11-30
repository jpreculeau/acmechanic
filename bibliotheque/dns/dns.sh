#!/usr/bin/env bash
# dns.sh - Controle DNS en lecture seule : tunnels WireGuard, resolveurs,
# detection de blocage. Ne modifie rien, ne redemarre rien, n'envoie rien.
#
#   1. Tunnels (DNS_WG_INTERFACES) : l'interface existe et son dernier
#      handshake date de DNS_HANDSHAKE_MAX secondes au plus. Plusieurs
#      pairs : le plus recent compte (le tunnel est actif des qu'un pair
#      l'est). Un handshake date du futur (plus de 5 s) est un echec :
#      horloge a verifier.
#   2. Resolveurs (DNS_RESOLVEURS) : chacun repond NOERROR pour
#      DNS_DOMAINE_REFERENCE avec au moins une IPv4 (127.0.0.1 et 0.0.0.0
#      ne comptent pas). Un resolveur peut etre en IPv6 (2001:db8::53 ou
#      [2001:db8::53]:5335, sans zone « % » ni IPv4 embarquee) ; la question
#      reste de type A.
#   3. Blocage (DNS_BLOCAGE_DOMAINES) : aucun de ces domaines ne doit se
#      resoudre en 127.0.0.1 (reponse typique d'un filtre qui bloque) pour
#      le resolveur DNS_BLOCAGE_RESOLVEUR. NOERROR et NXDOMAIN sont des
#      reponses ; tout autre statut (SERVFAIL, REFUSED...) ou l'absence de
#      reponse rend la verification impossible, donc en echec.
#
# Chaque controle est une etape ; un controle en echec fait echouer le
# service (code de sortie = nombre d'echecs). Sans aucun reglage, le
# service n'a pas d'effet (code 0).
#
# Le handshake se lit par `sudo -n wg show <interface> latest-handshakes`
# (jamais d'invite de mot de passe) : une regle sudoers sans mot de passe
# limitee a cette commande suffit. Sans elle, l'etape echoue proprement.
# Seul l'horodatage est lu : aucune cle WireGuard n'est jamais affichee
# ni journalisee.
#
# Installation : ln -s "$PWD/bibliotheque/dns" services/dns
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -uo pipefail

SERVICE_NAME="dns"
: "${ACMECHANIC_HOME:=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)}"
# shellcheck source=../../lib/service.sh
source "${ACMECHANIC_HOME}/lib/service.sh"

# --- Reglages (surchargeables dans local.conf) ---------------------------------
# Interfaces WireGuard a surveiller, ex. DNS_WG_INTERFACES=(wg0)
if [[ -z "${DNS_WG_INTERFACES+x}" ]]; then DNS_WG_INTERFACES=(); fi
: "${DNS_HANDSHAKE_MAX:=300}"          # age maximal du handshake (s)
# Resolveurs a interroger : « adresse[:port] » (IPv4 ou nom d'hote ; port 53
# par defaut) ou IPv6, nue (port 53) ou « [adresse]:port », ex.
# DNS_RESOLVEURS=(192.0.2.53:5335 192.0.2.54 2001:db8::53 "[2001:db8::54]:5335")
if [[ -z "${DNS_RESOLVEURS+x}" ]]; then DNS_RESOLVEURS=(); fi
: "${DNS_DOMAINE_REFERENCE:=example.com}"   # domaine qui doit se resoudre
# Domaines qui ne doivent PAS se resoudre en 127.0.0.1, ex. (exemple.test)
if [[ -z "${DNS_BLOCAGE_DOMAINES+x}" ]]; then DNS_BLOCAGE_DOMAINES=(); fi
# Resolveur interroge pour ces domaines (defaut : le premier de DNS_RESOLVEURS)
: "${DNS_BLOCAGE_RESOLVEUR:=}"
: "${DNS_DELAI:=3}"                    # delai par sonde (s, de 1 a 60)
# -------------------------------------------------------------------------------

titre "CONTROLE DNS"

# --- Validation des reglages ---------------------------------------------------
# Rien n'est jamais evalue ; une valeur refusee est dite (echec). Un reglage
# unique refuse arrete le service ; une entree refusee d'une liste est
# ecartee, les autres controles tournent. Une chaine vide dans une liste est
# ignoree sans echec. Les classes de caracteres sont forcees en LC_ALL=C : un accent n'est
# jamais une lettre, quelle que soit la locale.

# refuser <reglage> <valeur> <attendu> : echec, valeur citee sans risque.
refuser() {
	local v
	printf -v v '%q' "${2:0:60}"
	err "reglage invalide : $1 : $v (attendu : $3)"
	NB_ECHEC=$((NB_ECHEC + 1))
}

# entier_valide <v> : entier de 1 a 999999.
entier_valide() {
	local LC_ALL=C
	[[ "$1" =~ ^[1-9][0-9]{0,5}$ ]]
}

# delai_valide <v> : entier de 1 a 60.
delai_valide() {
	local LC_ALL=C
	[[ "$1" =~ ^([1-9]|[1-5][0-9]|60)$ ]]
}

interface_valide() {
	local LC_ALL=C
	[[ "$1" =~ ^[A-Za-z0-9_=+.][A-Za-z0-9_=+.-]{0,14}$ ]]
}

# nom_valide <v> : nom d'hote ou de domaine (etiquettes de 63 caracteres au
# plus, sans « - » aux bords, sans « _ »), point final admis.
nom_valide() {
	local LC_ALL=C re
	re='^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\.?$'
	[ "${#1}" -le 253 ] && [[ "$1" =~ $re ]]
}

# ipv4_valide <v> : quatre octets de 0 a 255.
ipv4_valide() {
	local LC_ALL=C o
	local -a octets
	[[ "$1" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
	IFS=. read -ra octets <<<"$1"
	for o in "${octets[@]}"; do
		[ "$((10#$o))" -le 255 ] || return 1
	done
}

# ipv6_valide <v> : IPv6 en notation texte, sans zone (« % ») ni crochets ni
# IPv4 embarquee (« ::ffff:192.0.2.1 » est refusee : un resolveur s'ecrit en
# hexadecimal pur). Groupes de 1 a 4 chiffres hexadecimaux ; un seul « :: »,
# qui remplace au moins un groupe ; au plus 8 groupes. Bash pur, sans eval.
ipv6_valide() {
	local LC_ALL=C v="$1" h='[0-9A-Fa-f]{1,4}' re liste gauche droite t n
	[ "${#v}" -le 39 ] && [[ "$v" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
	[[ "$v" == *:::* ]] && return 1
	if [[ "$v" == *::* ]]; then
		gauche="${v%%::*}" droite="${v#*::}"
		[[ "$droite" == *::* ]] && return 1
		re="^($h(:$h){0,6})?$"
		[[ "$gauche" =~ $re ]] && [[ "$droite" =~ $re ]] || return 1
		n=0
		for liste in "$gauche" "$droite"; do
			[ -n "$liste" ] || continue
			t="${liste//[^:]/}"
			n=$((n + ${#t} + 1))
		done
		[ "$n" -le 7 ]
	else
		re="^$h(:$h){7}$"
		[[ "$v" =~ $re ]]
	fi
}

# resolveur_normalise <resolveur> : affiche « hote:port » (53 par defaut) ;
# « [ipv6]:port » pour une IPv6 ; code 1 si le format est refuse. Formes :
# IPv4 ou nom d'hote avec port facultatif ; IPv6 nue (port 53) ou entre
# crochets avec port facultatif. Un hote fait de chiffres et de points doit
# etre une IPv4 valide ; il ne commence jamais par « - ». Une chaine a deux
# « : » ou plus ne peut etre qu'une IPv6 nue (jamais « adresse:port » ambigu).
resolveur_normalise() {
	local LC_ALL=C hote port="53" v6="" re6='^\[([0-9A-Fa-f:]+)\](:([0-9]{1,5}))?$'
	if [[ "$1" =~ $re6 ]]; then
		hote="${BASH_REMATCH[1]}" v6=oui
		[ -z "${BASH_REMATCH[3]}" ] || port="${BASH_REMATCH[3]}"
	elif [[ "$1" == *:*:* ]]; then
		hote="$1" v6=oui
	else
		[[ "$1" =~ ^[^:]+(:[0-9]{1,5})?$ ]] || return 1
		hote="${1%%:*}"
		[[ "$1" == *:* ]] && port="${1##*:}"
	fi
	[ "$((10#$port))" -ge 1 ] && [ "$((10#$port))" -le 65535 ] || return 1
	if [ -n "$v6" ]; then
		ipv6_valide "$hote" || return 1
		printf '[%s]:%s\n' "$hote" "$((10#$port))"
		return
	fi
	if [[ "$hote" =~ ^[0-9.]+$ ]]; then
		ipv4_valide "$hote" || return 1
	else
		nom_valide "$hote" || return 1
	fi
	printf '%s:%s\n' "$hote" "$((10#$port))"
}

# Reglages uniques (dont DNS_BLOCAGE_RESOLVEUR) : un seul invalide fausserait
# les controles, donc arret en echec, sans rien lancer.
FORMAT_RESOLVEUR="adresse[:port] (IPv4 ou nom d'hote), IPv6 ou [adresse]:port (IPv6 sans zone ni IPv4 embarquee) ; port de 1 a 65535"
RESOLVEUR_BLOCAGE=""
delai_valide "$DNS_DELAI" || refuser DNS_DELAI "$DNS_DELAI" "entier de 1 a 60 (secondes)"
entier_valide "$DNS_HANDSHAKE_MAX" ||
	refuser DNS_HANDSHAKE_MAX "$DNS_HANDSHAKE_MAX" "entier de 1 a 999999 (secondes)"
nom_valide "$DNS_DOMAINE_REFERENCE" ||
	refuser DNS_DOMAINE_REFERENCE "$DNS_DOMAINE_REFERENCE" "nom de domaine"
if [ -n "$DNS_BLOCAGE_RESOLVEUR" ]; then
	RESOLVEUR_BLOCAGE="$(resolveur_normalise "$DNS_BLOCAGE_RESOLVEUR")" ||
		refuser DNS_BLOCAGE_RESOLVEUR "$DNS_BLOCAGE_RESOLVEUR" "$FORMAT_RESOLVEUR"
fi
if [ "$NB_ECHEC" -gt 0 ]; then
	bilan_service "Bilan DNS"
	exit $?
fi

INTERFACES=() RESOLVEURS=() DOMAINES=()
for valeur in "${DNS_WG_INTERFACES[@]}"; do
	[ -n "$valeur" ] || continue
	if interface_valide "$valeur"; then INTERFACES+=("$valeur")
	else refuser DNS_WG_INTERFACES "$valeur" "nom d'interface (15 caracteres au plus : lettres, chiffres, _ = + . -)"; fi
done
for valeur in "${DNS_RESOLVEURS[@]}"; do
	[ -n "$valeur" ] || continue
	if normalise="$(resolveur_normalise "$valeur")"; then RESOLVEURS+=("$normalise")
	else refuser DNS_RESOLVEURS "$valeur" "$FORMAT_RESOLVEUR"; fi
done
for valeur in "${DNS_BLOCAGE_DOMAINES[@]}"; do
	[ -n "$valeur" ] || continue
	if nom_valide "$valeur"; then DOMAINES+=("$valeur")
	else refuser DNS_BLOCAGE_DOMAINES "$valeur" "nom de domaine"; fi
done
if [ -z "$RESOLVEUR_BLOCAGE" ] && [ ${#RESOLVEURS[@]} -gt 0 ]; then
	RESOLVEUR_BLOCAGE="${RESOLVEURS[0]}"
fi

# --- Sondes ---------------------------------------------------------------------
# Elles tournent dans le sous-shell de run_etape (delai) : le journal dit la
# cause, le code de retour fait l'echec de l'etape.

# sonde <hote:port|[ipv6]:port> <nom> : interroge le type A et pose STATUT
# (statut de l'en-tete) et ADRESSES (IPv4 des enregistrements A). Code 0 pour NOERROR et
# NXDOMAIN, qui sont des reponses ; 1 sinon (SERVFAIL, REFUSED, aucune
# reponse...). Un « dig +short » rendrait 0 et vide dans tous ces cas.
# -r en premier : jamais le ~/.digrc de l'utilisateur ; delai de dig borne
# en plus par timeout.
sonde() {
	local ep="$1" nom="$2" sortie rc LC_ALL=C classe type adr hote
	local re='status: ([A-Z]+)'
	STATUT="" ADRESSES=()
	# « [ipv6]:port » : l'hote est ce qui est entre les crochets (dig prend
	# l'IPv6 sans crochets) ; sinon « hote:port ».
	if [[ "$ep" == \[*\]:* ]]; then hote="${ep#\[}"; hote="${hote%\]:*}"; else hote="${ep%:*}"; fi
	sortie="$(timeout -k 1 $((DNS_DELAI + 1)) dig -r -q "$nom" "@${hote}" -p "${ep##*:}" \
		+time="$DNS_DELAI" +tries=1 +noall +comments +answer -t A 2>/dev/null </dev/null)"
	rc=$?
	[ "$rc" -eq 0 ] || return 1
	[[ "$sortie" =~ $re ]] && STATUT="${BASH_REMATCH[1]}"
	while read -r _ _ classe type adr _; do
		[ "$classe" = IN ] && [ "$type" = A ] && ipv4_valide "$adr" && ADRESSES+=("$adr")
	done < <(grep -v '^;' <<<"$sortie")
	case "$STATUT" in NOERROR | NXDOMAIN) return 0 ;; *) return 1 ;; esac
}

controle_tunnel() {
	local iface="$1" sortie rc dernier age
	timeout -k 1 "$DNS_DELAI" ip -o link show dev "$iface" >/dev/null 2>&1
	rc=$?
	if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
		err "tunnel $iface : delai depasse (${DNS_DELAI} s) en verifiant l'interface"
		return 1
	elif [ "$rc" -ne 0 ]; then
		err "tunnel $iface : interface absente"
		return 1
	fi
	# timeout ne peut pas forcement tuer un sudo devenu root (signal d'un
	# utilisateur vers un processus root) : c'est run_etape qui borne
	# l'etape. Ne pas elargir sudoers pour y remedier.
	sortie="$(timeout -k 1 "$DNS_DELAI" sudo -n wg show "$iface" latest-handshakes 2>/dev/null </dev/null)"
	rc=$?
	if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
		err "tunnel $iface : delai depasse (${DNS_DELAI} s) en lisant le handshake"
		return 1
	elif [ "$rc" -ne 0 ]; then
		err "tunnel $iface : sudo -n indisponible ou wg show en echec (code $rc) ; regle sudoers sans mot de passe requise pour « wg show $iface latest-handshakes »"
		return 1
	fi
	# Seul l'horodatage est lu (10 chiffres au plus) : la cle publique est
	# ignoree. Plusieurs pairs : le plus recent compte.
	dernier="$(awk -F'\t' 'NF >= 2 && length($2) <= 10 && $2 ~ /^[0-9]+$/ && $2 + 0 > m {m = $2 + 0} END {printf "%d", m}' <<<"$sortie")"
	if [ "$dernier" -eq 0 ]; then
		err "tunnel $iface : aucun handshake enregistre"
		return 1
	fi
	age=$(($(date +%s) - dernier))
	if [ "$age" -lt -5 ]; then
		err "tunnel $iface : handshake date du futur ($((-age)) s) : horloge a verifier"
		return 1
	fi
	[ "$age" -ge 0 ] || age=0   # derive de 5 s au plus : tolere
	if [ "$age" -gt "$DNS_HANDSHAKE_MAX" ]; then
		err "tunnel $iface : dernier handshake il y a $age s (maximum $DNS_HANDSHAKE_MAX s)"
		return 1
	fi
	log "tunnel $iface actif (handshake il y a $age s)"
}

controle_resolveur() {
	local ep="$1" a utiles=0
	sonde "$ep" "$DNS_DOMAINE_REFERENCE"
	if [ "$STATUT" = NOERROR ]; then
		for a in "${ADRESSES[@]}"; do
			[ "$a" = 127.0.0.1 ] || [ "$a" = 0.0.0.0 ] || utiles=$((utiles + 1))
		done
	fi
	if [ "$utiles" -gt 0 ]; then
		log "resolveur $ep repond pour $DNS_DOMAINE_REFERENCE"
	else
		err "resolveur $ep : pas de reponse pour $DNS_DOMAINE_REFERENCE (statut ${STATUT:-aucun}, IPv4 utilisable : aucune ; 127.0.0.1 et 0.0.0.0 exclus ; delai ${DNS_DELAI} s)"
		return 1
	fi
}

controle_blocage() {
	local domaine="$1" a
	if ! sonde "$RESOLVEUR_BLOCAGE" "$domaine"; then
		err "$domaine : verification impossible (resolveur $RESOLVEUR_BLOCAGE : statut ${STATUT:-aucun})"
		return 1
	fi
	for a in "${ADRESSES[@]}"; do
		if [ "$a" = 127.0.0.1 ]; then
			err "$domaine resout en 127.0.0.1 (via $RESOLVEUR_BLOCAGE) : bloque"
			return 1
		fi
	done
	log "$domaine ne resout pas en 127.0.0.1"
}

# --- Controles ------------------------------------------------------------------
if [ ${#INTERFACES[@]} -eq 0 ] && [ ${#RESOLVEURS[@]} -eq 0 ] && [ ${#DOMAINES[@]} -eq 0 ] &&
	[ "$NB_ECHEC" -eq 0 ]; then
	ignorer_etape "DNS" "aucun reglage (DNS_WG_INTERFACES, DNS_RESOLVEURS, DNS_BLOCAGE_DOMAINES dans local.conf)"
else
	if [ ${#INTERFACES[@]} -gt 0 ]; then
		if verifier_commandes ip sudo timeout awk date; then
			# Deux commandes bornees par DNS_DELAI chacune, plus la marge de timeout -k.
			for valeur in "${INTERFACES[@]}"; do
				etape "DNS : tunnel $valeur" $((2 * DNS_DELAI + 6)) controle_tunnel "$valeur"
			done
		else
			NB_ECHEC=$((NB_ECHEC + 1))
		fi
	fi
	if [ ${#RESOLVEURS[@]} -gt 0 ] || [ ${#DOMAINES[@]} -gt 0 ]; then
		if ! verifier_commandes dig timeout; then
			NB_ECHEC=$((NB_ECHEC + 1))
		else
			for valeur in "${RESOLVEURS[@]}"; do
				etape "DNS : resolveur $valeur" $((DNS_DELAI + 4)) controle_resolveur "$valeur"
			done
			if [ ${#DOMAINES[@]} -gt 0 ] && [ -z "$RESOLVEUR_BLOCAGE" ]; then
				ignorer_etape "DNS : blocage" "aucun resolveur (DNS_RESOLVEURS ou DNS_BLOCAGE_RESOLVEUR dans local.conf)"
			else
				for valeur in "${DOMAINES[@]}"; do
					etape "DNS : blocage de $valeur" $((DNS_DELAI + 4)) controle_blocage "$valeur"
				done
			fi
		fi
	fi
fi

bilan_service "Bilan DNS"
exit $?
