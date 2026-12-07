from django.conf import settings
from django.db import models


class Notificacion(models.Model):
    class Tipo(models.TextChoices):
        EXAMEN_ASIGNADO = "examen_asignado", "Examen asignado"
        EXAMEN_PUBLICADO = "examen_publicado", "Examen publicado"
        RESULTADO_REVISADO = "resultado_revisado", "Resultado revisado"

    id = models.BigAutoField(primary_key=True, db_column="noti_id")
    usuario = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.CASCADE, related_name="notificaciones",
        db_column="noti_usua_id",
    )
    tipo = models.CharField(max_length=30, choices=Tipo.choices, db_column="noti_tipo")
    titulo = models.CharField(max_length=200, db_column="noti_titulo")
    mensaje = models.CharField(max_length=500, db_column="noti_mensaje")
    entidad = models.CharField(max_length=50, blank=True, db_column="noti_entidad")
    entidad_id = models.CharField(max_length=50, blank=True, db_column="noti_entidad_id")
    leida = models.BooleanField(default=False, db_column="noti_leida")
    fecha_creacion = models.DateTimeField(auto_now_add=True, db_column="noti_fecha_creacion")
    fecha_lectura = models.DateTimeField(null=True, blank=True, db_column="noti_fecha_lectura")

    class Meta:
        managed = False
        db_table = "notificacion"
        ordering = ["-fecha_creacion", "-id"]

    def __str__(self):
        return f"{self.usuario_id} · {self.tipo}"
