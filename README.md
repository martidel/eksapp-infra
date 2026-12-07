# EKSApp: infraestructura segura en AWS con Kubernetes

Laboratorio final de EKS (UTEC, 2026): llevar una aplicación web a AWS con imágenes endurecidas, manifiestos de Kubernetes restringidos y scripts que arman y destruyen todo el stack de forma repetible. La aplicación de notas (frontend Nuxt, backend Laravel, PostgreSQL) es la aplicación base que entrega el curso. El trabajo del laboratorio es todo lo que la rodea.

## Qué hay en este repositorio

| Carpeta | Qué contiene |
| --- | --- |
| [`frontend/`](frontend/) y [`backend/`](backend/) | La aplicación base, con Dockerfiles endurecidos. |
| [`docker-compose.yml`](docker-compose.yml) y [`gateway/`](gateway/) | Ejecución local con Docker Compose y un Nginx que reproduce el ruteo del Ingress. |
| [`k8s/`](k8s/) | Manifiestos de Kubernetes: namespace, backend, frontend, Job de migraciones y un pod `psql` para comprobar la base. |
| [`scripts/`](scripts/) | Diez scripts numerados que crean (y destruyen) el stack en AWS, paso por paso. |
| [`evidencias/`](evidencias/) | Salida de los comandos que prueban cada paso: pods y servicios, base de datos privada, redirección a HTTPS. |
| [`reportes/`](reportes/) | Análisis de seguridad antes y después del endurecimiento. |

## Arquitectura

```
 Navegador
    |  HTTPS (certificado ACM, HTTP redirige a HTTPS)
    v
 Application Load Balancer ---> frontend (Nuxt)
                                     pods en EKS, namespace "eksapp"
 Navegador ---> API Gateway (HTTP API)
                    |  VPC Link
                    v
               NLB interno ---> backend (Laravel + Nginx + PHP-FPM) ---> RDS PostgreSQL 16 (privada)
```

El clúster EKS tiene un node group de dos nodos `t3.medium`. El backend solo se alcanza desde dentro de la VPC (`evidencias/09-backend-privado.txt`) y la base de datos no tiene acceso desde Internet (`evidencias/10-rds-privada.txt`).

## Qué se endureció

- **Imágenes:** los contenedores no corren como root, php-fpm escucha solo en `127.0.0.1`, el código queda de root y de solo lectura, y `vue` y `vue-router` pasan de `latest` a una versión fija.
- **Kubernetes:** el namespace aplica Pod Security `restricted`, los pods no montan el token de la cuenta de servicio y el Secret de la base lo genera un script y queda fuera del repositorio.
- **Red:** el backend está detrás de un NLB interno limitado al rango de la VPC, la base es privada y el ALB redirige HTTP a HTTPS.
- **Análisis:** imágenes con Grype, configuración con Trivy, código con Semgrep, dependencias con `npm audit` y `composer audit`, y ataque dinámico con OWASP ZAP y nmap, con pruebas manuales de entradas vacías, muy largas e inyección SQL. Los resultados están en [`reportes/`](reportes/).

## Cómo se arma

Los scripts de [`scripts/`](scripts/) se corren en orden desde WSL y están explicados uno por uno en [`README-ENTREGA.md`](README-ENTREGA.md). Para probar la aplicación en tu computadora sin AWS, mirá [`docs/ejecucion-local.md`](docs/ejecucion-local.md).

## Sobre este repositorio

Laboratorio hecho en grupo. Este repositorio es una copia del original, sin el historial de commits. Los datos de la cuenta de AWS (ID de cuenta, endpoints, IPs públicas y dominio) se reemplazaron por marcadores como `<ACCOUNT_ID>` y `<tu-dominio>`. No contiene secretos: `.env.example` y `secret.example.yaml` solo traen valores de ejemplo.