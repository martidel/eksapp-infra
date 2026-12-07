#!/usr/bin/env bash
# 06 — Namespace con Pod Security restricted, ConfigMap del backend y Secret (guía, paso 6)
# El Secret se genera desde las variables en k8s/backend/secret.yaml, que está en .gitignore.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
: "${DB_HOST:?Falta DB_HOST: corré scripts/04-rds.sh}"
[[ -f ~/eksapp-secrets.sh ]] || { echo "Falta ~/eksapp-secrets.sh: corré scripts/04-rds.sh" >&2; exit 1; }
source ~/eksapp-secrets.sh
command -v envsubst >/dev/null || { echo "Falta envsubst: sudo apt-get install -y gettext-base" >&2; exit 1; }

# nunca escribir el Secret si git no lo va a ignorar
if git rev-parse --is-inside-work-tree >/dev/null 2>&1 && ! git check-ignore -q k8s/backend/secret.yaml; then
  echo "k8s/backend/secret.yaml no está en .gitignore: agregalo antes de seguir." >&2
  exit 1
fi

kubectl apply -f k8s/namespace.yaml
envsubst < k8s/backend/configmap.yaml | kubectl apply -f -

# APP_KEY se genera una sola vez y se guarda junto a la contraseña: así el Secret no cambia al re-correr
if [[ -z ${APP_KEY:-} ]]; then
  APP_KEY="base64:$(openssl rand -base64 32)"
  echo "export APP_KEY='$APP_KEY'" >> ~/eksapp-secrets.sh
fi

umask 077   # secret.yaml legible solo por vos
kubectl -n eksapp create secret generic backend-secrets \
  --from-literal=DB_HOST="$DB_HOST" \
  --from-literal=DB_PORT=5432 \
  --from-literal=DB_DATABASE=eks_notes \
  --from-literal=DB_USERNAME=eksadmin \
  --from-literal=DB_PASSWORD="$DB_PASSWORD" \
  --from-literal=APP_KEY="$APP_KEY" \
  --dry-run=client -o yaml > k8s/backend/secret.yaml     # está en .gitignore
kubectl apply -f k8s/backend/secret.yaml

kubectl -n eksapp get configmap,secret
kubectl -n eksapp describe secret backend-secrets     # muestra claves y tamaños, no valores
