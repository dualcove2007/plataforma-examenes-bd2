# Plataforma de Exámenes en Línea

Aplicación web para crear bancos de preguntas, armar y publicar exámenes, que los
estudiantes los presenten con temporizador y que los docentes revisen y califiquen.

- **Backend:** Django 5.2 + Django REST Framework, autenticación JWT
- **Base de datos:** PostgreSQL 16
- **Lógica de negocio:** en la base de datos (funciones `fn_*`, procedimientos `sp_*`, triggers y auditoría); el backend solo llama a los procedimientos
- **Tareas programadas:** funciones SQL con `pg_cron` (en local, el servicio `tareas` del compose)
- **Cliente:** Flutter (`mobile/`), compilable a web

## Funcionalidades

- Roles: Administrador, Docente y Estudiante, con permisos por rol
- Materias, bancos de preguntas y preguntas (opción única, múltiple, verdadero/falso y abiertas)
- Importación y exportación de preguntas en Excel
- Exámenes con ventana de fechas, duración, intentos permitidos y asignación a estudiantes
- Intentos con temporizador, guardado automático y calificación automática
- Revisión docente de preguntas abiertas
- Notificaciones por publicación, asignación y revisión
- Adjuntos (PDF, PNG, JPG) en exámenes y preguntas
- Reportes: notas en Excel, constancia en PDF y estadísticas en el dashboard
- Auditoría de cambios

## Requisitos

- Docker y Docker Compose (para la forma rápida)
- Para desarrollo sin contenedores: Python 3.14 y Flutter

## Inicio rápido con Docker

1. Crea el archivo de entorno y edítalo con tus valores:

```bash
   cp .env.example .env
```

   Cambia al menos `SECRET_KEY` y `POSTGRES_PASSWORD`.

2. Construye y levanta todo:

```bash
   docker compose up -d --build
```

3. Crea los roles, permisos y usuarios de prueba (se puede repetir sin duplicar):

```bash
   docker compose exec backend python manage.py seed
```

4. Abre los servicios:

   | Servicio | URL |
   |---|---|
   | API | http://localhost:8000/api/ |
   | Documentación de la API (Swagger) | http://localhost:8000/api/docs/ |
   | Admin de Django | http://localhost:8000/admin/ |

Servicios del compose: `db` (PostgreSQL 16), `backend` (gunicorn) y `tareas`
(sustituto local de `pg_cron`: expira intentos vencidos cada 60 s y cierra
exámenes vencidos cada 5 min). Al arrancar, el backend carga el esquema SQL
(`backend/sql/`) con `migrate` si la base está vacía.

Si cambias código, reconstruye con `docker compose up -d --build`.

### Usuarios de prueba

El comando `seed` crea estos usuarios con la contraseña `Demo12345*`:

| Correo | Rol |
|---|---|
| admin@demo.com | Administrador |
| docente@demo.com | Docente |
| estudiante@demo.com | Estudiante |

> **Solo para desarrollo.** Esa contraseña es pública. En cualquier entorno real
> elige otra al sembrar (`seed --password "OtraClave"`) o cámbiala después:
> `docker compose exec backend python manage.py changepassword correo@del.usuario`

## Desarrollo local (sin contenedores para la app)

Deja solo la base en Docker:

```bash
docker compose up -d db
```

Si tenías el contenedor `backend` arriba, detenlo antes para liberar el puerto:

```bash
docker compose stop backend tareas
```

### Backend

En tu `.env` usa `POSTGRES_HOST=localhost` y `POSTGRES_PORT=5433` (el puerto que
publica el compose). Desde `backend/`:

```bash
python -m venv .venv
source .venv/bin/activate        # En Windows: .venv\Scripts\activate
pip install -r requirements.txt
python manage.py migrate
python manage.py seed
python manage.py runserver
```

Las tareas programadas no necesitan proceso aparte: en local las corre el servicio
`tareas` del compose; para probarlas a mano:
`CALL sp_expirar_intentos_vencidos(NULL);` y `CALL sp_cerrar_examenes_vencidos(NULL);`

### Cliente Flutter

Desde `mobile/`: `flutter pub get` y `flutter run`. La URL de la API es configurable
en la app (por defecto `http://localhost:8000/api`).

