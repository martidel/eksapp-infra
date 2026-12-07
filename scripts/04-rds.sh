#!/usr/bin/env bash
# 04 — RDS PostgreSQL 16 privada, su Security Group y grupo de subnets (guía, paso 4)
# Se puede correr mientras se crea el clúster: si todavía no existe CLUSTER_SG crea todo
# menos la regla 5432, y hay que volver a correrlo cuando termine 03-eks.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
: "${VPC_ID:?Falta VPC_ID: corré scripts/00-env.sh}" "${SUBNET_A:?Falta SUBNET_A}" "${SUBNET_B:?Falta SUBNET_B}"

# agrega "export VAR=valor" a ~/eksapp-env.sh si no está
guardar() { local l="export $1=${!1}"; grep -qxF "$l" ~/eksapp-env.sh || echo "$l" >> ~/eksapp-env.sh; }
# authorize-security-group-ingress que no falla si la regla ya existe
permitir() {
  local salida
  salida=$(aws ec2 authorize-security-group-ingress "$@" 2>&1) && return 0
  [[ $salida == *Duplicate* ]] && { echo "(la regla ya existía)"; return 0; }
  echo "$salida" >&2; return 1
}

# 4.1 Security Group: única entrada, 5432 desde el Security Group del clúster
if [[ -z ${RDS_SG:-} ]]; then
  RDS_SG=$(aws ec2 create-security-group --group-name eksapp-rds-sg \
    --description "PostgreSQL solo desde el cluster EKS" --vpc-id "$VPC_ID" \
    --query GroupId --output text)
  guardar RDS_SG
fi
if [[ -n ${CLUSTER_SG:-} ]]; then
  permitir --group-id "$RDS_SG" --protocol tcp --port 5432 --source-group "$CLUSTER_SG"
fi

if ! aws rds describe-db-subnet-groups --db-subnet-group-name eksapp-db-subnets >/dev/null 2>&1; then
  aws rds create-db-subnet-group --db-subnet-group-name eksapp-db-subnets \
    --db-subnet-group-description "Subnets de eksapp" --subnet-ids "$SUBNET_A" "$SUBNET_B"
fi

# 4.2 Contraseña en un archivo aparte, solo legible por vos (nunca a git).
#     Si ya existe no se regenera: tiene que coincidir con la de la base.
if [[ ! -f ~/eksapp-secrets.sh ]]; then
  install -m 600 /dev/null ~/eksapp-secrets.sh
  echo "export DB_PASSWORD=$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)" >> ~/eksapp-secrets.sh
fi
source ~/eksapp-secrets.sh

# 4.2 Instancia: db.t3.micro, Single-AZ, sin acceso público, cifrada, sin Enhanced Monitoring
if ! aws rds describe-db-instances --db-instance-identifier eksapp-db >/dev/null 2>&1; then
  # la última 16.x disponible; para fijar otra: PG_VERSION=16.x bash scripts/04-rds.sh
  PG_VERSION=${PG_VERSION:-$(aws rds describe-db-engine-versions --engine postgres \
    --query "DBEngineVersions[?starts_with(EngineVersion,'16.')].EngineVersion" --output text \
    | tr '\t' '\n' | sort -V | tail -1)}
  echo "PostgreSQL $PG_VERSION"
  aws rds create-db-instance --db-instance-identifier eksapp-db \
    --engine postgres --engine-version "$PG_VERSION" --db-instance-class db.t3.micro \
    --allocated-storage 20 --storage-type gp2 \
    --master-username eksadmin --master-user-password "$DB_PASSWORD" \
    --db-name eks_notes --db-subnet-group-name eksapp-db-subnets \
    --vpc-security-group-ids "$RDS_SG" --no-publicly-accessible --no-multi-az \
    --backup-retention-period 1 --storage-encrypted --monitoring-interval 0 \
    --no-deletion-protection
fi
echo "Esperando a que RDS quede available (unos 10 min)..."
aws rds wait db-instance-available --db-instance-identifier eksapp-db

DB_HOST=$(aws rds describe-db-instances --db-instance-identifier eksapp-db \
  --query 'DBInstances[0].Endpoint.Address' --output text)
guardar DB_HOST
aws rds describe-db-instances --db-instance-identifier eksapp-db \
  --query 'DBInstances[0].[DBInstanceStatus,PubliclyAccessible]'   # ["available", false]

if [[ -z ${CLUSTER_SG:-} ]]; then
  echo >&2
  echo "Falta la regla 5432 en eksapp-rds-sg: cuando termine 03-eks.sh, volvé a correr 04-rds.sh." >&2
  exit 1
fi
