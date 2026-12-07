#!/usr/bin/env bash
# 00 — Crea ~/eksapp-env.sh y controla las 2 subnets elegidas (guía, pasos 4.3 y 4.4)
# Antes: credenciales del Learner Lab en ~/.aws/credentials (paso 4.2, a mano en cada sesión).
# Se corre varias veces: se detiene en cada paso manual hasta que dice "Listo".
set -euo pipefail

ENV_FILE="$HOME/eksapp-env.sh"
parar() { echo >&2; echo ">>> PASO MANUAL" >&2; printf '    %s\n' "$@" >&2; exit 1; }

# 4.3 — plantilla de variables (no pisa un archivo que ya exista)
if [[ ! -f $ENV_FILE ]]; then
  cat > "$ENV_FILE" <<'EOF'
export AWS_REGION=us-east-1
export CLUSTER=eksapp-lab
export ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export ECR=${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com
export ZONA=nombre-apellido-utec.cloud-ip.biz   # tu zona de ClouDNS
export DOMAIN=app.${ZONA}
export TAG=v1
export VPC_CIDR=172.31.0.0/16
EOF
  echo "Creado $ENV_FILE"
fi

if grep -q '^export ZONA=nombre-apellido-utec' "$ENV_FILE"; then
  parar "Editá ZONA en $ENV_FILE con tu zona de ClouDNS (la del práctico de HTTPS)" \
        "y volvé a correr: bash scripts/00-env.sh"
fi

aws sts get-caller-identity --query Arn --output text \
  || parar "Faltan o vencieron las credenciales del Learner Lab: repetí el paso 4.2 de la guía."
source "$ENV_FILE"
echo "$ACCOUNT_ID $DOMAIN"

# 4.4 — VPC por defecto
if [[ -z ${VPC_ID:-} ]]; then
  VPC_ID=$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true \
    --query 'Vpcs[0].VpcId' --output text)
  [[ $VPC_ID == vpc-* ]] || { echo "No hay VPC por defecto en $AWS_REGION" >&2; exit 1; }
  echo "export VPC_ID=$VPC_ID" >> "$ENV_FILE"
fi

# 4.4 — elegir las 2 subnets (paso manual)
if [[ -z ${SUBNET_A:-} || -z ${SUBNET_B:-} || ${SUBNET_A:-} == subnet-xxxxxxxx || ${SUBNET_B:-} == subnet-yyyyyyyy ]]; then
  aws ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" \
    --query 'Subnets[].[SubnetId,AvailabilityZone,AvailabilityZoneId,CidrBlock,MapPublicIpOnLaunch]' \
    --output table
  if ! grep -q '^export SUBNET_A=' "$ENV_FILE"; then
    cat >> "$ENV_FILE" <<EOF
export SUBNET_A=subnet-xxxxxxxx   # reemplazar
export SUBNET_B=subnet-yyyyyyyy   # reemplazar
EOF
  fi
  parar "Elegí 2 subnets de la tabla, de zonas distintas (preferentemente us-east-1a y us-east-1b):" \
        "  - AvailabilityZoneId distinto de use1-az3 (EKS y el VPC Link no la aceptan)" \
        "  - MapPublicIpOnLaunch en True (sin NAT, los nodos necesitan IP pública)" \
        "Reemplazá SUBNET_A y SUBNET_B en $ENV_FILE y volvé a correr este script."
fi

# Control de las subnets elegidas
aws ec2 describe-subnets --subnet-ids "$SUBNET_A" "$SUBNET_B" \
  --query 'Subnets[].[SubnetId,AvailabilityZone,AvailabilityZoneId,MapPublicIpOnLaunch]' \
  --output table
read -r AZ_A AZ_B < <(aws ec2 describe-subnets --subnet-ids "$SUBNET_A" "$SUBNET_B" \
  --query 'Subnets[].AvailabilityZoneId' --output text)
PUBLICAS=$(aws ec2 describe-subnets --subnet-ids "$SUBNET_A" "$SUBNET_B" \
  --query 'Subnets[].MapPublicIpOnLaunch' --output text)
[[ $AZ_A != "$AZ_B" ]] || parar "SUBNET_A y SUBNET_B están en la misma zona ($AZ_A): cambiá una en $ENV_FILE."
[[ $AZ_A != use1-az3 && $AZ_B != use1-az3 ]] || parar "Una subnet está en use1-az3: cambiala en $ENV_FILE."
[[ $PUBLICAS != *False* ]] || parar "Una subnet no asigna IP pública (MapPublicIpOnLaunch False): cambiala en $ENV_FILE."

echo
echo "Listo: $ENV_FILE completo. En cada terminal nueva: source ~/eksapp-env.sh"
