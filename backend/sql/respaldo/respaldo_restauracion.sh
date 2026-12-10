#!/usr/bin/env bash
# =====================================================================
# FASE 6 - Respaldo y restauración de la base de datos (PostgreSQL 16)
#   1) fotografía de la base origen (conteos de objetos y filas)
#   2) respaldo con pg_dump -Fc (formato custom, comprimido)
#   3) restauración en una base nueva con pg_restore
#   4) fotografía de la base restaurada y comparación automática
# Uso (desde backend/sql/respaldo, en Git Bash):
#   bash respaldo_restauracion.sh
# Variables opcionales: CONTAINER (pg-examenes), DB (examenes),
#   PGUSER_DB (postgres), RESTORED (examenes_restaurada), OUT (carpeta de salida)
# =====================================================================
set -euo pipefail
export MSYS_NO_PATHCONV=1          # Git Bash de Windows no debe convertir rutas /tmp/...
cd "$(dirname "$0")"

CONTAINER="${CONTAINER:-pg-examenes}"
DB="${DB:-examenes}"
PGUSER_DB="${PGUSER_DB:-postgres}"
RESTORED="${RESTORED:-examenes_restaurada}"
OUT="${OUT:-evidencias}"
DUMP_EN_CONTENEDOR=/tmp/04_Respaldo.backup
mkdir -p "$OUT"

pg() { docker exec -i "$CONTAINER" "$@"; }

echo "[1/5] Fotografía de la base origen ($DB)"
pg psql -X -q -U "$PGUSER_DB" -d "$DB" < verificar_conteos.sql > "$OUT/conteos_origen.txt"

echo "[2/5] Respaldo con pg_dump -Fc (esquema examenes_app: estructura + datos)"
pg pg_dump -U "$PGUSER_DB" -d "$DB" -Fc -n examenes_app -f "$DUMP_EN_CONTENEDOR"
docker cp "$CONTAINER:$DUMP_EN_CONTENEDOR" "04_Respaldo.backup"
ls -l 04_Respaldo.backup | tee "$OUT/tamano_respaldo.txt"
pg pg_restore -l "$DUMP_EN_CONTENEDOR" > "$OUT/contenido_respaldo.txt"
echo "      entradas en el respaldo: $(grep -vc '^;' "$OUT/contenido_respaldo.txt")"

echo "[3/5] Restauración en una base nueva ($RESTORED)"
pg dropdb -U "$PGUSER_DB" --if-exists "$RESTORED"
pg createdb -U "$PGUSER_DB" "$RESTORED"
pg pg_restore -U "$PGUSER_DB" -d "$RESTORED" --no-owner --exit-on-error "$DUMP_EN_CONTENEDOR" 2>&1 | tee "$OUT/restauracion.log"

echo "[4/5] Fotografía de la base restaurada"
pg psql -X -q -U "$PGUSER_DB" -d "$RESTORED" < verificar_conteos.sql > "$OUT/conteos_restaurada.txt"

echo "[5/5] Comparación origen vs. restaurada"
if diff -u "$OUT/conteos_origen.txt" "$OUT/conteos_restaurada.txt" > "$OUT/diferencias.txt"; then
  echo "OK: la base restaurada coincide con el origen (objetos y filas de todas las tablas)."
  echo "OK: sin diferencias entre origen y restaurada." > "$OUT/diferencias.txt"
else
  echo "ERROR: hay diferencias, revisa $OUT/diferencias.txt"; exit 1
fi

# Prueba funcional en la base restaurada: una función y un procedimiento responden
echo "Prueba funcional en $RESTORED:"
pg psql -X -At -U "$PGUSER_DB" -d "$RESTORED" -c "SELECT 'fn_nota_final(8,10) = ' || examenes_app.fn_nota_final(8,10);" | tee "$OUT/prueba_funcional.txt"
pg psql -X -At -U "$PGUSER_DB" -d "$RESTORED" -c "SELECT 'fn_aprobado(3.0) = ' || examenes_app.fn_aprobado(3.0);" | tee -a "$OUT/prueba_funcional.txt"
echo "Listo. Archivo para el entregable: $(pwd)/04_Respaldo.backup"
