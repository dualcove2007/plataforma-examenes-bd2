#!/usr/bin/env bash
# =====================================================================
# FASE 6 - Respaldo y restauración (pg_dump -Fc / pg_restore)
# Base de datos II - Plataforma de exámenes en línea
#
# Ciclo completo y verificable:
#   1. (modo demo) crea una base de origen con 01..04 + carga masiva
#   2. toma una "foto" de la base: conteos por tabla, objetos, secuencias
#   3. respaldo  -> 04_Respaldo.backup  (formato custom, solo esquema examenes_app)
#   4. restaura en una base NUEVA y compara la foto (debe ser idéntica)
#   5. prueba funcional sobre la restaurada (función + trigger de auditoría)
#   6. simula un desastre (DROP SCHEMA) y recupera desde el respaldo
#
# Uso (conexión por variables estándar de libpq):
#   PGHOST=localhost PGPORT=5433 PGUSER=postgres PGPASSWORD=admin123 \
#     bash 05_respaldo_restauracion.sh
#
# Variables opcionales:
#   ORIGEN=examenes   respalda una base YA existente (no crea datos de prueba)
#   N_AUDITORIA=50000 filas de auditoría de la carga demo (default 50000)
#   SALIDA=./04_Respaldo.backup   ruta del respaldo
# Sin ORIGEN corre en modo demo y crea/borra: examenes_resp_origen y
# examenes_resp_restaurada (nunca toca tus otras bases).
# =====================================================================
set -euo pipefail
export PGOPTIONS="${PGOPTIONS:-} -c client_min_messages=warning"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SALIDA="${SALIDA:-$DIR/04_Respaldo.backup}"
DEMO=0
if [[ -z "${ORIGEN:-}" ]]; then DEMO=1; ORIGEN=examenes_resp_origen; fi
RESTAURADA=examenes_resp_restaurada
N_AUDITORIA="${N_AUDITORIA:-50000}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

psqlq() { psql -X -q -v ON_ERROR_STOP=1 -At "$@"; }
paso()  { printf '\n==> %s\n' "$*"; }

# pg_dump debe ser de la MISMA versión mayor que el servidor
v_srv=$(psqlq -d postgres -c "SHOW server_version_num")
v_dump=$(pg_dump --version | awk '{print $3}' | awk -F. '{printf "%d%04d", $1, ($2==""?0:$2)}')
echo "Servidor: $v_srv | pg_dump: $(pg_dump --version)"
if (( ${v_dump:0:2} != ${v_srv:0:2} )) && [[ -z "${FORZAR_VERSION:-}" ]]; then
  cat >&2 <<MSG
ERROR: pg_dump es de otra versión mayor (${v_dump:0:2}) que el servidor (${v_srv:0:2}).
Un respaldo hecho con un pg_dump más nuevo puede no restaurarse en el servidor
(p. ej. "unrecognized configuration parameter transaction_timeout").
Usa las herramientas del propio contenedor/servidor:
  docker exec -e PGUSER=postgres -e PGPASSWORD=... pg-examenes bash /tmp/05_respaldo_restauracion.sh
o instala el cliente de PostgreSQL ${v_srv:0:2}. (FORZAR_VERSION=1 omite esta revisión.)
MSG
  exit 1
fi

# ---------------------------------------------------------------- foto
foto() {  # foto <base> <archivo>
  psqlq -d "$1" <<'SQL' > "$2"
-- conteo exacto por tabla
SELECT 'filas|' || c.relname || '|' ||
       (xpath('/row/n/text()',
          query_to_xml(format('SELECT count(*) AS n FROM examenes_app.%I', c.relname), false, true, '')))[1]::text
FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'examenes_app' AND c.relkind = 'r'
ORDER BY c.relname;
-- objetos
SELECT 'objeto|tablas|'        || count(*) FROM pg_tables    WHERE schemaname = 'examenes_app';
SELECT 'objeto|indices|'       || count(*) FROM pg_indexes   WHERE schemaname = 'examenes_app';
SELECT 'objeto|funciones|'     || count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                                 WHERE n.nspname = 'examenes_app' AND p.prokind = 'f';
SELECT 'objeto|procedimientos|'|| count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
                                 WHERE n.nspname = 'examenes_app' AND p.prokind = 'p';
SELECT 'objeto|triggers|'      || count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
                                 JOIN pg_namespace n ON n.oid = c.relnamespace
                                 WHERE n.nspname = 'examenes_app' AND NOT t.tgisinternal;
SELECT 'objeto|checks|'        || count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid = k.connamespace
                                 WHERE n.nspname = 'examenes_app' AND k.contype = 'c';
SELECT 'objeto|fks|'           || count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid = k.connamespace
                                 WHERE n.nspname = 'examenes_app' AND k.contype = 'f';
-- valor actual de cada secuencia (identity)
SELECT 'secuencia|' || sequencename || '|' || coalesce(last_value::text, 'null')
FROM pg_sequences WHERE schemaname = 'examenes_app' ORDER BY sequencename;
SQL
}

