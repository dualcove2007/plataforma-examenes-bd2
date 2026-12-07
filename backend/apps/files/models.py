import uuid
from pathlib import Path

from django.conf import settings
from django.db import models


def ruta_adjunto(instancia, nombre_original):
    """Guarda con un nombre generado (uuid): nunca se confía en el nombre del cliente."""
    extension = Path(nombre_original).suffix.lower()
    if instancia.pregunta_id:
        carpeta = f"preguntas/{instancia.pregunta_id}"
    else:
        carpeta = f"examenes/{instancia.examen_id}"
    return f"adjuntos/{carpeta}/{uuid.uuid4().hex}{extension}"


class ArchivoAdjunto(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="arad_id")
    pregunta = models.ForeignKey(
        "question_banks.Pregunta", on_delete=models.CASCADE, related_name="adjuntos",
        null=True, blank=True, db_column="arad_preg_id",
    )
    examen = models.ForeignKey(
        "exams.Examen", on_delete=models.CASCADE, related_name="adjuntos",
        null=True, blank=True, db_column="arad_exam_id",
    )
    subido_por = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="archivos_subidos",
        db_column="arad_subido_por_id",
    )
    archivo = models.FileField(upload_to=ruta_adjunto, max_length=255, db_column="arad_archivo")
    nombre_original = models.CharField(max_length=255, db_column="arad_nombre_original")
    tipo_mime = models.CharField(max_length=100, db_column="arad_tipo_mime")
    tamano = models.PositiveIntegerField(help_text="Tamaño en bytes", db_column="arad_tamano")
    fecha_creacion = models.DateTimeField(auto_now_add=True, db_column="arad_fecha_creacion")

    class Meta:
        managed = False
        db_table = "archivo_adjunto"
        ordering = ["-fecha_creacion", "-id"]

    def __str__(self):
        return self.nombre_original
