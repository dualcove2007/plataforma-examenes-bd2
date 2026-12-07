"""Base de pruebas para el esquema SQL (tablas managed=False).

Los procedimientos con COMMIT/ROLLBACK (sp_finalizar_intento, sp_calificar_abierta,
sp_expirar_*...) no pueden correr dentro de la transacción envolvente de TestCase, y
el flush de TransactionTestCase no toca las tablas managed=False. Por eso las pruebas
usan TransactionTestCase y, al terminar cada una, se vacían las tablas del esquema
examenes_app salvo el catálogo semilla (rol, permiso, rol_permiso).
"""
from contextlib import contextmanager

from django.db import connection
from django.test import TransactionTestCase

CATALOGO = {"rol", "permiso", "rol_permiso"}


class TestCase(TransactionTestCase):
    @classmethod
    def _fixture_setup(cls):
        super()._fixture_setup()
        # TransactionTestCase no llama setUpTestData: como las tablas se vacían tras
        # cada prueba, los datos de clase se recrean antes de cada una.
        cls.setUpTestData()

    @classmethod
    def setUpTestData(cls):
        pass

    @contextmanager
    def captureOnCommitCallbacks(self, execute=False, using=None):
        """Compatibilidad: ya no hay on_commit, los triggers actúan al instante."""
        yield []

    def _fixture_teardown(self):
        super()._fixture_teardown()
        with connection.cursor() as cur:
            cur.execute(
                "SELECT tablename FROM pg_tables WHERE schemaname = 'examenes_app'"
            )
            tablas = [t for (t,) in cur.fetchall() if t not in CATALOGO]
            if tablas:
                lista = ", ".join(f"examenes_app.{t}" for t in tablas)
                cur.execute(f"TRUNCATE {lista} RESTART IDENTITY CASCADE")


# --- Ayudas para armar datos respetando las reglas de los triggers ------------
# Orden obligatorio: borrador -> agregar preguntas -> asignar -> publicar -> cerrar.
_RUTA = {
    "borrador": [],
    "publicado": ["publicado"],
    "cerrado": ["publicado", "cerrado"],
    "archivado": ["archivado"],
}


def poner_estado(examen, estado):
    """Lleva un examen en borrador al estado pedido pasando por transiciones válidas.

    Si su fecha_fin ya pasó (para probar exámenes vencidos) la adelanta mientras se
    publica y luego la restaura, porque publicar exige fecha_fin futura.
    """
    from django.utils import timezone

    from apps.exams.models import Examen

    estado = str(estado)
    pasos = _RUTA[estado]
    if not pasos:
        return examen
    fin = examen.fecha_fin
    adelantada = fin <= timezone.now()
    if adelantada:
        Examen.objects.filter(pk=examen.pk).update(
            fecha_fin=timezone.now() + timezone.timedelta(days=3650)
        )
    for paso in pasos:
        Examen.objects.filter(pk=examen.pk).update(estado=paso)
    if adelantada:
        Examen.objects.filter(pk=examen.pk).update(fecha_fin=fin)
    examen.estado = estado
    return examen



@contextmanager
def datos_historicos():
    """Arma datos que el flujo normal ya no permite (exámenes cerrados con fechas
    pasadas, intentos ya finalizados...). Apaga los triggers solo mientras dura el bloque;
    los CHECK y UNIQUE siguen vigentes."""
    with connection.cursor() as cur:
        cur.execute("SET session_replication_role = replica")
        try:
            yield
        finally:
            cur.execute("SET session_replication_role = DEFAULT")


def historicos(fn):
    """Decorador de setUpTestData: todo el armado de datos corre sin triggers."""
    from functools import wraps

    @wraps(fn)
    def envoltura(*args, **kwargs):
        with datos_historicos():
            return fn(*args, **kwargs)

    return envoltura
