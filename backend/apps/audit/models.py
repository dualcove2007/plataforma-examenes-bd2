from django.conf import settings
from django.db import models
from django.utils import timezone


def _fk_usuario(related, col):
    return models.ForeignKey(
        settings.AUTH_USER_MODEL, null=True, blank=True, on_delete=models.PROTECT,
        related_name=related, db_column=col,
    )


class Auditoria(models.Model):
    """Quién hizo qué, desde qué IP y cuándo. Los triggers la llenan; Django solo login/logout/exportar."""

    id = models.BigAutoField(primary_key=True, db_column="audi_id")
    usuario = _fk_usuario("auditorias", "audi_usua_id")
    accion = models.CharField(max_length=50, db_column="audi_accion")
    entidad = models.CharField(max_length=50, db_column="audi_entidad")
    entidad_id = models.CharField(max_length=50, blank=True, db_column="audi_entidad_id")
    ip_address = models.GenericIPAddressField(null=True, blank=True, db_column="audi_ip_address")
    fecha = models.DateTimeField(default=timezone.now, db_column="audi_fecha")
    detalle = models.JSONField(default=dict, blank=True, db_column="audi_detalle")

    class Meta:
        managed = False
        db_table = "auditoria"
        ordering = ["-fecha", "-id"]


class HistorialCambios(models.Model):
    """Un registro por cada campo que cambió (lo escribe un trigger)."""

    id = models.BigAutoField(primary_key=True, db_column="hica_id")
    entidad = models.CharField(max_length=50, db_column="hica_entidad")
    entidad_id = models.CharField(max_length=50, db_column="hica_entidad_id")
    campo = models.CharField(max_length=100, db_column="hica_campo")
    valor_anterior = models.TextField(blank=True, null=True, db_column="hica_valor_anterior")
    valor_nuevo = models.TextField(blank=True, null=True, db_column="hica_valor_nuevo")
    usuario = _fk_usuario("cambios", "hica_usua_id")
    fecha = models.DateTimeField(default=timezone.now, db_column="hica_fecha")

    class Meta:
        managed = False
        db_table = "historial_cambio"
        ordering = ["-fecha", "-id"]


class HistorialEstado(models.Model):
    """Transiciones de estado (examen, intento, revisión); las escribe un trigger."""

    id = models.BigAutoField(primary_key=True, db_column="hies_id")
    entidad = models.CharField(max_length=50, db_column="hies_entidad")
    entidad_id = models.CharField(max_length=50, db_column="hies_entidad_id")
    estado_anterior = models.CharField(max_length=30, blank=True, db_column="hies_estado_anterior")
    estado_nuevo = models.CharField(max_length=30, db_column="hies_estado_nuevo")
    usuario = _fk_usuario("cambios_estado", "hies_usua_id")
    fecha = models.DateTimeField(default=timezone.now, db_column="hies_fecha")

    class Meta:
        managed = False
        db_table = "historial_estado"
        ordering = ["-fecha", "-id"]
