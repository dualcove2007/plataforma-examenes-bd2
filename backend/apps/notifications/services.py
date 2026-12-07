from django.utils import timezone

from .models import Notificacion

def marcar_leida(notificacion):
    if not notificacion.leida:
        notificacion.leida = True
        notificacion.fecha_lectura = timezone.now()
        notificacion.save(update_fields=["leida", "fecha_lectura"])
    return notificacion


def marcar_todas(usuario):
    return Notificacion.objects.filter(usuario=usuario, leida=False).update(
        leida=True, fecha_lectura=timezone.now()
    )


def contar_no_leidas(usuario):
    return Notificacion.objects.filter(usuario=usuario, leida=False).count()



def eliminar_leidas(usuario):
    eliminadas, _ = Notificacion.objects.filter(usuario=usuario, leida=True).delete()
    return eliminadas