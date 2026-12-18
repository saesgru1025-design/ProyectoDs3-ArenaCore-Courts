# ArenaCore - Courts Service

Microservicio de Canchas y Partidos: sedes, canchas (`FUTBOL_5/7/8/11`), mantenimientos, disponibilidad horaria, reservas anti-overbooking, check-in, sesiones de juego, orquestación de liquidación y cierre.

Es la fuente de verdad de este microservicio y es autocontenido: incluye su código, `Dockerfile`, `pom.xml`, migraciones Flyway, script de inicialización de su base de datos y su propio `docker-compose.yml`.

## Especificaciones técnicas

| Elemento | Valor |
| --- | --- |
| Java | 21 |
| Framework | Spring Boot 3.5.14 |
| Puerto de la app | `8080` |
| Base de datos | PostgreSQL 16 — `db_courts` (puerto host `55432`) |
| Migraciones Flyway | `V1`–`V4` |
| Healthcheck | `GET /actuator/health` |
| Contrato API | [openapi.yaml](./openapi.yaml) |
| Red Docker compartida | `arenacore-net` (externa) |

## Ejecución aislada (servicio + su BD)

Requisitos: Docker Engine y Docker Compose v2.20+ (o Podman con proveedor Compose).

```bash
# Una sola vez en el host: red compartida para que los 4 servicios se resuelvan por hostname
docker network create arenacore-net

# Opcional: personalizar puertos/credenciales (los defaults funcionan sin .env)
cp .env.example .env

docker compose up --build -d
docker compose ps
curl http://localhost:8080/actuator/health
```

Detener sin borrar datos:

```bash
docker compose down
```

Detener y borrar datos (arranque limpio):

```bash
docker compose down -v
```

Al arrancar, `docker/postgres/init-courts.sh` crea los roles `courts_migrator` (Flyway) e `courts_app` (JPA) a partir de las variables de entorno y aplica sus permisos. Flyway ejecuta `V1`–`V4` automáticamente.

### Comportamiento cuando faltan otros servicios

Courts arranca y responde `/actuator/health` con solo su base de datos. Las llamadas salientes se resuelven por los hostnames de servicio de `arenacore-net`:

| Destino | Variable | Uso |
| --- | --- | --- |
| Identity | `ARENACORE_IDENTITY_URL` | Obtener token `SERVICE_INTERNAL` y consultar autorizaciones excepcionales |
| Identity (JWKS) | `ARENACORE_SECURITY_JWKS_URI` | Validar los JWT de usuarios y de servicios |
| Equipment | `ARENACORE_EQUIPMENT_URL` | Consultar cargos de implementos de una sesión al liquidar |
| Billing | `ARENACORE_BILLING_URL` | Crear/consultar liquidaciones |

Si un servicio destino no está disponible, la llamada falla de forma controlada con `503` (servicio no disponible) o `502` (respuesta inválida del destino) en formato JSON de error; el proceso de Courts no se cae y sigue respondiendo en los endpoints que no dependen de ese servicio. Si cambias el puerto de Identity/Courts/Equipment/Billing en sus `.env`, actualiza estas URLs.

> Para levantar los 4 servicios juntos usa el Umbrella Workspace (`ProyectoDs3-ArenaCore`). No ejecutes a la vez el compose de este repo y el del Umbrella: los nombres de contenedor y puertos son fijos y colisionarían.

## Variables de entorno

Copia `.env.example` a `.env` (nunca versiones `.env`). Todos tienen valores por defecto en `docker-compose.yml`.

| Variable | Default | Uso |
| --- | --- | --- |
| `COURTS_PORT` | `8080` | Puerto host → 8080 del contenedor |
| `DB_COURTS_PORT` | `55432` | Puerto host → 5432 de PostgreSQL |
| `POSTGRES_SUPERUSER` / `POSTGRES_SUPERUSER_PASSWORD` | `postgres` / `arenacore_pg_root` | Usuario maestro de inicialización |
| `COURTS_MIGRATOR_USER` / `COURTS_MIGRATOR_PASSWORD` | `courts_migrator` / `courts_mig_pass` | Rol DDL de Flyway |
| `COURTS_APP_USER` / `COURTS_APP_PASSWORD` | `courts_app` / `courts_app_pass` | Rol de aplicación JPA |
| `ARENACORE_SECURITY_JWKS_URI` | `http://identity-service:8081/.well-known/jwks.json` | JWKS de Identity |
| `ARENACORE_IDENTITY_URL` | `http://identity-service:8081` | Base URL de Identity |
| `ARENACORE_EQUIPMENT_URL` | `http://equipment-service:8082` | Base URL de Equipment |
| `ARENACORE_BILLING_URL` | `http://billing-service:8083` | Base URL de Billing |
| `INTERNAL_CLIENT_COURTS_SECRET` | `courts-internal-secret-2026` | Secreto del cliente `courts-service` |
| `CORS_ALLOWED_ORIGINS` | `http://localhost:5173` | Orígenes CORS permitidos |

> **Secreto compartido:** `INTERNAL_CLIENT_COURTS_SECRET` debe coincidir exactamente con `INTERNAL_CLIENT_COURTS_SECRET` en el repo Identity. Identity sincroniza el hash de ese cliente en cada arranque.

Los valores por defecto son solo para desarrollo local. Cámbialos antes de cualquier despliegue compartido.

## Resiliencia de tokens de servicio

`ServiceTokenClient` obtiene el token `SERVICE_INTERNAL` de Identity y lo cachea hasta poco antes de expirar. Si una llamada interna responde `401` (por ejemplo, porque Identity rotó su clave o se reinició), invalida el token cacheado y reintenta la llamada **una sola vez** con un token nuevo.

## Pruebas

```bash
docker run --rm -v "$PWD":/app:Z -w /app maven:3.9-eclipse-temurin-21 mvn test
```

## Solución de problemas

- **Red no encontrada:** ejecuta `docker network create arenacore-net`.
- **Fedora/SELinux:** los bind mounts del compose usan `:Z` para reetiquetar el contexto SELinux. Con Podman usa un proveedor Compose compatible (`podman compose` o `docker-compose`).
- **Conflicto de puertos:** ajusta `COURTS_PORT` o `DB_COURTS_PORT` en tu `.env`.
- **Cambios en `init-courts.sh` no se aplican:** los scripts de inicialización solo corren con el volumen de datos vacío; usa `docker compose down -v` y vuelve a subir.
