"""El usuario y la IP de la petición deben llegar a los triggers de auditoría (JWT real)."""
from django.core.management import call_command
from django.db import connection
from rest_framework.test import APIClient

from apps.common.testing import TestCase


def _una(sql, params=None):
    with connection.cursor() as cur:
        cur.execute(sql, params or [])
        return cur.fetchall()


class ContextoAuditoriaTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        call_command("seed", verbosity=0)

    def cliente(self, email="docente@demo.com", ip="10.1.2.3"):
        c = APIClient(REMOTE_ADDR=ip)
        r = c.post("/api/auth/login/", {"email": email, "password": "Demo12345*"}, format="json")
        self.assertEqual(r.status_code, 200, r.content)
        c.credentials(HTTP_AUTHORIZATION=f"Bearer {r.json()['access']}")
        return c, r.json()

    def test_login_audita_el_refresh_token_con_el_usuario(self):
        self.cliente()
        filas = _una("SELECT usuario_operacion FROM aud_refresh_token WHERE operacion='I'")
        self.assertEqual(filas, [("docente@demo.com",)])

    def test_crear_materia_deja_usuario_e_ip(self):
        c, _ = self.cliente("admin@demo.com", "10.9.8.7")
        r = c.post("/api/materias/", {"nombre": "Redes"}, format="json")
        self.assertEqual(r.status_code, 201, r.content)
        self.assertEqual(
            _una("SELECT usuario_operacion FROM aud_materia WHERE operacion='I'"),
            [("admin@demo.com",)],
        )
        fila = _una(
            "SELECT audi_usua_id IS NOT NULL, host(audi_ip_address) FROM auditoria "
            "WHERE audi_accion='crear' AND audi_entidad='Materia'"
        )
        self.assertEqual(fila, [(True, "10.9.8.7")])

    def test_el_contexto_no_se_filtra_a_la_peticion_siguiente(self):
        c, _ = self.cliente("admin@demo.com")
        c.post("/api/materias/", {"nombre": "Redes"}, format="json")
        self.assertEqual(_una("SELECT current_setting('app.usuario', true)"), [("",)])
