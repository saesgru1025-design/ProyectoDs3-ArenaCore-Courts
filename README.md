# ArenaCore - Courts Service

Microservicio de Canchas y Partidos: sedes, canchas (FUTBOL_5/7/8/11), mantenimientos, disponibilidad horaria, reservas anti-overbooking, check-in y orquestacion de liquidacion y cierre.

## Especificaciones Técnicas
- **Java:** 21
- **Framework:** Spring Boot 3.5.14
- **Puerto:** `8080`
- **Base de datos:** PostgreSQL 16 — `db_courts (puerto host 55432)`
- **Migraciones Flyway:** `V1-V4`
- **Contrato API:** ver [openapi.yaml](./openapi.yaml)

## Construcción y Ejecución con Docker

```bash
docker build -t arenacore-courts-service .
```

Para levantar toda la arquitectura completa (4 microservicios + 4 bases PostgreSQL 16), usar el repositorio orquestador principal: `ProyectoDs3-ArenaCore`.