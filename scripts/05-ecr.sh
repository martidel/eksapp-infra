#!/usr/bin/env bash
# 05 — Repos de ECR, build para linux/amd64 y push de las imágenes (guía, paso 5)
# Necesita Docker Desktop con la integración de WSL. Los tags son inmutables: si cambian
# el código, suban TAG (v2, v3...) en ~/eksapp-env.sh antes de volver a correrlo.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"

# repos privados con escaneo al subir y tags inmutables
for r in frontend backend; do
  if ! aws ecr describe-repositories --repository-names "eksapp/$r" >/dev/null 2>&1; then
    aws ecr create-repository --repository-name "eksapp/$r" \
      --image-scanning-configuration scanOnPush=true \
      --image-tag-mutability IMMUTABLE
  fi
done

aws ecr get-login-password --region "$AWS_REGION" | \
  docker login --username AWS --password-stdin "$ECR"

# los nodos t3 son x86: sin --platform, en una Mac con chip Apple la imagen saldría ARM.
# --provenance=false: sin eso Docker sube un índice y el escaneo de ECR no lo analiza
# --pull --no-cache: cada versión se construye desde cero, con la imagen base y los paquetes
#   del sistema al día (con caché, Docker reusa la capa vieja de apt-get / apk upgrade)
# si la imagen de ese tag ya se construyó y probó en la PC, se sube esa sin reconstruirla
for r in backend frontend; do
  if aws ecr describe-images --repository-name "eksapp/$r" --image-ids imageTag="$TAG" >/dev/null 2>&1; then
    echo "eksapp/$r:$TAG ya está en ECR (tag inmutable): no se vuelve a subir."
    continue
  fi
  if ! docker image inspect "$ECR/eksapp/$r:$TAG" >/dev/null 2>&1; then
    docker build --platform linux/amd64 --provenance=false --pull --no-cache \
      -f "$r/dockerfile" -t "$ECR/eksapp/$r:$TAG" "$r"
  fi
  docker push "$ECR/eksapp/$r:$TAG"
done

# URLs de las imágenes (entregable)
aws ecr describe-repositories --query 'repositories[].repositoryUri' --output table
echo "$ECR/eksapp/frontend:$TAG"; echo "$ECR/eksapp/backend:$TAG"

# resultado del escaneo automático al subir (evidencia extra de SCA)
for r in backend frontend; do
  aws ecr wait image-scan-complete --repository-name "eksapp/$r" --image-id imageTag="$TAG"
  echo "eksapp/$r:"
  aws ecr describe-image-scan-findings --repository-name "eksapp/$r" \
    --image-id imageTag="$TAG" --query 'imageScanFindings.findingSeverityCounts'
done
