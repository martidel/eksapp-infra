#!/usr/bin/env bash
# 03 — Clúster EKS y node group con LabRole, kubectl y CLUSTER_SG (guía, paso 3)
# La letra pide crear clúster y node group desde la consola: si ya existen con estos
# nombres, el script no los recrea y sigue con la parte 3.3. Tarda unos 20 minutos.
# Mientras corre, en otra terminal: 05-ecr.sh y 04-rds.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
: "${SUBNET_A:?Falta SUBNET_A: corré scripts/00-env.sh}" "${SUBNET_B:?Falta SUBNET_B: corré scripts/00-env.sh}"

# 3.1 Clúster (soporte estándar, acceso por API y ConfigMap, admin para quien lo crea)
if ! aws eks describe-cluster --name "$CLUSTER" >/dev/null 2>&1; then
  aws eks create-cluster --name "$CLUSTER" \
    --role-arn "arn:aws:iam::${ACCOUNT_ID}:role/LabRole" \
    --resources-vpc-config "subnetIds=${SUBNET_A},${SUBNET_B},endpointPublicAccess=true,endpointPrivateAccess=true" \
    --access-config authenticationMode=API_AND_CONFIG_MAP,bootstrapClusterCreatorAdminPermissions=true \
    --upgrade-policy supportType=STANDARD
fi
echo "Esperando a que el clúster quede ACTIVE (10 a 15 min)..."
aws eks wait cluster-active --name "$CLUSTER"

# 3.2 Node group: 2 x t3.medium Bottlerocket, uno por zona
if ! aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers >/dev/null 2>&1; then
  aws eks create-nodegroup --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers \
    --node-role "arn:aws:iam::${ACCOUNT_ID}:role/LabRole" \
    --subnets "$SUBNET_A" "$SUBNET_B" --instance-types t3.medium \
    --ami-type BOTTLEROCKET_x86_64 --capacity-type ON_DEMAND --disk-size 20 \
    --scaling-config minSize=1,maxSize=2,desiredSize=2
fi
echo "Esperando a que el node group quede ACTIVE (unos 5 min)..."
aws eks wait nodegroup-active --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers

# 3.3 kubectl y datos que se usan después
aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER"
kubectl get nodes -o wide          # 2 nodos Ready, uno por zona
kubectl get pods -n kube-system    # aws-node, kube-proxy y coredns en Running

# Security Group de los nodos: la identidad que se autoriza en RDS y en el ALB
CLUSTER_SG=$(aws eks describe-cluster --name "$CLUSTER" \
  --query 'cluster.resourcesVpcConfig.clusterSecurityGroupId' --output text)
grep -qxF "export CLUSTER_SG=$CLUSTER_SG" ~/eksapp-env.sh || echo "export CLUSTER_SG=$CLUSTER_SG" >> ~/eksapp-env.sh
echo "CLUSTER_SG=$CLUSTER_SG"

# IMDS de los nodos (sección 6): lo esperado es "required" y 1
aws ec2 describe-instances --filters "Name=tag:eks:nodegroup-name,Values=eksapp-workers" \
  --query 'Reservations[].Instances[].MetadataOptions.[HttpTokens,HttpPutResponseHopLimit]'
