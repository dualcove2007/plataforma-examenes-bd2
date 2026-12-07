from django.db import IntegrityError
from rest_framework.exceptions import ValidationError

from apps.common.db import call, errores_db

from .models import AsignacionExamen, Examen, ExamenPregunta

# Las reglas (transiciones válidas, publicar con preguntas y fecha futura, orden y
# puntaje por defecto, estudiantes válidos, auditoría y notificaciones) viven en
# triggers de PostgreSQL. Aquí solo se ejecuta el cambio y se traduce el error.
E = Examen.Estado


def exigir_borrador(examen):
    if examen.estado != E.BORRADOR:
        raise ValidationError("Solo se puede modificar un examen en borrador.")


def cambiar_estado(examen, nuevo, usuario):
    """UPDATE del estado: trg_examen_transicion valida y trg_historial_estado registra."""
    if examen.estado == nuevo:  # un UPDATE al mismo valor no es una transición
        raise ValidationError(f"El examen ya está en estado '{nuevo}'.")
    examen.estado = nuevo
    with errores_db():
        try:
            examen.save(update_fields=["estado"])
        except Exception:
            examen.refresh_from_db(fields=["estado"])
            raise
    return examen


def agregar_pregunta(examen, pregunta, puntaje=None):
    """orden y puntaje NULL: el trigger los calcula (máximo + 1 / puntaje de la pregunta)."""
    item = ExamenPregunta(examen=examen, pregunta=pregunta, orden=None, puntaje=puntaje)
    try:
        with errores_db():
            item.save(force_insert=True)
    except IntegrityError:
        raise ValidationError("La pregunta ya está en el examen.")
    item.refresh_from_db()
    return item


def quitar_pregunta(examen, pregunta_id):
    with errores_db():
        eliminados, _ = examen.items.filter(pregunta_id=pregunta_id).delete()
    if not eliminados:
        raise ValidationError("La pregunta no está en el examen.")


def asignar_estudiantes(examen, ids):
    """INSERT multi-fila: los triggers validan estudiantes y estado, auditan y notifican."""
    ids = set(ids)
    existentes = set(
        AsignacionExamen.objects.filter(examen=examen, estudiante_id__in=ids).values_list(
            "estudiante_id", flat=True
        )
    )
    nuevos = ids - existentes
    if nuevos:
        with errores_db():
            AsignacionExamen.objects.bulk_create(
                [AsignacionExamen(examen=examen, estudiante_id=i) for i in sorted(nuevos)]
            )
    return len(nuevos), len(existentes)


def cerrar_examenes_vencidos():
    """Lo ejecuta pg_cron cada 5 minutos; disponible para pruebas manuales."""
    return call("sp_cerrar_examenes_vencidos", None)[0]
