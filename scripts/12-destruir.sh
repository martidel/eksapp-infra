#!/usr/bin/env bash
# 12 — Apagar y destruir todo en orden (guía, paso 12)
# El orden importa: el NLB lo creó Kubernetes y se borra desde Kubernetes ANTES que el clúster.
# Se puede volver a correr: lo que ya no existe se saltea con un aviso.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"

# corre un comando y, si falla (por ejemplo, porque el recurso ya no existe), avisa y sigue
intentar() { "$@" || echo "AVISO: falló, sigo con lo demás: $*" >&2; }

echo "Esto borra TODO el laboratorio en la cuenta $ACCOUNT_ID ($AWS_REGION)."
read -r -p "Escribí DESTRUIR para seguir: " RESP
[[ $RESP == DESTRUIR ]] || { echo "Cancelado."; exit 1; }

# 1) Kubernetes: al borrar backend-service, EKS borra el NLB interno.
#    Si kubectl falla acá el script se corta: borrar el clúster dejaría el NLB huérfano cobrando.
if aws eks describe-cluster --name "$CLUSTER" >/dev/null 2>&1; then
  aws eks update-kubeconfig --region "$AWS_REGION" --name "$CLUSTER" >/dev/null
  kubectl delete namespace eksapp --ignore-not-found
  echo "Esperando a que se borre el NLB interno..."
  NLBS=""
  for _ in $(seq 30); do
    NLBS=$(aws elbv2 describe-load-balancers --query "LoadBalancers[?Type=='network'].LoadBalancerName" --output text)
    [[ -z $NLBS ]] && break
    sleep 10
  done
  aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,Scheme]' --output table
  if [[ -n $NLBS ]]; then
    echo "Todavía existe el NLB $NLBS: esperá unos minutos y volvé a correr este script." >&2
    exit 1
  fi
fi

# 2) API Gateway (primero la API, después el VPC Link que usa)
if [[ -n ${API_ID:-} ]]; then intentar aws apigatewayv2 delete-api --api-id "$API_ID"; fi
if [[ -n ${VPCLINK_ID:-} ]]; then intentar aws apigatewayv2 delete-vpc-link --vpc-link-id "$VPCLINK_ID"; fi

# 3) ALB y target group (antes, sacar el target group del Auto Scaling Group)
ASG=$(aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers \
  --query 'nodegroup.resources.autoScalingGroups[0].name' --output text 2>/dev/null || true)
if [[ -n $ASG && $ASG != None && -n ${TG_ARN:-} ]]; then
  intentar aws autoscaling detach-load-balancer-target-groups --auto-scaling-group-name "$ASG" \
    --target-group-arns "$TG_ARN"
fi
if [[ -n ${ALB_ARN:-} ]]; then
  intentar aws elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN"
  intentar aws elbv2 wait load-balancers-deleted --load-balancer-arns "$ALB_ARN"
fi
# el ALB tarda en soltar el target group: se reintenta hasta 10 veces
if [[ -n ${TG_ARN:-} ]]; then
  for _ in $(seq 10); do
    aws elbv2 delete-target-group --target-group-arn "$TG_ARN" 2>/dev/null && { echo "Borrado el target group"; break; }
    sleep 15
  done
fi

# la regla 30080 del SG del clúster apunta al SG del ALB: si queda, EKS no puede borrar su SG
# al borrar el clúster, y el SG del ALB tampoco se puede borrar después (pasó el 6/11)
if [[ -n ${CLUSTER_SG:-} && -n ${ALB_SG:-} ]]; then
  intentar aws ec2 revoke-security-group-ingress --group-id "$CLUSTER_SG" \
    --protocol tcp --port 30080 --source-group "$ALB_SG"
fi

# 4) EKS: primero el node group, después el clúster
if aws eks describe-cluster --name "$CLUSTER" >/dev/null 2>&1; then
  if aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers >/dev/null 2>&1; then
    intentar aws eks delete-nodegroup --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers
    echo "Esperando a que se borre el node group..."
    aws eks wait nodegroup-deleted --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers
  fi
  intentar aws eks delete-cluster --name "$CLUSTER"
  echo "Esperando a que se borre el clúster..."
  aws eks wait cluster-deleted --name "$CLUSTER"
fi

# 5) RDS, sin snapshot final
if aws rds describe-db-instances --db-instance-identifier eksapp-db >/dev/null 2>&1; then
  intentar aws rds delete-db-instance --db-instance-identifier eksapp-db \
    --skip-final-snapshot --delete-automated-backups
  echo "Esperando a que se borre RDS..."
  aws rds wait db-instance-deleted --db-instance-identifier eksapp-db
fi
intentar aws rds delete-db-subnet-group --db-subnet-group-name eksapp-db-subnets

# 6) Security Groups. Si da DependencyViolation se reintenta: el VPC Link tarda en liberar sus interfaces
for sg in "${RDS_SG:-}" "${ALB_SG:-}" "${VPCLINK_SG:-}"; do
  [[ -n $sg ]] || continue
  for intento in $(seq 10); do
    if salida=$(aws ec2 delete-security-group --group-id "$sg" 2>&1); then echo "Borrado $sg"; break; fi
    if [[ $salida == *NotFound* ]]; then echo "$sg ya no existía"; break; fi
    echo "$sg todavía en uso (intento $intento de 10), espero 30 s..."
    sleep 30
  done
done

# 7) ECR y certificado
intentar aws ecr delete-repository --repository-name eksapp/frontend --force
intentar aws ecr delete-repository --repository-name eksapp/backend --force
if [[ -n ${CERT_ARN:-} ]]; then intentar aws acm delete-certificate --certificate-arn "$CERT_ARN"; fi

# Control final: todo tiene que volver vacío
echo; echo "== Control final (todo vacío) =="
aws eks list-clusters
aws elbv2 describe-load-balancers --query 'LoadBalancers[].LoadBalancerName'
aws ec2 describe-instances --filters Name=instance-state-name,Values=running,stopped \
  --query 'Reservations[].Instances[].InstanceId'
aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'
aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].VolumeId'
aws ec2 describe-addresses --query 'Addresses[].PublicIp'
aws ec2 describe-security-groups --filters 'Name=group-name,Values=eksapp-*' \
  --query 'SecurityGroups[].[GroupId,GroupName]'

echo
echo "En ClouDNS pueden dejar el CNAME app (en la otra cuenta se edita para el ALB nuevo)."
echo "Antes de rearmar en otra cuenta, borrá de ~/eksapp-env.sh las líneas que agregaron los"
echo "scripts (CERT_ARN, CLUSTER_SG, RDS_SG, DB_HOST, VPCLINK_*, API_*, ALB_*, TG_ARN, HTTPS_LISTENER, VPC_ID, SUBNET_*)."
