"""Carga los bloques SQL del proyecto (esquema, funciones/procedimientos, triggers, índices).

Se usa desde la primera migración para que `migrate` (y la base de pruebas) creen
el esquema examenes_app desde cero. Si el esquema ya existe (base cargada a mano con
psql/pgAdmin) no hace nada.
"""
import re
from pathlib import Path

SQL_DIR = Path(__file__).resolve().parent.parent / "sql"
ARCHIVOS = [
    "01_esquema.sql",
    "02_funciones_procedimientos.sql",
    "03_triggers.sql",
    "04_indices.sql",
]


def _limpiar(sql):
    # BEGIN/COMMIT del script y SET search_path de sesión: dentro de la migración
    # (ya transaccional) se usa SET LOCAL. Solo líneas completas en columna 0.
    sql = re.sub(r"^(BEGIN|COMMIT);[ \t]*$", "", sql, flags=re.M)
    sql = re.sub(r"^SET search_path TO [^;]+;[ \t]*$", "", sql, flags=re.M)
    return sql


def cargar_esquema(apps, schema_editor):
    with schema_editor.connection.cursor() as cur:
        cur.execute("SELECT to_regclass('examenes_app.usuario') IS NOT NULL")
        if cur.fetchone()[0]:
            return
        cur.execute("CREATE SCHEMA IF NOT EXISTS examenes_app")
        cur.execute("SET LOCAL search_path TO examenes_app, public")
        for nombre in ARCHIVOS:
            cur.execute(_limpiar((SQL_DIR / nombre).read_text(encoding="utf-8")))
        cur.execute("SET LOCAL search_path TO public, examenes_app")
