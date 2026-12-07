#!/usr/bin/env bash
# 07 — Job de migraciones, Deployment del backend y NLB interno (guía, paso 7)
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
: "${SUBNET_A:?Falta SUBNET_A}" "${SUBNET_B:?Falta SUBNET_B}"

# 1) migraciones: crean las tablas notes, users, cache, jobs y sessions.
#    Un Job no se puede editar: si ya existe se borra y se crea de nuevo.
kubectl -n eksapp delete job migrate --ignore-not-found
envsubst < k8s/backend/migrate-job.yaml | kubectl apply -f -
if ! kubectl -n eksapp wait --for=condition=complete job/migrate --timeout=300s; then
  kubectl -n eksapp logs job/migrate >&2 || true
  echo "El Job de migraciones no terminó: ver logs arriba y la sección 7 de la guía." >&2
  exit 1
fi
kubectl -n eksapp logs job/migrate          # "Running migrations" ... DONE

# 2) backend
envsubst < k8s/backend/deployment.yaml | kubectl apply -f -
kubectl -n eksapp rollout status deploy/backend --timeout=300s
kubectl -n eksapp get pods -l app=backend -o wide     # 2/2 Running, uno por nodo

# prueba sin balanceador, directo al pod a través de la API de Kubernetes
kubectl -n eksapp port-forward deploy/backend 8081:8080 >/dev/null &
PF=$!
trap 'kill $PF 2>/dev/null || true' EXIT
sleep 3
curl -s localhost:8081/ready; echo
curl -s localhost:8081/api/notes; echo
kill $PF

# 3) NLB interno: lo crea el controlador de servicios que ya trae EKS
envsubst < k8s/backend/service.yaml | kubectl apply -f -
echo "Esperando el DNS del NLB interno..."
NLB_DNS=""
for _ in $(seq 60); do
  NLB_DNS=$(kubectl -n eksapp get svc backend-service -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
  [[ -n $NLB_DNS ]] && break
  sleep 10
done
if [[ -z $NLB_DNS ]]; then
  kubectl -n eksapp describe svc backend-service >&2
  echo "El NLB no apareció en 10 minutos: ver eventos arriba y la sección 7 de la guía." >&2
  exit 1
fi
kubectl -n eksapp get svc backend-service   # EXTERNAL-IP: <nombre>.elb.us-east-1.amazonaws.com (un NLB interno no lleva el prefijo internal-)
