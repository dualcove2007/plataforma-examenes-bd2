from datetime import timedelta
import json

from django.utils import timezone
from rest_framework.exceptions import NotFound, ValidationError

from apps.common.db import call, ejecutar
from .models import Intento, ResultadoExamen

# Las reglas de negocio (calificación, tiempos, estados, auditoría, notificaciones)
# viven en PostgreSQL: funciones fn_*, procedimientos sp_* y triggers.
GRACIA_SEGUNDOS = 5  # igual que en sp_finalizar_intento / fn_*
MAX_EVENTOS = 200  # tope por intento (lo aplica el trigger de evento_intento)

E = Intento.Estado


def segundos_restantes(intento):
    return ejecutar("SELECT fn_segundos_restantes(%s)", [intento.pk])[0]


def _vencido(intento):
    limite = intento.fecha_limite + timedelta(seconds=GRACIA_SEGUNDOS)
    return timezone.now() > limite


def refrescar_estado(intento):
    """Si el tiempo se acabó, la base cierra el intento (expirado) y lo califica."""
    if intento.estado == E.EN_PROGRESO and _vencido(intento):
        call("sp_finalizar_intento", intento.pk, E.EXPIRADO, None)
        intento.refresh_from_db()
    return intento


def iniciar_intento(usuario, asignacion_id):
    """CALL sp_iniciar_intento: reanuda o crea (sin COMMIT propio, bloquea la asignación)."""
    inte_id, creado = call("sp_iniciar_intento", usuario.pk, asignacion_id, None, None)
    intento = Intento.objects.select_related("asignacion__examen").get(pk=inte_id)
    return intento, creado


def responder(intento, pregunta, opciones, texto_respuesta):
    """CALL sp_registrar_respuesta. Si el tiempo venció la base cierra el intento."""
    (estado,) = call(
        "sp_registrar_respuesta", intento.pk, pregunta, list(opciones), texto_respuesta, None
    )
    if estado == "expirado":
        raise ValidationError("Se acabó el tiempo: tu intento se cerró.")
    return estado


def enviar_intento(intento):
    """CALL sp_finalizar_intento (COMMIT/ROLLBACK dentro). Idempotente."""
    (reex_id,) = call("sp_finalizar_intento", intento.pk, E.FINALIZADO, None)
    return ResultadoExamen.objects.get(pk=reex_id)


def expirar_intentos_vencidos():
    """Lo ejecuta pg_cron cada minuto; disponible aquí para pruebas manuales."""
    return call("sp_expirar_intentos_vencidos", None)[0]


def calificar_abiertas(resultado, calificaciones, docente):
    """CALL sp_calificar_abierta: valida, califica, recalcula y audita en una transacción."""
    datos = [
        {"respuesta": c["respuesta"], "puntaje": float(c["puntaje"])} for c in calificaciones
    ]
    call("sp_calificar_abierta", resultado.pk, docente.pk, json.dumps(datos), None)
    resultado.refresh_from_db()
    return resultado


def registrar_evento(intento, tipo, duracion_segundos=None):
    """Señal anti-trampa. El trigger valida estado y tope (200)."""
    refrescar_estado(intento)
    if intento.estado != E.EN_PROGRESO:
        raise ValidationError("El intento ya no está en progreso.")
    # INSERT sin RETURNING: si el trigger descarta el exceso (tope 200) no hay fila que devolver
    ejecutar(
        "INSERT INTO evento_intento (evin_inte_id, evin_tipo, evin_duracion_segundos) "
        "VALUES (%s, %s, %s)",
        [intento.pk, tipo, duracion_segundos],
    )
