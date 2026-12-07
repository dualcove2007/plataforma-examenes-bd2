import hashlib
from datetime import datetime, timezone as dt_timezone

from django.utils import timezone

from apps.audit import context
from rest_framework.exceptions import APIException, ValidationError
from rest_framework_simplejwt.exceptions import TokenError
from rest_framework_simplejwt.tokens import RefreshToken as JWTRefreshToken

from apps.files.validators import validar_archivo

from .models import RefreshToken


class AutenticacionFallida(APIException):
    status_code = 401
    default_detail = "Credenciales o token inválidos."
    default_code = "autenticacion_fallida"


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def emitir_tokens(usuario, rol=None):
    """`rol`: nombre del rol de la sesión (por defecto, el rol activo del usuario)."""
    refresh = JWTRefreshToken.for_user(usuario)
    refresh["rol"] = rol or usuario.rol.nombre
    expira = datetime.fromtimestamp(refresh["exp"], tz=dt_timezone.utc)
    RefreshToken.objects.create(
        usuario=usuario,
        token_hash=_hash(str(refresh)),
        fecha_expiracion=expira,
    )
    return {"access": str(refresh.access_token), "refresh": str(refresh)}


def renovar_tokens(refresh_str):
    try:
        token = JWTRefreshToken(refresh_str)  # valida firma y expiración
    except TokenError:
        raise AutenticacionFallida("Refresh token inválido o expirado.")

    registro = (
        RefreshToken.objects.select_related("usuario__rol")
        .filter(
            token_hash=_hash(refresh_str),
            revocado=False,
            fecha_expiracion__gt=timezone.now(),
        )
        .first()
    )
    if registro is None or not registro.usuario.activo:
        raise AutenticacionFallida("Refresh token revocado o usuario inactivo.")

    context.asignar_usuario(registro.usuario)  # los triggers auditan a nombre del dueño
    registro.revocado = True  # rotación: cada refresh se usa una sola vez
    registro.save(update_fields=["revocado"])
    # La sesión conserva el rol elegido al iniciar; si ya no lo tiene, usa el principal.
    usuario = registro.usuario
    elegido = token.get("rol")
    disponibles = {r.nombre for r in usuario.roles_disponibles()}
    return emitir_tokens(usuario, elegido if elegido in disponibles else None)


def revocar_token(refresh_str, usuario):
    RefreshToken.objects.filter(
        token_hash=_hash(refresh_str), usuario=usuario
    ).update(revocado=True)


# ───────────────────────── Foto de perfil ─────────────────────────


def guardar_foto(usuario, archivo):
    """Valida (PNG/JPG, máx. 5 MB, firma real) y reemplaza la foto del usuario."""
    nombre, mime = validar_archivo(archivo)
    if mime not in ("image/png", "image/jpeg"):
        raise ValidationError("La foto debe ser una imagen PNG o JPG.")
    anterior = usuario.foto.name if usuario.foto else None
    usuario.foto.save(nombre, archivo, save=False)
    usuario.save(update_fields=["foto"])
    if anterior and anterior != usuario.foto.name:
        usuario.foto.storage.delete(anterior)
    return usuario


def quitar_foto(usuario):
    if not usuario.foto:
        return usuario
    anterior = usuario.foto.name
    usuario.foto = None
    usuario.save(update_fields=["foto"])
    usuario.foto.storage.delete(anterior)
    return usuario