# ------------------------------------------------------------ 1. origen
if (( DEMO )); then
  paso "1/6 Creando base de origen demo ($ORIGEN)"
  psqlq -d postgres -c "DROP DATABASE IF EXISTS $ORIGEN" -c "CREATE DATABASE $ORIGEN"
  for f in 01_esquema 02_funciones_procedimientos 03_triggers 04_indices; do
    psql -X -q -v ON_ERROR_STOP=1 -d "$ORIGEN" -f "$DIR/$f.sql" >/dev/null
  done
  psql -X -q -v ON_ERROR_STOP=1 -d "$ORIGEN" -v n_auditoria="$N_AUDITORIA" \
       -f "$DIR/optimizacion/01_carga_masiva.sql" >/dev/null
  psqlq -d "$ORIGEN" -c "ANALYZE"
else
  paso "1/6 Usando base existente ($ORIGEN)"
fi

# --------------------------------------------------------------- 2. foto
paso "2/6 Foto de la base de origen"
foto "$ORIGEN" "$TMP/origen.txt"
grep -c '^filas|' "$TMP/origen.txt" | xargs echo "tablas contadas:"
grep '^objeto|' "$TMP/origen.txt" | tr '|' ' ' | sed 's/^objeto /  /'

# ------------------------------------------------------------ 3. respaldo
paso "3/6 Respaldo -> $SALIDA"
pg_dump -Fc -n examenes_app -d "$ORIGEN" -f "$SALIDA"
pg_restore -l "$SALIDA" > "$TMP/contenido.txt"       # valida que el archivo se pueda leer
echo "  tamaño: $(du -h "$SALIDA" | cut -f1) | entradas en el TOC: $(grep -vc '^;' "$TMP/contenido.txt")"

# ---------------------------------------------------------- 4. restaurar
paso "4/6 Restauración en base nueva ($RESTAURADA) y comparación"
psqlq -d postgres -c "DROP DATABASE IF EXISTS $RESTAURADA" -c "CREATE DATABASE $RESTAURADA"
pg_restore --no-owner --exit-on-error -d "$RESTAURADA" "$SALIDA"
foto "$RESTAURADA" "$TMP/restaurada.txt"
if diff -u "$TMP/origen.txt" "$TMP/restaurada.txt" > "$TMP/diff.txt"; then
  echo "  OK: conteos, objetos y secuencias idénticos ($(wc -l < "$TMP/origen.txt") verificaciones)"
else
  echo "  FALLO: la restauración difiere del origen:" >&2; cat "$TMP/diff.txt" >&2; exit 1
fi

# ------------------------------------------------------ 5. prueba funcional
paso "5/6 Prueba funcional sobre la base restaurada"
psql -X -q -v ON_ERROR_STOP=1 -At -d "$RESTAURADA" <<'SQL'
SET search_path TO examenes_app;
SELECT '  fn_nota_final(7.5, 10) = ' || fn_nota_final(7.5, 10) || '  (esperado 3.8)';
SELECT '  fn_aprobado(3.0)       = ' || fn_aprobado(3.0)       || '  (esperado true)';
-- el trigger de auditoría debe seguir vivo tras restaurar; se deshace con ROLLBACK
BEGIN;
SELECT set_config('app.usuario', 'prueba_respaldo', true) AS _ \gset
CREATE TEMP TABLE antes AS SELECT count(*) AS n FROM aud_materia;
INSERT INTO materia (mate_nombre) VALUES ('MATERIA PRUEBA RESPALDO');
SELECT '  filas nuevas en aud_materia tras INSERT = ' ||
       (SELECT count(*) FROM aud_materia) - (SELECT n FROM antes) || '  (esperado 1)';
ROLLBACK;
SQL

# ----------------------------------------------------------- 6. desastre
paso "6/6 Simulacro de desastre: DROP SCHEMA y recuperación"
psqlq -d "$RESTAURADA" -c "DROP SCHEMA examenes_app CASCADE"
echo "  esquema borrado: tablas restantes = $(psqlq -d "$RESTAURADA" -c "SELECT count(*) FROM pg_tables WHERE schemaname='examenes_app'")"
pg_restore --no-owner --exit-on-error -d "$RESTAURADA" "$SALIDA"
foto "$RESTAURADA" "$TMP/recuperada.txt"
diff -q "$TMP/origen.txt" "$TMP/recuperada.txt" >/dev/null \
  && echo "  OK: recuperación idéntica al origen" \
  || { echo "  FALLO en la recuperación" >&2; exit 1; }

# ---------------------------------------------------------------- limpieza
psqlq -d postgres -c "DROP DATABASE IF EXISTS $RESTAURADA"
(( DEMO )) && psqlq -d postgres -c "DROP DATABASE IF EXISTS $ORIGEN"
paso "Listo. Respaldo: $SALIDA"
