#!/usr/bin/env bash
# 02 — Certificado público de ACM para app.<tu-zona>, validado por DNS (guía, paso 2)
# Primera vez: pide el certificado y se detiene para cargar el CNAME en ClouDNS.
# Segunda vez: comprueba el CNAME con dig y espera a que ACM lo emita (5 a 30 min).
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/eksapp-env.sh
: "${ACCOUNT_ID:?Sin credenciales de AWS: repetí el paso 4.2 de la guía}"
parar() { echo >&2; echo ">>> PASO MANUAL" >&2; printf '    %s\n' "$@" >&2; exit 1; }
command -v dig >/dev/null || { echo "Falta dig: sudo apt-get install -y dnsutils" >&2; exit 1; }

if [[ -z ${CERT_ARN:-} ]]; then
  CERT_ARN=$(aws acm request-certificate --domain-name "$DOMAIN" \
    --validation-method DNS --query CertificateArn --output text)
  echo "export CERT_ARN=$CERT_ARN" >> ~/eksapp-env.sh
  sleep 10
fi

ESTADO=$(aws acm describe-certificate --certificate-arn "$CERT_ARN" \
  --query Certificate.Status --output text)
case $ESTADO in
  ISSUED) echo "Certificado emitido: $CERT_ARN"; exit 0 ;;
  FAILED|VALIDATION_TIMED_OUT|REVOKED)
    echo "El certificado quedó en $ESTADO: usar el plan B de la guía (ZeroSSL importado a ACM, paso 2)." >&2
    exit 1 ;;
esac

aws acm describe-certificate --certificate-arn "$CERT_ARN" \
  --query 'Certificate.DomainValidationOptions[0].ResourceRecord'
read -r NOMBRE VALOR < <(aws acm describe-certificate --certificate-arn "$CERT_ARN" \
  --query 'Certificate.DomainValidationOptions[0].ResourceRecord.[Name,Value]' --output text)
[[ $NOMBRE != None ]] || parar "ACM todavía no generó el registro de validación: esperá unos segundos y volvé a correr."

# En ClouDNS el Host va sin la zona (por ejemplo "_3f9a....app")
HOST=${NOMBRE%".$ZONA."}
ACTUAL=$(dig +short CNAME "$NOMBRE")
if [[ ${ACTUAL,,} != "${VALOR,,}" ]]; then
  parar "En ClouDNS: zona $ZONA -> Add new record" \
        "  Type: CNAME" \
        "  Host: $HOST" \
        "  Points to: $VALOR" \
        "  TTL: el que viene por defecto -> Save" \
        "Cuando 'dig +short CNAME $NOMBRE' devuelva el Points to, volvé a correr este script." \
        "No borren ese CNAME: ACM lo usa para renovar el certificado."
fi

echo "CNAME de validación OK. Esperando a que ACM emita el certificado..."
aws acm wait certificate-validated --certificate-arn "$CERT_ARN"
aws acm describe-certificate --certificate-arn "$CERT_ARN" --query Certificate.Status   # "ISSUED"
