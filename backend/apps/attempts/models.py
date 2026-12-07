from django.conf import settings
from django.db import models
from django.utils import timezone


class Intento(models.Model):
    class Estado(models.TextChoices):
        EN_PROGRESO = "en_progreso", "En progreso"
        FINALIZADO = "finalizado", "Finalizado"
        EXPIRADO = "expirado", "Expirado"
        ANULADO = "anulado", "Anulado"

    id = models.BigAutoField(primary_key=True, db_column="inte_id")
    asignacion = models.ForeignKey(
        "exams.AsignacionExamen", on_delete=models.PROTECT, related_name="intentos",
        db_column="inte_asex_id",
    )
    numero_intento = models.PositiveSmallIntegerField(db_column="inte_numero_intento")
    fecha_inicio = models.DateTimeField(default=timezone.now, db_column="inte_fecha_inicio")
    fecha_limite = models.DateTimeField(db_column="inte_fecha_limite")
    fecha_fin = models.DateTimeField(null=True, blank=True, db_column="inte_fecha_fin")
    estado = models.CharField(
        max_length=12, choices=Estado.choices, default=Estado.EN_PROGRESO,
        db_column="inte_estado",
    )

    class Meta:
        managed = False
        db_table = "intento"
        constraints = [
            models.UniqueConstraint(
                fields=["asignacion", "numero_intento"], name="uq_intento_asignacion_numero"
            ),
        ]


class RespuestaIntento(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="rein_id")
    intento = models.ForeignKey(
        Intento, on_delete=models.CASCADE, related_name="respuestas", db_column="rein_inte_id"
    )
    pregunta = models.ForeignKey(
        "question_banks.Pregunta", on_delete=models.PROTECT, related_name="respuestas",
        db_column="rein_preg_id",
    )
    texto_respuesta = models.TextField(blank=True, db_column="rein_texto_respuesta")
    puntaje_obtenido = models.FloatField(null=True, blank=True, db_column="rein_puntaje_obtenido")
    es_correcta = models.BooleanField(null=True, blank=True, db_column="rein_es_correcta")
    fecha_respuesta = models.DateTimeField(default=timezone.now, db_column="rein_fecha_respuesta")

    class Meta:
        managed = False
        db_table = "respuesta_intento"
        constraints = [
            models.UniqueConstraint(
                fields=["intento", "pregunta"], name="uq_respuesta_intento_pregunta"
            )
        ]


class RespuestaOpcion(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="reop_id")
    respuesta = models.ForeignKey(
        RespuestaIntento, on_delete=models.CASCADE, related_name="seleccion",
        db_column="reop_rein_id",
    )
    opcion = models.ForeignKey(
        "question_banks.OpcionRespuesta", on_delete=models.PROTECT, related_name="+",
        db_column="reop_opre_id",
    )

    class Meta:
        managed = False
        db_table = "respuesta_opcion"
        constraints = [
            models.UniqueConstraint(fields=["respuesta", "opcion"], name="uq_respuesta_opcion")
        ]


class ResultadoExamen(models.Model):
    class Revision(models.TextChoices):
        PENDIENTE = "pendiente", "Pendiente"
        EN_REVISION = "en_revision", "En revisión"
        REVISADO = "revisado", "Revisado"

    id = models.BigAutoField(primary_key=True, db_column="reex_id")
    intento = models.OneToOneField(
        Intento, on_delete=models.CASCADE, related_name="resultado", db_column="reex_inte_id"
    )
    puntaje_total = models.FloatField(default=0, db_column="reex_puntaje_total")
    puntaje_maximo = models.FloatField(default=0, db_column="reex_puntaje_maximo")
    nota_final = models.FloatField(default=0, db_column="reex_nota_final")
    estado_revision = models.CharField(
        max_length=12, choices=Revision.choices, default=Revision.PENDIENTE,
        db_column="reex_estado_revision",
    )
    revisado_por = models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.PROTECT,
        related_name="revisiones", db_column="reex_revisado_por_id",
    )
    fecha_revision = models.DateTimeField(null=True, blank=True, db_column="reex_fecha_revision")

    class Meta:
        managed = False
        db_table = "resultado_examen"


class EventoIntento(models.Model):
    """Señales de posible trampa registradas por el navegador durante un intento."""

    class Tipo(models.TextChoices):
        SALIDA_PESTANA = "salida_pestana", "Salió de la pestaña"
        PEGADO = "pegado", "Pegó texto"

    id = models.BigAutoField(primary_key=True, db_column="evin_id")
    intento = models.ForeignKey(
        Intento, on_delete=models.CASCADE, related_name="eventos", db_column="evin_inte_id"
    )
    tipo = models.CharField(max_length=20, choices=Tipo.choices, db_column="evin_tipo")
    fecha = models.DateTimeField(default=timezone.now, db_column="evin_fecha")
    duracion_segundos = models.PositiveIntegerField(
        null=True, blank=True, db_column="evin_duracion_segundos"
    )

    class Meta:
        managed = False
        db_table = "evento_intento"
        ordering = ["fecha", "id"]
