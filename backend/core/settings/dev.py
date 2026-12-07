from .base import *  # noqa

DEBUG = True
ALLOWED_HOSTS = ["*"]

# Flutter web en desarrollo (flutter run -d chrome) usa un puerto aleatorio de localhost.
CORS_ALLOWED_ORIGIN_REGEXES = [r"^http://(localhost|127\.0\.0\.1):\d+$"]