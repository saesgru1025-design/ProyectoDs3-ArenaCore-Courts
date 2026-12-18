#!/bin/sh
# RNF-02: separacion de credenciales de migracion (Flyway) y aplicacion (JPA) en db_courts.
# Los usuarios y contrasenas se toman de variables de entorno definidas en docker-compose.yml.
set -eu

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  -v migrator_user="$COURTS_MIGRATOR_USER" \
  -v migrator_password="$COURTS_MIGRATOR_PASSWORD" \
  -v app_user="$COURTS_APP_USER" \
  -v app_password="$COURTS_APP_PASSWORD" <<-'EOSQL'
CREATE ROLE :"migrator_user" WITH LOGIN PASSWORD :'migrator_password';
CREATE ROLE :"app_user" WITH LOGIN PASSWORD :'app_password';

GRANT ALL PRIVILEGES ON DATABASE db_courts TO :"migrator_user";
GRANT USAGE, CREATE ON SCHEMA public TO :"migrator_user";
GRANT USAGE ON SCHEMA public TO :"app_user";

ALTER DEFAULT PRIVILEGES FOR ROLE :"migrator_user" IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"app_user";
ALTER DEFAULT PRIVILEGES FOR ROLE :"migrator_user" IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO :"app_user";
EOSQL
