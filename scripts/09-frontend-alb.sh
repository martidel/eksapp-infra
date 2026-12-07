#!/usr/bin/env bash
# 09 — Frontend, Security Groups, target group en el ASG, ALB con HTTPS y dominio (guía, paso 9)
# Primera vez: crea todo y se detiene para cargar el CNAME "app" en ClouDNS.
# Segunda vez: comprueba el CNAME y corre la verificación 9.6.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
: "${API_URL:?Falta API_URL: corré scripts/08-apigw.sh}" "${CERT_ARN:?Falta CERT_ARN: corré scripts/02-acm.sh}"
: "${CLUSTER_SG:?Falta CLUSTER_SG: corré scripts/03-eks.sh}" "${VPC_ID:?Falta VPC_ID}"
command -v dig >/dev/null || { echo "Falta dig: sudo apt-get install -y dnsutils" >&2; exit 1; }
command -v envsubst >/dev/null || { echo "Falta envsubst: sudo apt-get install -y gettext-base" >&2; exit 1; }
parar() { echo >&2; echo ">>> PASO MANUAL" >&2; printf '    %s\n' "$@" >&2; exit 1; }
# agrega "export VAR=valor" a ~/eksapp-env.sh si no está
guardar() { local l="export $1=${!1}"; grep -qxF "$l" ~/eksapp-env.sh || echo "$l" >> ~/eksapp-env.sh; }
# authorize-security-group-ingress que no falla si la regla ya existe
permitir() {
  local salida
  salida=$(aws ec2 authorize-security-group-ingress "$@" 2>&1) && return 0
  [[ $salida == *Duplicate* ]] && { echo "(la regla ya existía)"; return 0; }
  echo "$salida" >&2; return 1
}

CERT_ESTADO=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" --query Certificate.Status --output text)
[[ $CERT_ESTADO == ISSUED ]] || { echo "El certificado está en $CERT_ESTADO: corré scripts/02-acm.sh" >&2; exit 1; }

# 9.1 Manifiestos del frontend (si cambiás el ConfigMap después: kubectl -n eksapp rollout restart deploy/frontend)
envsubst < k8s/frontend/configmap.yaml  | kubectl apply -f -
envsubst < k8s/frontend/deployment.yaml | kubectl apply -f -
kubectl apply -f k8s/frontend/service.yaml
kubectl -n eksapp rollout status deploy/frontend --timeout=300s

# 9.2 Security Groups: el ALB abierto en 80 y 443; los nodos aceptan el NodePort SOLO desde el ALB
if [[ -z ${ALB_SG:-} ]]; then
  ALB_SG=$(aws ec2 create-security-group --group-name eksapp-alb-sg \
    --description "ALB publico 80 y 443" --vpc-id "$VPC_ID" --query GroupId --output text)
  guardar ALB_SG
fi
permitir --group-id "$ALB_SG" --protocol tcp --port 443 --cidr 0.0.0.0/0
permitir --group-id "$ALB_SG" --protocol tcp --port 80  --cidr 0.0.0.0/0
permitir --group-id "$CLUSTER_SG" --protocol tcp --port 30080 --source-group "$ALB_SG"

# 9.3 Target group en el NodePort 30080, enganchado al Auto Scaling Group (registro automático)
if [[ -z ${TG_ARN:-} ]]; then
  TG_ARN=$(aws elbv2 create-target-group --name eksapp-frontend-tg \
    --protocol HTTP --port 30080 --vpc-id "$VPC_ID" --target-type instance \
    --health-check-path / --matcher HttpCode=200 \
    --query 'TargetGroups[0].TargetGroupArn' --output text)
  guardar TG_ARN
fi
ASG=$(aws eks describe-nodegroup --cluster-name "$CLUSTER" --nodegroup-name eksapp-workers \
  --query 'nodegroup.resources.autoScalingGroups[0].name' --output text)
