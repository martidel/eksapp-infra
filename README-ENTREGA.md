# Entrega — Laboratorio final EKS

Copia del repo `EKS_APP_2026` con los cambios y archivos que describe la guía del laboratorio: imágenes endurecidas, manifiestos de Kubernetes y scripts para armar (y rearmar en la cuenta de la defensa) todo el stack. Ningún archivo tiene secretos reales.

## Qué cambió respecto del repo original

| Archivo | Cambio | Guía |
| --- | --- | --- |
| `backend/dockerfile` | Etapa `runtime` endurecida: `USER www-data`, php-fpm en `127.0.0.1:9000`, `apt-get upgrade`, código de root y solo lectura | 1.2 |
| `backend/docker/nginx.conf`, `php-fpm.conf`, `supervisord.conf` | Sin `user`/`group` (no hay root); pid de supervisord en `/tmp` | 1.2 |
| `frontend/dockerfile` | `node:22-alpine`, `apk upgrade`, `.output` de root | 1.3 |
| `frontend/package.json` y `package-lock.json` | `vue` 3.5.5 y `vue-router` 4.4.5 en vez de `latest` | 1.3 |
| `k8s/` | Namespace *restricted*, backend (ConfigMap, Job, Deployment, Service NLB), frontend (ConfigMap, Deployment, NodePort 30080), pod `psql` | 6, 7, 9, 10 |
| `k8s/backend/secret.example.yaml` | Solo de ejemplo; el real lo genera `06-k8s-base.sh` y está en `.gitignore` | 6 |
| `scripts/` | Los bloques de CLI de la guía, numerados por paso | 2 a 9 y 12 |
| `.gitignore` / `.gitattributes` | Ignora `k8s/backend/secret.yaml`; los `.sh` siempre con fin de línea LF (si no, bash en WSL falla con `$'\r'`) | 4.5 |

## Antes de subirlo a su GitHub

1. **Confirmar el `package-lock.json`.** Donde se armó esta carpeta no había Docker, así que no se pudo regenerar el lock con npm. Se ajustó a mano solo la entrada raíz (`"latest"` → la misma versión que ya estaba instalada en el lock). Confirmenlo en WSL con el comando de la guía; no debería cambiar nada, y si cambia, commiteen el lock nuevo:
   ```bash
   docker run --rm -v "$PWD/frontend:/app" -w /app node:22-alpine npm install --package-lock-only --ignore-scripts
   ```
2. Probar local con Docker Compose (pasos 0, 1.1 y 1.4 de la guía).
3. Crear el repo vacío en GitHub, `git remote set-url origin https://github.com/<usuario>/eksapp-infra.git` y `git push -u origin HEAD`.

## Cómo se usan los scripts

- Clonar el repo **dentro de WSL** (`~/eksapp`), no en `/mnt/c`, y correr todo desde la raíz: `bash scripts/NN-....sh`.
- Todos leen `~/eksapp-env.sh`. Los que crean recursos agregan ahí sus IDs, así el script siguiente los encuentra.
- Se pueden volver a correr: lo que ya existe no se recrea. Por eso, cuando se detienen en un paso manual, se hace ese paso y se vuelve a correr el mismo script.
- La contraseña de RDS y la `APP_KEY` quedan en `~/eksapp-secrets.sh` (permisos 600, fuera del repo).

## Orden

| # | Script | Qué hace | Qué queda manual |
| --- | --- | --- | --- |
| — | (paso 4.2) | — | Pegar las credenciales del Learner Lab en `~/.aws/credentials`, en **cada** sesión |
| 1 | `00-env.sh` | Crea `~/eksapp-env.sh`, lista las subnets y controla las elegidas | Editar `ZONA`; elegir `SUBNET_A` y `SUBNET_B` (nunca `use1-az3`, con IP pública) |
| 2 | `02-acm.sh` | Pide el certificado y espera a que se emita | Cargar en ClouDNS el CNAME de validación que muestra el script |
| 3 | `03-eks.sh` | Clúster + node group (~20 min), kubeconfig, `CLUSTER_SG` | La letra pide crearlos desde la consola (tablas 3.1 y 3.2): si ya existen, el script sigue con 3.3 |
| 3b | `05-ecr.sh` | Repos ECR, build `linux/amd64`, push y escaneo | Correrlo en otra terminal mientras corre `03` |
| 3c | `04-rds.sh` | Security Group, grupo de subnets e instancia RDS | Se puede correr junto con `03`; si avisa que falta la regla 5432, correrlo otra vez al terminar `03` |
| 4 | `06-k8s-base.sh` | Namespace, ConfigMap del backend y Secret | — |
| 5 | `07-backend.sh` | Job de migraciones, Deployment y NLB interno | — |
| 6 | `08-apigw.sh` | VPC Link y HTTP API | — |
| 7 | `09-frontend-alb.sh` | Frontend, Security Groups, target group, ALB con HTTPS y cabeceras | Cargar en ClouDNS el CNAME `app` → DNS del ALB (TTL 300) |
| — | (pasos 10 y 11) | — | Capturas de evidencia (pod `k8s/tools/psql.yaml`), SAST, SCA, DAST y CSP: a mano con la guía |
| 8 | `12-destruir.sh` | Borra todo en orden y hace el control final | Pide escribir `DESTRUIR`. Después, limpiar `~/eksapp-env.sh` antes de usar otra cuenta (sección 8) |

No hay `01`: el paso 1 (endurecer las imágenes) ya está aplicado en los Dockerfiles de este repo.