## Pruebas

Backend, desde `backend/` (usa una base temporal `test_<POSTGRES_DB>`, no toca tus datos):

```bash
pytest
```

## Roles y permisos

| Rol | Puede |
|---|---|
| Administrador | Gestionar usuarios, roles y materias; ver todos los resultados, reportes y auditoría |
| Docente | Gestionar bancos, preguntas y exámenes; asignar; calificar respuestas abiertas; reportes de sus exámenes |
| Estudiante | Presentar los exámenes que tiene asignados y ver sus propios resultados |

La autorización definitiva se aplica siempre en el backend. La app solo
controla la navegación.

## Reglas importantes

- La nota va de 0 a 5 y la nota mínima para aprobar es `NOTA_APROBATORIA = 3.0`
  (`backend/core/settings/base.py`).
- Durante un intento no se envía al estudiante cuál opción es la correcta.
- Las preguntas abiertas con texto quedan pendientes de revisión docente.
- Adjuntos: PDF hasta 10 MB; PNG y JPG hasta 5 MB. Se valida el contenido real del
  archivo, no solo la extensión. Solo se pueden modificar mientras el examen (o la
  pregunta) no esté publicado.
- Los estudiantes solo ven adjuntos de exámenes publicados que tienen asignados.

## Tareas programadas (pg_cron)

| Procedimiento | Frecuencia | Qué hace |
|---|---|---|
| `sp_expirar_intentos_vencidos` | Cada 60 s | Cierra y califica los intentos cuyo tiempo venció (5 s de tolerancia) |
| `sp_cerrar_examenes_vencidos` | Cada 5 min | Pasa a «cerrado» los exámenes publicados cuya fecha de fin ya pasó (60 s de margen) |

Ambos son idempotentes: ejecutarlos varias veces no duplica nada.

## Estructura

```
backend/
  core/            configuración (settings: base, dev, prod, test), cargador del SQL, urls
  sql/             01_esquema, 02_funciones_procedimientos, 03_triggers
  apps/
    common/          llamadas a fn_*/sp_* y traducción de errores (P0001/P0002)
    authentication/  usuarios, roles, permisos, JWT
    question_banks/  materias, bancos, preguntas, Excel
    exams/           exámenes y asignaciones
    attempts/        intentos, respuestas, calificación
    notifications/   notificaciones
    files/           adjuntos
    reports/         Excel de notas, constancia PDF, estadísticas
    audit/           contexto de auditoría (usuario/IP hacia la base) y consulta
mobile/            cliente Flutter
docs/   mockups, diagrama ER y normalización
```

## Documentación

- [Mockups de las interfaces](docs/mockups.pdf)
- [Diagrama entidad-relación](docs/diagrama-er.png)
- [Normalización (1FN, 2FN, 3FN)](docs/normalizacion.pdf)


## Configuración por entorno

Variables que lee el backend (`.env` en local; en Docker las define el compose):

| Variable | Uso |
|---|---|
| `SECRET_KEY` | Clave de Django. Obligatoria |
| `DEBUG` | Solo aplica en desarrollo; `core.settings.prod` fuerza `False` |
| `POSTGRES_DB`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_HOST`, `POSTGRES_PORT` | Conexión a PostgreSQL |
| `REDIS_URL` | Opcional. Caché del límite de intentos de login con varios workers |
| `ALLOWED_HOSTS` | Solo prod. Lista separada por comas |
| `CORS_ALLOWED_ORIGINS` | Solo prod. Orígenes del frontend, separados por comas |
| `CSRF_TRUSTED_ORIGINS` | Solo prod. Necesaria para el admin detrás de un proxy |

## Notas para un despliegue real

- Los procedimientos con COMMIT exigen autocommit y las variables `app.*` son de sesión:
  conéctate directo o con el pooler en modo sesión (no modo transacción).
- Define `ALLOWED_HOSTS`, `CORS_ALLOWED_ORIGINS` y `CSRF_TRUSTED_ORIGINS` con tus dominios
  y sirve todo bajo HTTPS.
- No uses la contraseña de los usuarios de prueba.
- Nunca subas el `.env`; si un secreto se expuso, rótalo.