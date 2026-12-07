"""Contexto de la petición (usuario e IP) y su envío a PostgreSQL.

Los triggers de la base leen quién actúa de las variables de sesión
app.usuario / app.usuario_id / app.ip. Se fijan con set_config(..., false)
(valen para la sesión, no para una sola transacción) porque los procedimientos
con COMMIT exigen autocommit. Requiere conexión directa o pooler en modo sesión.
"""
from contextvars import ContextVar

from django.db import connection

_ctx = ContextVar("audit_ctx", default=None)

_SQL = (
    "SELECT set_config('app.usuario', %s, false), "
    "set_config('app.usuario_id', %s, false), "
    "set_config('app.ip', %s, false)"
)


def _enviar_a_db(email="", usuario_id="", ip=""):
    with connection.cursor() as cur:
        cur.execute(_SQL, [email or "", str(usuario_id or ""), ip or ""])


def iniciar(ip):
    # Deja la sesión limpia: la conexión puede reutilizarse entre peticiones.
    _enviar_a_db(ip=ip)
    return _ctx.set({"usuario": None, "ip": ip})


def terminar(token):
    _ctx.reset(token)
    try:
        _enviar_a_db()
    except Exception:  # conexión ya cerrada/rota: no tapar la respuesta
        pass


def asignar_usuario(usuario):
    datos = _ctx.get()
    if datos is not None:
        datos["usuario"] = usuario
        if usuario is not None and getattr(usuario, "is_authenticated", False):
            _enviar_a_db(usuario.email, usuario.pk, datos["ip"])


def usuario_actual():
    datos = _ctx.get()
    usuario = datos["usuario"] if datos else None
    return usuario if usuario is not None and usuario.is_authenticated else None


def ip_actual():
    datos = _ctx.get()
    return datos["ip"] if datos else None
