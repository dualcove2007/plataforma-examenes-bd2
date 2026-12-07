"""Llamadas a funciones y procedimientos de PostgreSQL.

Los errores de negocio de la base (RAISE EXCEPTION) llegan con SQLSTATE:
  P0001 -> validación (400)   P0002 -> no encontrado (404)
El mensaje ya está en español y se muestra tal cual.

IMPORTANTE: los procedimientos con COMMIT/ROLLBACK (sp_finalizar_intento,
sp_calificar_abierta, sp_expirar_*, sp_cerrar_*) solo funcionan en autocommit:
no llamarlos dentro de transaction.atomic().
"""
from contextlib import contextmanager

from django.db import DatabaseError, connection
from rest_framework.exceptions import NotFound, ValidationError


def _traducir(exc):
    causa = exc.__cause__ or exc
    codigo = getattr(causa, "pgcode", None)
    mensaje = getattr(getattr(causa, "diag", None), "message_primary", None) or str(causa)
    if codigo == "P0002":
        raise NotFound(mensaje) from exc
    if codigo == "P0001":
        raise ValidationError(mensaje) from exc
    raise exc


def ejecutar(sql, params=None, uno=True):
    """Ejecuta sql y devuelve la primera fila (o todas con uno=False)."""
    try:
        with connection.cursor() as cur:
            cur.execute(sql, params or [])
            if cur.description is None:
                return None
            return cur.fetchone() if uno else cur.fetchall()
    except DatabaseError as exc:
        _traducir(exc)


def call(procedimiento, *args):
    """CALL sp_x(args..., NULL ...): los INOUT se pasan como NULL y se leen de la fila."""
    marcas = ", ".join(["%s"] * len(args))
    return ejecutar(f"CALL {procedimiento}({marcas})", list(args))


@contextmanager
def errores_db():
    """Traduce los RAISE EXCEPTION de triggers (P0001/P0002) a errores de la API.

    Uso: with errores_db(): objeto.save()   # el trigger valida la regla
    """
    try:
        yield
    except DatabaseError as exc:
        _traducir(exc)
