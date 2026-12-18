#!/usr/bin/env bash
set -Eeuo pipefail

image="${1:?Indiquer une image avec son digest}"
version="${2:?Indiquer la version attendue}"

if [[ ! "$image" =~ ^ghcr\.io/abdelamine-dev/ci-cd@sha256:[0-9a-f]{64}$ ]]; then
  echo "Référence d'image invalide"
  exit 1
fi

# Empêcher deux déploiements simultanés.
exec 9>"$HOME/.inventaire-deploy.lock"
flock -w 60 9

nom="inventaire-preprod"
ancien="${nom}-precedent"
url="http://127.0.0.1:8080"
restaurer=false
nouveau=false

verifier() {
  local attendue="$1"
  local reponse
  for tentative in {1..15}; do
    if curl -fsS --max-time 2 "$url/health" >/dev/null; then
      if reponse=$(curl -fsS --max-time 2 "$url/version"); then
        if python3 -c '
import json, sys
sys.exit(0 if json.load(sys.stdin)["version"] == sys.argv[1] else 1)
' "$attendue" <<< "$reponse"; then
          return 0
        fi
      fi
    fi
    sleep 2
  done
  return 1
}

terminer() {
  local statut=$?
  trap - EXIT
  if (( statut != 0 )); then
    if "$nouveau"; then
      docker logs --tail 50 "$nom" || true
      docker rm -f "$nom" || true
    fi
    if "$restaurer"; then
      echo "Restauration de l'ancien conteneur"
      if docker rename "$ancien" "$nom" && docker start "$nom"; then
        if verifier "$ancienne_version"; then
          echo "Retour arrière réussi"
        else
          echo "ÉCHEC du contrôle après retour arrière"
        fi
      else
        echo "ÉCHEC du redémarrage de l'ancien conteneur"
      fi
    fi
  fi
  exit "$statut"
}
trap terminer EXIT

if docker container inspect "$ancien" >/dev/null 2>&1; then
  echo "Un conteneur précédent existe déjà. Vérification manuelle nécessaire."
  exit 1
fi

# Télécharger avant d'interrompre le service.
docker pull "$image"

if docker container inspect "$nom" >/dev/null 2>&1; then
  ancienne_version=$(curl -fsS --max-time 2 "$url/version" |
    python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
  verifier "$ancienne_version"
  docker inspect "$nom" --format '{{.Config.Image}}'
  docker rename "$nom" "$ancien"
  restaurer=true
  docker stop "$ancien"
fi

nouveau=true
docker run -d --name "$nom" --restart unless-stopped \
  -p 8080:8000 "$image"

if ! verifier "$version"; then
  echo "Échec du contrôle de santé ou de version"
  exit 1
fi

echo "Déploiement validé : $image ; version $version"
restaurer=false
nouveau=false

if docker container inspect "$ancien" >/dev/null 2>&1; then
  docker rm "$ancien"
fi
