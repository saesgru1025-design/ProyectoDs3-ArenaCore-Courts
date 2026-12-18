# ArenaCore — Courts Service

Microservicio de **Canchas, Disponibilidad, Reservas y Sesiones de Juego** de la plataforma **ArenaCore**.

Gestiona el catálogo de sedes y canchas (`FUTBOL_5`, `FUTBOL_7`, `FUTBOL_8`, `FUTBOL_11`), mantenimientos, la grilla horaria diaria de disponibilidad, las reservas con protección **anti-overbooking a nivel de PostgreSQL**, el check-in (con o sin reserva previa) y la **orquestación síncrona del cierre y liquidación de cada sesión de juego** coordinándose con `Identity`, `Equipment` y `Billing`.

Este repositorio es autocontenido: incluye el código fuente, `Dockerfile`, `pom.xml`, migraciones Flyway, script de inicialización de PostgreSQL, contrato OpenAPI y su propio `docker-compose.yml`.

---

## ¿Qué hace este microservicio?

1. **Sedes, canchas y mantenimientos**
   - Administra sedes (horario operativo `07:00`–`23:00`, zona horaria `America/Bogota`) y canchas (`HABILITADA`, `MANTENIMIENTO`, `INACTIVA`).
   - Permite programar mantenimientos por fecha y rango horario que bloquean la disponibilidad y evitan nuevas reservas.
2. **Disponibilidad horaria diaria**
   - Construye la grilla hora por hora (`07:00` a `22:00`) para cada cancha, clasificando cada bloque en franja **`DIURNA`** (antes de las `18:00`) o **`NOCTURNA`** (desde las `18:00`) y en estado `DISPONIBLE`, `RESERVADA`, `OCUPADA` o `MANTENIMIENTO`.
3. **Reservas anti-overbooking e idempotentes**
   - Crea reservas en bloques exactos de 60 minutos en estado `CONFIRMADA` con código `RES-XXXXXXXX` y abono previo opcional.
   - Previene el doble agendamiento tanto en lógica de negocio como en PostgreSQL mediante el **índice único parcial `uk_bloques_ocupados_activo`** sobre `(cancha_id, fecha, bloque_hora)` cuando el estado está en `('CONFIRMADA', 'ACTIVA')`.
   - Exige cabecera `Idempotency-Key` persistida en `idempotency_records` para evitar duplicados ante reintentos de red.
4. **Cancelación de reservas y exoneración excepcional**
   - Cancela reservas en estado `CONFIRMADA` y libera sus bloques (`LIBERADA`).
   - Si se cancela con menos de **4 horas** de anticipación (hora `America/Bogota`), aplica un cargo del **30%**, salvo que se presente un `autorizacionExcepcionalId` válido en estado `APROBADA` verificado en `Identity`.
5. **Check-in y sesiones de juego**
   - Convierte una reserva `CONFIRMADA` en una sesión `ACTIVA` (marca la reserva como `CHECK_IN_REALIZADO`) o permite **ingreso directo sin reserva** si hay disponibilidad.
   - Calcula automáticamente el reparto de horas `DIURNA` / `NOCTURNA` y las **horas adicionales** cuando se exceden los **10 minutos de gracia** tras la hora de salida programada (`Math.ceil((minutosExcedidos - 10) / 60.0)`).
   - Registra la trazabilidad en `eventos_sesion_juego` (`CHECK_IN`, `SOLICITUD_LIQUIDACION`, `CIERRE_SESION`).
6. **Orquestación de liquidación y cierre seguro**
   - Al solicitar la liquidación (`ACTIVA` → `LIQUIDACION_SOLICITADA`):
     1. Consulta `Equipment` (`GET /internal/v1/prestamos/sesion/{id}/cargos`) y **bloquea con `409`** si aún hay préstamos `ACTIVOS` sin devolver.
     2. Envía el resumen consolidado (horas diurnas, nocturnas, adicionales, abono previo y cargos de implementos) a `Billing` (`POST /internal/v1/liquidaciones`) reenviando la `Idempotency-Key`.
     3. Persiste el `liquidacionId` devuelto en la sesión.
   - Al cerrar la sesión (`→ CERRADA`): consulta `Billing` (`GET /internal/v1/liquidaciones/{id}`) y solo libera los bloques de la cancha cuando la liquidación está en estado terminal **`PAGADA`** (o `GRATUITA`).
7. **Endpoint interno para Equipment**
   - Expone `GET /internal/v1/sesiones-juego/{id}` para que `Equipment` valide que la sesión exista y esté activa antes de entregar implementos en préstamo.

### ¿Qué NO hace?

- No gestiona usuarios, contraseñas ni emisión de JWT (responsabilidad de `Identity`).
- No administra stock ni préstamos de implementos deportivos (responsabilidad de `Equipment`).
- No almacena tarifas, pagos, caja ni comprobantes (responsabilidad de `Billing`).