aws autoscaling attach-load-balancer-target-groups \
  --auto-scaling-group-name "$ASG" --target-group-arns "$TG_ARN"

# 9.4 ALB internet-facing: 443 con el certificado de ACM y TLS 1.2/1.3; 80 redirige con 301
if [[ -z ${ALB_ARN:-} ]]; then
  ALB_ARN=$(aws elbv2 create-load-balancer --name eksapp-alb --type application \
    --scheme internet-facing --subnets "$SUBNET_A" "$SUBNET_B" --security-groups "$ALB_SG" \
    --query 'LoadBalancers[0].LoadBalancerArn' --output text)
  ALB_DNS=$(aws elbv2 describe-load-balancers --load-balancer-arns "$ALB_ARN" \
    --query 'LoadBalancers[0].DNSName' --output text)

  HTTPS_LISTENER=$(aws elbv2 create-listener --load-balancer-arn "$ALB_ARN" \
    --protocol HTTPS --port 443 --certificates CertificateArn="$CERT_ARN" \
    --ssl-policy ELBSecurityPolicy-TLS13-1-2-2021-06 \
    --default-actions Type=forward,TargetGroupArn="$TG_ARN" \
    --query 'Listeners[0].ListenerArn' --output text)

  aws elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTP --port 80 \
    --default-actions 'Type=redirect,RedirectConfig={Protocol=HTTPS,Port=443,StatusCode=HTTP_301}'

  guardar ALB_ARN; guardar ALB_DNS; guardar HTTPS_LISTENER
fi

# cabeceras de seguridad que agrega el ALB a cada respuesta
aws elbv2 modify-listener-attributes --listener-arn "$HTTPS_LISTENER" --attributes '[
  {"Key":"routing.http.response.strict_transport_security.header_value","Value":"max-age=31536000"},
  {"Key":"routing.http.response.x_content_type_options.header_value","Value":"nosniff"},
  {"Key":"routing.http.response.x_frame_options.header_value","Value":"DENY"},
  {"Key":"routing.http.response.server.enabled","Value":"false"}]'
echo "ALB: $ALB_DNS"

# 9.5 Dominio: CNAME "app" en ClouDNS hacia el DNS del ALB (paso manual).
# Se pregunta directo al DNS de la zona: si se consultó "app" antes de crearlo,
# el DNS de la PC recuerda "no existe" hasta una hora.
NS_ZONA=$(dig +short NS "$ZONA" | head -1)
ACTUAL=$(dig +short CNAME "$DOMAIN" @"${NS_ZONA:-8.8.8.8}")
if [[ ${ACTUAL,,} != "${ALB_DNS,,}." ]]; then
  parar "En ClouDNS: zona $ZONA -> Add new record (o editar el que ya existe)" \
        "  Type: CNAME" \
        "  Host: app" \
        "  Points to: $ALB_DNS" \
        "  TTL: 300 -> Save" \
        "Cuando 'dig +short CNAME $DOMAIN' devuelva ese valor, volvé a correr este script."
fi

# 9.6 Verificar
echo "Esperando a que los nodos estén healthy en el target group..."
aws elbv2 wait target-in-service --target-group-arn "$TG_ARN" || echo "AVISO: targets todavía no healthy"
aws elbv2 describe-target-health --target-group-arn "$TG_ARN" \
  --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output table   # healthy x2
dig +short "$DOMAIN"                                   # el DNS del ALB y sus IPs
curl -sI "http://$DOMAIN" | head -3 || true            # 301 y Location: https://...
curl -sI "https://$DOMAIN" | grep -iE '^HTTP|strict-transport|x-frame|x-content' || true
openssl s_client -connect "$DOMAIN:443" -servername "$DOMAIN" </dev/null 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates || true   # emitido por Amazon, para app.<tu-zona>
echo
echo "Abrí https://$DOMAIN en el navegador, creá 3 o 4 notas y seguí con el paso 10 de la guía."
