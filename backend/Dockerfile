FROM python:3.14-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

COPY requirements.txt .
RUN pip install -r requirements.txt

COPY . .

# Estáticos del admin para WhiteNoise (collectstatic no usa la base de datos; los valores
# son solo para que carguen los settings durante el build).
RUN DJANGO_SETTINGS_MODULE=core.settings.prod SECRET_KEY=build POSTGRES_DB=build \
    POSTGRES_USER=build POSTGRES_PASSWORD=build python manage.py collectstatic --noinput

# Usuario sin privilegios; las carpetas de escritura se crean antes para
# que el volumen de media herede su propietario.
RUN useradd --create-home --uid 1000 app \
    && mkdir -p /app/media /app/staticfiles \
    && chown -R app:app /app/media /app/staticfiles
USER app

EXPOSE 8000
# Render define PORT; en local sigue siendo 8000. WEB_CONCURRENCY ajusta los workers.
CMD ["sh", "-c", "gunicorn core.wsgi:application --bind 0.0.0.0:${PORT:-8000} --workers ${WEB_CONCURRENCY:-2}"]