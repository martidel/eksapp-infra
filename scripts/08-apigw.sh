#!/usr/bin/env bash
# 08 — VPC Link y HTTP API hacia el NLB interno (guía, paso 8)
# Si la creación de la API falla a mitad: borrarla (aws apigatewayv2 delete-api --api-id ...),
# sacar la línea API_ID de ~/eksapp-env.sh y volver a correr.
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
: "${VPC_ID:?Falta VPC_ID}" "${SUBNET_A:?Falta SUBNET_A}" "${SUBNET_B:?Falta SUBNET_B}"

# agrega "export VAR=valor" a ~/eksapp-env.sh si no está
guardar() { local l="export $1=${!1}"; grep -qxF "$l" ~/eksapp-env.sh || echo "$l" >> ~/eksapp-env.sh; }

# 8.1 Datos del NLB y prueba de que no es público
NLB_DNS=$(kubectl -n eksapp get svc backend-service -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
[[ -n $NLB_DNS ]] || { echo "backend-service todavía no tiene NLB: corré scripts/07-backend.sh" >&2; exit 1; }
NLB_ARN=$(aws elbv2 describe-load-balancers \
  --query "LoadBalancers[?DNSName=='$NLB_DNS'].LoadBalancerArn" --output text)
[[ $NLB_ARN == arn:* ]] || { echo "No encontré el NLB $NLB_DNS" >&2; exit 1; }
aws elbv2 wait load-balancer-available --load-balancer-arns "$NLB_ARN"
LISTENER_ARN=$(aws elbv2 describe-listeners --load-balancer-arn "$NLB_ARN" \
  --query 'Listeners[0].ListenerArn' --output text)
aws elbv2 describe-load-balancers --load-balancer-arns "$NLB_ARN" \
  --query 'LoadBalancers[0].[Scheme,Type,State.Code]'     # ["internal","network","active"]
nslookup "$NLB_DNS" || true                                # solo IPs 172.31.x.x (privadas)
curl -s --max-time 5 "http://$NLB_DNS/api/notes" || echo "no accesible desde Internet"

# 8.2 VPC Link: su Security Group no tiene reglas de entrada (solo sale hacia el NLB)
if [[ -z ${VPCLINK_SG:-} ]]; then
  VPCLINK_SG=$(aws ec2 create-security-group --group-name eksapp-vpclink-sg \
    --description "ENIs del VPC Link de API Gateway" --vpc-id "$VPC_ID" \
    --query GroupId --output text)
  guardar VPCLINK_SG
fi
if [[ -z ${VPCLINK_ID:-} ]]; then
  VPCLINK_ID=$(aws apigatewayv2 create-vpc-link --name eksapp-vpclink \
    --subnet-ids "$SUBNET_A" "$SUBNET_B" --security-group-ids "$VPCLINK_SG" \
    --query VpcLinkId --output text)
  guardar VPCLINK_ID
fi
echo "Esperando a que el VPC Link quede AVAILABLE (unos minutos)..."
ESTADO=""
for _ in $(seq 60); do
  ESTADO=$(aws apigatewayv2 get-vpc-link --vpc-link-id "$VPCLINK_ID" --query VpcLinkStatus --output text)
  [[ $ESTADO == AVAILABLE || $ESTADO == FAILED ]] && break
  sleep 15
done
[[ $ESTADO == AVAILABLE ]] || { echo "El VPC Link está en $ESTADO" >&2; exit 1; }

# 8.3 HTTP API: integración privada al listener del NLB, ruta ANY /api/{proxy+}, stage $default
if [[ -z ${API_ID:-} ]]; then
  API_ID=$(aws apigatewayv2 create-api --name eksapp-api --protocol-type HTTP \
    --query ApiId --output text)
  guardar API_ID
  INTEGRATION_ID=$(aws apigatewayv2 create-integration --api-id "$API_ID" \
    --integration-type HTTP_PROXY --integration-method ANY \
    --connection-type VPC_LINK --connection-id "$VPCLINK_ID" \
    --integration-uri "$LISTENER_ARN" --payload-format-version 1.0 \
    --query IntegrationId --output text)
  aws apigatewayv2 create-route --api-id "$API_ID" \
    --route-key 'ANY /api/{proxy+}' --target "integrations/$INTEGRATION_ID"
  aws apigatewayv2 create-stage --api-id "$API_ID" --stage-name '$default' --auto-deploy \
    --default-route-settings ThrottlingBurstLimit=50,ThrottlingRateLimit=20
else
  # si se recreó backend-service, el NLB es otro: apuntar la integración al listener nuevo (sección 7)
  read -r INTEGRATION_ID URI < <(aws apigatewayv2 get-integrations --api-id "$API_ID" \
    --query 'Items[0].[IntegrationId,IntegrationUri]' --output text)
  if [[ $URI != "$LISTENER_ARN" ]]; then
    aws apigatewayv2 update-integration --api-id "$API_ID" --integration-id "$INTEGRATION_ID" \
      --integration-uri "$LISTENER_ARN"
  fi
fi

API_URL="https://${API_ID}.execute-api.${AWS_REGION}.amazonaws.com"
guardar API_URL

# un VPC Link recién creado tarda un par de minutos en enrutar: hasta entonces la API da 404 o 503
echo "Esperando a que API Gateway llegue al backend..."
for _ in $(seq 24); do
  [[ $(curl -s -o /dev/null -w '%{http_code}' "$API_URL/api/notes") == 200 ]] && break
  sleep 10
done

curl -s "$API_URL/api/notes"; echo
curl -s -X POST "$API_URL/api/notes" -H 'Content-Type: application/json' \
  -H 'Accept: application/json' -d '{"data":"creada por API Gateway"}'; echo
