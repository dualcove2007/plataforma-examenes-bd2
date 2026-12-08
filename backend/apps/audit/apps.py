from django.apps import AppConfig
from django.db.backends.signals import connection_created


def _fijar_search_path(sender, connection, **kwargs):
    """Las tablas del proyecto están en examenes_app. Se fija por sesión con un SET
    (válido con el pooler de Supabase en modo sesión) en vez de un parámetro de arranque."""
    if connection.vendor == "postgresql":
        with connection.cursor() as cur:
            cur.execute("SET search_path TO public, examenes_app")


class AuditConfig(AppConfig):
    default_auto_field = "django.db.models.BigAutoField"
    name = "apps.audit"

    def ready(self):
        connection_created.connect(_fijar_search_path, dispatch_uid="fijar_search_path")
