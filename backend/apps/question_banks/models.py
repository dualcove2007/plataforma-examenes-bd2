from django.conf import settings
from django.db import models


class Materia(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="mate_id")
    nombre = models.CharField(max_length=150, unique=True, db_column="mate_nombre")
    descripcion = models.CharField(max_length=255, blank=True, db_column="mate_descripcion")

    class Meta:
        managed = False
        db_table = "materia"
        ordering = ["nombre"]

    def __str__(self):
        return self.nombre


class BancoPreguntas(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="bapr_id")
    materia = models.ForeignKey(
        Materia, on_delete=models.PROTECT, related_name="bancos", db_column="bapr_mate_id"
    )
    docente = models.ForeignKey(
        settings.AUTH_USER_MODEL, on_delete=models.PROTECT, related_name="bancos",
        db_column="bapr_usua_id",
    )
    titulo = models.CharField(max_length=200, db_column="bapr_titulo")
    descripcion = models.CharField(max_length=255, blank=True, db_column="bapr_descripcion")
    activo = models.BooleanField(default=True, db_column="bapr_activo")
    fecha_creacion = models.DateTimeField(auto_now_add=True, db_column="bapr_fecha_creacion")

    class Meta:
        managed = False
        db_table = "banco_pregunta"

    def __str__(self):
        return self.titulo


class Pregunta(models.Model):
    class Tipo(models.TextChoices):
        OPCION_UNICA = "opcion_unica", "Opción única"
        OPCION_MULTIPLE = "opcion_multiple", "Opción múltiple"
        VERDADERO_FALSO = "verdadero_falso", "Verdadero o falso"
        ABIERTA = "abierta", "Abierta"

    class Dificultad(models.TextChoices):
        FACIL = "facil", "Fácil"
        MEDIA = "media", "Media"
        DIFICIL = "dificil", "Difícil"

    id = models.BigAutoField(primary_key=True, db_column="preg_id")
    banco = models.ForeignKey(
        BancoPreguntas, on_delete=models.PROTECT, related_name="preguntas",
        db_column="preg_bapr_id",
    )
    enunciado = models.TextField(db_column="preg_enunciado")
    tipo = models.CharField(max_length=20, choices=Tipo.choices, db_column="preg_tipo")
    dificultad = models.CharField(
        max_length=10, choices=Dificultad.choices, default=Dificultad.MEDIA,
        db_column="preg_dificultad",
    )
    puntaje = models.FloatField(default=1.0, db_column="preg_puntaje")
    activo = models.BooleanField(default=True, db_column="preg_activo")

    class Meta:
        managed = False
        db_table = "pregunta"

    def __str__(self):
        return self.enunciado[:60]


class OpcionRespuesta(models.Model):
    id = models.BigAutoField(primary_key=True, db_column="opre_id")
    pregunta = models.ForeignKey(
        Pregunta, on_delete=models.CASCADE, related_name="opciones", db_column="opre_preg_id"
    )
    texto = models.CharField(max_length=500, db_column="opre_texto")
    es_correcta = models.BooleanField(default=False, db_column="opre_es_correcta")

    class Meta:
        managed = False
        db_table = "opcion_respuesta"
