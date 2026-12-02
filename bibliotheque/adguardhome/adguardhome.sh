#!/usr/bin/env bash
# adguardhome.sh - Maintenance d'AdGuard Home (DNS filtrant du reseau local).
#
# Installation (lien : les mises a jour du depot sont suivies) :
#   ln -s "$PWD/bibliotheque/adguardhome" services/adguardhome
# Modele de compose : bibliotheque/adguardhome/docker-compose.yml
# Reglages a surcharger dans local.conf : voir le bloc « Reglages ».
#
# Particularites :
# - Le conteneur sert le DNS du reseau (reseau hote, port 53) : pendant sa
#   recreation, plus aucune resolution. La garde de maintenir_service_docker
#   s'applique : un conteneur actif n'est JAMAIS arrete tant que l'image
#   cible n'est pas en local (pull en echec = le DNS reste en service sur
#   l'image actuelle). L'arret ne dure que le temps de la sauvegarde et
#   du redemarrage.
#   * Si l'hote et Docker resolvent par ce conteneur, les pulls des autres
#     services et la mise a jour des paquets du meme passage peuvent echouer
#     pendant cette coupure. Parade : un resolveur de l'hote qui ne depend
#     pas de ce conteneur (second resolveur dans /etc/resolv.conf).
#   * Si le redemarrage echoue, le DNS reste coupe jusqu'a votre
#     intervention (docker compose up -d dans le projet) ; les images
#     orphelines ne sont alors pas purgees par ce service ; un nettoyage
#     ulterieur du passage (autre service, « nettoyage ») peut les purger.
# - Les fichiers de conf/ appartiennent a root (ecrits par le conteneur) et
#   ne sont lisibles que par lui. Sans droits, tar saute les fichiers
#   illisibles et rend quand meme 0 : l'archive serait vide. La sauvegarde
#   passe donc par « sudo -n tar » (ADGUARDHOME_SUDO=oui, defaut) ; si sudo
#   demande un mot de passe, le script s'arrete AVANT toute action : rien
#   n'est arrete ni mis a jour. ATTENTION : une regle sudoers qui autorise
#   « tar » sans mot de passe equivaut a donner root (tar lit et ecrit
#   n'importe ou) ; la regle doit aussi autoriser « true » (test de
#   disponibilite). L'archive est ecrite par votre compte, en 0600
#   (lib/backup.sh) ; elle contient la conf telle quelle (mot de passe
#   hache compris) : gardez BACKUP_ROOT hors de portee des autres comptes.
# - ADGUARDHOME_ELEMENTS : elements de ADGUARDHOME_DONNEES sauvegardes
#   (defaut : conf). Ajoutez work pour les statistiques, le journal des
#   requetes et les baux DHCP (« conf work » ; volumineux).
# - Sonde HTTP (ADGUARDHOME_URL) : le port est celui choisi dans l'assistant
#   d'installation (80 propose ; 3000 avant l'assistant) et l'adresse celle
#   d'ecoute de l'interface : si elle n'ecoute que sur une IP du reseau,
#   127.0.0.1 ne repond pas, mettez cette IP. Une sonde fausse fait echouer
#   la verification apres chaque mise a jour (service compte en echec alors
#   qu'il tourne). L'interface repond par une redirection (302) vers la page
#   de connexion, ou vers l'assistant tant qu'il n'est pas passe :
#   attendre_http accepte 200, 301, 302, 401 et 403.
# - La sonde du compose (healthcheck) est un test DNS local, independant du
#   port web ; elle suppose le DNS joignable sur 127.0.0.1:53 (si AdGuard
#   n'ecoute que sur une IP, adaptez-la). Un conteneur « unhealthy » est
#   recree a chaque passage (coupure DNS) : une sonde fausse est donc couteuse.
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -uo pipefail

SERVICE_NAME="adguardhome"
: "${ACMECHANIC_HOME:=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)}"
# shellcheck source=../../lib/service.sh
source "${ACMECHANIC_HOME}/lib/service.sh"

# --- Reglages (surchargeables dans local.conf) ---------------------------------
: "${ADGUARDHOME_PROJET:=$HOME/adguardhome}"
: "${ADGUARDHOME_DONNEES:=$ADGUARDHOME_PROJET}"
: "${ADGUARDHOME_URL:=http://127.0.0.1:3000/}"   # port choisi dans l'assistant (80 propose), IP d'ecoute : voir l'en-tete
: "${ADGUARDHOME_CANAL:=latest}"
: "${ADGUARDHOME_SUDO:=oui}"                     # oui : conf/ appartient a root (cas courant)
: "${ADGUARDHOME_ELEMENTS:=conf}"                # sauvegardes : « conf work » pour ajouter work/
# -------------------------------------------------------------------------------

# Elements : noms simples (jamais de chemin, de « .. » ni de metacaractere),
# separes par des espaces ; chaine ou tableau.
read -ra _elements <<<"${ADGUARDHOME_ELEMENTS[*]}"
[ ${#_elements[@]} -gt 0 ] || _elements=(conf)
for _el in "${_elements[@]}"; do
	if [[ ! "$_el" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
		err "ADGUARDHOME_ELEMENTS invalide : « $_el » (noms simples attendus : conf, work)."
		exit 1
	fi
done

case "$ADGUARDHOME_SUDO" in
oui | non) ;;
*)
	err "ADGUARDHOME_SUDO invalide : « $ADGUARDHOME_SUDO » (oui ou non attendu)."
	exit 1
	;;
esac

DOCKER_PROJET="$ADGUARDHOME_PROJET"
docker_preparer "AdGuard Home" "$DOCKER_PROJET"
if [ "$ADGUARDHOME_SUDO" = oui ]; then
	if ! sudo_disponible; then
		err "sudo demande un mot de passe : sauvegarde de $ADGUARDHOME_DONNEES/conf impossible."
		exit 1
	fi
	TAR_CMD="sudo -n tar"
fi
docker_standard adguardhome "adguard/adguardhome:$ADGUARDHOME_CANAL" "$ADGUARDHOME_URL" \
	"$ADGUARDHOME_DONNEES" "${_elements[@]}"
docker_terminer "AdGuard Home" "$DOCKER_PROJET"