---

## Arquitectura y comunicación

```mermaid
flowchart LR
    Client["Cliente / Frontend"] -->|"JWT USER<br/>/api/v1/*"| Courts["Courts Service (:8080)"]
    Equip["Equipment Service (:8082)"] -->|"SERVICE_INTERNAL<br/>GET /internal/v1/sesiones-juego/{id}"| Courts
    Courts -->|"JWKS + POST /api/auth/service-token<br/>GET /internal/v1/autorizaciones/{id}"| ID["Identity Service (:8081)"]
    Courts -->|"SERVICE_INTERNAL<br/>GET /internal/v1/prestamos/sesion/{id}/cargos"| Equip
    Courts -->|"SERVICE_INTERNAL + Idempotency-Key<br/>POST/GET /internal/v1/liquidaciones"| Bill["Billing Service (:8083)"]
    Courts --> DB[("PostgreSQL db_courts (:55432)")]
```

**Flujo de estados de una sesión de juego:** `ACTIVA` → `LIQUIDACION_SOLICITADA` → `CERRADA` (liberando los bloques en `bloques_ocupados`).

**Flujo de estados de una reserva:** `CONFIRMADA` → `CHECK_IN_REALIZADO` | `CANCELADA`.

---

## Endpoints principales

Contrato completo: [openapi.yaml](./openapi.yaml). Todos los endpoints de negocio requieren JWT válido validado contra el JWKS de `Identity`.

### Sedes, canchas y disponibilidad

| Método | Ruta | Acceso | Descripción |
| --- | --- | --- | --- |
| `POST` | `/api/v1/sedes` | `ADMINISTRADOR` | Crea una sede deportiva |
| `GET` | `/api/v1/sedes` | Autenticado | Lista las sedes registradas |
| `POST` | `/api/v1/canchas` | `ADMINISTRADOR` | Registra una cancha (`FUTBOL_5`, `FUTBOL_7`, `FUTBOL_8`, `FUTBOL_11`) |
| `GET` | `/api/v1/canchas` | Autenticado | Lista canchas (filtrable por `sedeId`) |
| `PATCH` | `/api/v1/canchas/{id}/estado` | `ADMINISTRADOR` | Cambia estado operativo (`HABILITADA`, `MANTENIMIENTO`, `INACTIVA`) |
| `POST` | `/api/v1/canchas/{id}/mantenimientos` | `ADMINISTRADOR` | Programa un bloqueo por mantenimiento |
| `GET` | `/api/v1/disponibilidad` | Autenticado | Grilla horaria del día (`07:00`–`22:00`) con franja y estado por cancha |

### Reservas y sesiones de juego

| Método | Ruta | Acceso | `Idempotency-Key` | Descripción |
| --- | --- | --- | --- | --- |
| `POST` | `/api/v1/reservas` | Autenticado | Obligatoria | Crea una reserva `CONFIRMADA` bloqueando sus horas sin overbooking |
| `GET` | `/api/v1/reservas` | Autenticado | No | Lista reservas (filtrable por `fecha`) |
| `POST` | `/api/v1/reservas/{id}/cancelar` | Autenticado | No | Cancela una reserva y valida autorización excepcional en `Identity` si aplica |
| `POST` | `/api/v1/sesiones-juego/checkin` | `OPERADOR`, `ADMINISTRADOR` | Obligatoria | Abre una sesión `ACTIVA` desde reserva o por ingreso directo |
| `GET` | `/api/v1/sesiones-juego` | Autenticado | No | Lista sesiones (opción de filtrar solo activas) |
| `GET` | `/api/v1/sesiones-juego/{id}` | Autenticado | No | Consulta el detalle de una sesión |
| `POST` | `/api/v1/sesiones-juego/{id}/solicitar-liquidacion` (alias `/liquidar`) | `OPERADOR`, `ADMINISTRADOR` | Opcional (default `liq-{id}`) | Orquesta `Equipment` + `Billing` y registra el `liquidacionId` |
| `POST` | `/api/v1/sesiones-juego/{id}/cerrar` | `OPERADOR`, `ADMINISTRADOR` | No | Verifica `PAGADA`/`GRATUITA` en `Billing`, cierra sesión y libera la cancha |
| `GET` | `/internal/v1/sesiones-juego/{id}` | `SERVICE_INTERNAL` | No | Endpoint interno consumido por `Equipment` para validar sesiones activas |
| `GET` | `/actuator/health` / `/actuator/info` | Público | No | Salud e información básica del servicio |

> Todas las rutas `/internal/v1/**` exigen autoridad `ROLE_SERVICE_INTERNAL` **y** claim `token_type = "SERVICE_INTERNAL"`.

---

## Modelo de datos (PostgreSQL + Flyway)

Al arrancar PostgreSQL, `docker/postgres/init-courts.sh` crea los roles `courts_migrator` (DDL para Flyway) y `courts_app` (DML para JPA). Flyway ejecuta `V1`–`V4` automáticamente.

