#!/usr/bin/env bash
# liens.sh - Controle de coherence des liens physiques, en lecture seule.
#
# Un fichier unique (liens.toml, LIENS_CONFIG) dit ou vivent les liens
# physiques : un dossier cache « .liens » par systeme de fichiers, un
# sous-dossier par outil (<racine>/xseed/<tracker>/ pour cross-seed,
# <racine>/releases/<type>/ pour un outil de releases). Le service
# signale (point d'attention) tout ecart entre ce fichier et :
#   - les linkDirs de config.js de cross-seed (CROSS_SEED_CONFIG) : attendu,
#     <racine>/xseed de chaque disque ; un ancien dossier declare est tolere ;
#   - les dossiers de release (controle generique, desactive par defaut :
#     LIENS_RELEASES_CONTENEUR vide) : attendu, sous <racine>/<outil> ;
#     conteneur, script ou outil absent, ou delai depasse : controle saute,
#     avec un message ;
#   - le disque : chaque racine existe ; aucun dossier de liens n'appartient
#     a root ; les ACL par defaut de la racine et de ses dossiers d'outil
#     sont en place.
# Bilan : espace reel des liens par disque et par outil (un inode compte
# une fois), dont l'espace propre (inodes sans autre nom hors du dossier).
# Rien n'est cree, modifie ni supprime.
#
# Installation : ln -s "$PWD/bibliotheque/liens" services/liens
# Reglages : voir lib/liens.sh (LIENS_CONFIG, LIENS_RELEASES_CONTENEUR, ...).
#
# SPDX-License-Identifier: GPL-3.0-or-later

set -uo pipefail

SERVICE_NAME="liens"
: "${ACMECHANIC_HOME:=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)}"
# shellcheck source=../../lib/service.sh
source "${ACMECHANIC_HOME}/lib/service.sh"
# shellcheck source=../../lib/liens.sh
source "${ACMECHANIC_HOME}/lib/liens.sh"

titre "LIENS PHYSIQUES"

liens_controler

bilan_service "Bilan des liens physiques"
exit $?
