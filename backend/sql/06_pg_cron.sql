-- =====================================================================
-- BLOQUE 6: Tareas programadas con pg_cron (reemplazan a Celery)
-- Base de datos II - Proyecto final: Plataforma de exámenes en línea
--
-- Se ejecuta DESPUÉS de 01..04, en Supabase (o cualquier Postgres con pg_cron).
-- Re-ejecutable. En una base sin pg_cron (p. ej. Docker local) solo crea los
-- procedimientos envoltorio y avisa con un NOTICE.
--
-- Por qué envoltorios: pg_cron ejecuta con el search_path por defecto y los
-- sp_* usan nombres sin esquema. Un procedimiento con COMMIT no admite la
-- cláusula SET, así que el envoltorio fija el search_path con set_config y
-- luego hace el CALL (la cadena de CALL desde nivel superior sí permite COMMIT).
-- =====================================================================
SET search_path TO examenes_app;

CREATE OR REPLACE PROCEDURE sp_cron_expirar_intentos()
LANGUAGE plpgsql AS $$
DECLARE v_n integer;
BEGIN
    PERFORM set_config('search_path', 'examenes_app, public', false);
    CALL examenes_app.sp_expirar_intentos_vencidos(v_n);
END $$;

CREATE OR REPLACE PROCEDURE sp_cron_cerrar_examenes()
LANGUAGE plpgsql AS $$
DECLARE v_n integer;
BEGIN
    PERFORM set_config('search_path', 'examenes_app, public', false);
    CALL examenes_app.sp_cerrar_examenes_vencidos(v_n);
END $$;

DO $$
BEGIN
    BEGIN
        CREATE EXTENSION IF NOT EXISTS pg_cron;
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'No se pudo crear pg_cron (%). En Supabase actívalo en Database > Extensions.', SQLERRM;
    END;

    IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
        -- cron.schedule con el mismo nombre actualiza el trabajo (idempotente)
        PERFORM cron.schedule('expirar-intentos-vencidos', '* * * * *',
                              'CALL examenes_app.sp_cron_expirar_intentos()');
        PERFORM cron.schedule('cerrar-examenes-vencidos', '*/5 * * * *',
                              'CALL examenes_app.sp_cron_cerrar_examenes()');
        RAISE NOTICE 'Trabajos de pg_cron programados.';
    ELSE
        RAISE NOTICE 'pg_cron no está instalado: trabajos NO programados.';
    END IF;
END $$;

-- Verificación (en Supabase):
--   SELECT jobid, jobname, schedule, command, active FROM cron.job;
--   SELECT jobname, status, return_message, start_time
--     FROM cron.job_run_details ORDER BY start_time DESC LIMIT 10;