| Migración | Tabla | Propósito |
| --- | --- | --- |
| `V1` | `sedes` | Sedes del complejo, horario de apertura/cierre y zona horaria |
| `V1` | `canchas` | Canchas por sede, tipo, capacidad, superficie, iluminación y estado operativo |
| `V1` | `mantenimientos_cancha` | Bloqueos programados por mantenimiento |
| `V2` | `reservas` | Reservas (`CONFIRMADA`, `CHECK_IN_REALIZADO`, `CANCELADA`), capitán, equipo y abono |
| `V2` | `sesiones_juego` | Sesiones reales de juego (`ACTIVA`, `LIQUIDACION_SOLICITADA`, `CERRADA`), tiempos y `liquidacion_id` |
| `V2` | `eventos_sesion_juego` | Historial/auditoría de eventos de cada sesión |
| `V3` | `bloques_ocupados` | Ocupación por hora con índice único parcial `uk_bloques_ocupados_activo` (anti-overbooking) |
| `V3` | `idempotency_records` | Respuestas persistidas por `(idempotency_key, endpoint)` y `request_hash` |

**Datos iniciales sembrados (`V4`):**
- 1 sede: *Sede Principal ArenaCore* (Cali, `07:00`–`23:00`, `America/Bogota`).
- 4 canchas habilitadas: *Bombonera Fútbol 5 - Norte*, *Maracaná Fútbol 7 - Centro*, *Camp Nou Fútbol 8 - Sur* y *Estadio Central Fútbol 11*.

---

## Especificaciones técnicas

| Elemento | Valor |
| --- | --- |
| Java | 21 |
| Framework | Spring Boot 3.5.14 (`spring-boot-starter-web`, `data-jpa`, `security`, `oauth2-resource-server`, `validation`, `actuator`) |
| Puerto de la app | `8080` |
| Base de datos | PostgreSQL 16 — `db_courts` (puerto host `55432`) |
| Migraciones Flyway | `V1`–`V4` |
| Healthcheck | `GET /actuator/health` |
| Contrato API | [openapi.yaml](./openapi.yaml) |
| Red Docker compartida | `arenacore-net` (externa) |

---

## Resiliencia y seguridad entre servicios

- **Sin `@Transactional` alrededor de llamadas HTTP:** `SesionOrchestratorService` realiza todas las llamadas a `Identity`, `Equipment` y `Billing` fuera de transacciones JDBC (`ADR-006`) para no retener conexiones del pool ante latencias o caídas.
- **Timeouts y degradación controlada:** los clientes HTTP internos (`RestClient`) usan timeouts explícitos y traducen fallos remotos en respuestas JSON controladas `503` (destino no disponible) o `502` (respuesta inválida); el proceso sigue vivo y `/actuator/health` permanece `UP`.
- **Caché y reintento de `SERVICE_INTERNAL`:** `ServiceTokenClient` obtiene el token de `Identity` y lo cachea antes de expirar. Si una llamada interna responde `401` (por rotación de clave o reinicio de `Identity`), invalida el caché y reintenta **una sola vez** con un token nuevo.

---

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

Detener sin borrar datos / borrando datos:

```bash
docker compose down      # conserva volúmenes
docker compose down -v   # borra datos (arranque limpio)
```

> Para levantar los servicios juntos usa el Umbrella Workspace (`ProyectoDs3-ArenaCore`). No ejecutes a la vez el compose de este repo y el del Umbrella: los nombres de contenedor y puertos son fijos y colisionarían.

---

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

> **Secreto compartido:** `INTERNAL_CLIENT_COURTS_SECRET` debe coincidir exactamente con el configurado en `ProyectoDs3-ArenaCore-Identity`.

---

## Pruebas

```bash
docker run --rm -v "$PWD":/app:Z -w /app maven:3.9-eclipse-temurin-21 mvn test
```

Clase de prueba actual: `CourtsCoreServiceTest`:
- `shouldSplitDiurnalAndNocturnalHoursAcrossBoundary`: valida la partición entre horas diurnas y nocturnas cruzando las `18:00`.
- `shouldRespectTenMinuteGracePeriodBeforeChargingExtraHour`: valida el margen de gracia de 10 minutos antes de cobrar una hora adicional.

---

## Solución de problemas

- **Red no encontrada:** ejecuta `docker network create arenacore-net`.
- **Fedora/SELinux:** los bind mounts del compose usan `:Z` para reetiquetar el contexto SELinux. Con Podman usa un proveedor Compose compatible (`podman compose` o `docker-compose`).
- **Conflicto de puertos:** ajusta `COURTS_PORT` o `DB_COURTS_PORT` en tu `.env`.
- **Cambios en `init-courts.sh` no se aplican:** los scripts de inicialización solo corren con el volumen de datos vacío; usa `docker compose down -v` y vuelve a subir.
