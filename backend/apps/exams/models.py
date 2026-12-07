from django.conf import settings
from django.db import models


class Examen(models.Model):
    class Estado(models.TextChoices):
        BORRADOR = "borrador", "Borrador"
        PUBLICADO = "publicado", "Publicado"
        CERRADO = "cerrado", "Cerrado"
        ARCHIVADO = "archivado", "Archivado"

    id = models.BigAutoField(primary_key=True, db_column="exam_id")
    docente = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="examenes",
        db_column="exam_usua_id",
    )
    materia = models.ForeignKey(
        "question_banks.Materia", on_delete=models.PROTECT, related_name="examenes",
        db_column="exam_mate_id",
    )
    titulo = models.CharField(max_length=200, db_column="exam_titulo")
    descripcion = models.TextField(blank=True, db_column="exam_descripcion")
    fecha_inicio = models.DateTimeField(db_column="exam_fecha_inicio")
    fecha_fin = models.DateTimeField(db_column="exam_fecha_fin")
    duracion_minutos = models.PositiveIntegerField(db_column="exam_duracion_minutos")
    intentos_permitidos = models.PositiveSmallIntegerField(
        default=1, db_column="exam_intentos_permitidos"
    )
    estado = models.CharField(
        max_length=10, choices=Estado.choices, default=Estado.BORRADOR,
        db_column="exam_estado",
    )
    fecha_creacion = models.DateTimeField(auto_now_add=True, db_column="exam_fecha_creacion")

    class Meta:
        managed = False
        db_table = "examen"

    def __str__(self):
        return self.titulo


class ExamenPregunta(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="expr_id")
    examen = models.ForeignKey(
        Examen, on_delete=models.CASCADE, related_name="items", db_column="expr_exam_id"
    )
    pregunta = models.ForeignKey(
        "question_banks.Pregunta", on_delete=models.PROTECT, related_name="en_examenes",
        db_column="expr_preg_id",
    )
    orden = models.PositiveIntegerField(db_column="expr_orden")
    puntaje = models.FloatField(db_column="expr_puntaje")  # puntaje en ESTE examen

    class Meta:
        managed = False
        db_table = "examen_pregunta"
        ordering = ["orden"]
        constraints = [
            models.UniqueConstraint(fields=["examen", "pregunta"], name="uq_examen_pregunta")
        ]


class AsignacionExamen(models.Model):
    class Estado(models.TextChoices):
        PENDIENTE = "pendiente", "Pendiente"
        EN_PROGRESO = "en_progreso", "En progreso"
        COMPLETADO = "completado", "Completado"
        VENCIDO = "vencido", "Vencido"

    id = models.BigAutoField(primary_key=True, db_column="asex_id")
    examen = models.ForeignKey(
        Examen, on_delete=models.CASCADE, related_name="asignaciones", db_column="asex_exam_id"
    )
    estudiante = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="asignaciones",
        db_column="asex_usua_id",
    )
    fecha_asignacion = models.DateTimeField(auto_now_add=True, db_column="asex_fecha_asignacion")
    estado = models.CharField(
        max_length=12, choices=Estado.choices, default=Estado.PENDIENTE,
        db_column="asex_estado",
    )

    class Meta:
        managed = False
        db_table = "asignacion_examen"
        constraints = [
            models.UniqueConstraint(
                fields=["examen", "estudiante"], name="uq_asignacion_examen_estudiante"
            )
        ]
