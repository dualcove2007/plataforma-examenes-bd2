-- =====================================================================
-- FASE 5 - Carga masiva de datos sintéticos (solo para medir rendimiento)
-- Ejecutar SOLO sobre una base de pruebas (p. ej. examenes_opt) que ya
-- tenga cargados 01_esquema, 02_funciones_procedimientos y 03_triggers.
--
-- Uso (psql):
--   psql -d examenes_opt -v ON_ERROR_STOP=1 -f 01_carga_masiva.sql
-- Tamaño configurable (valores por defecto entre paréntesis):
--   -v n_estudiantes=1000 -v n_examenes=100 -v asignados_por_examen=200
--   -v n_auditoria=300000
--
-- Durante la carga se desactivan los triggers de usuario (auditoría y
-- reglas de negocio) para que sea rápida; el script los reactiva al final.
-- Los datos son coherentes con las restricciones CHECK y las FK.
-- =====================================================================
\if :{?n_estudiantes} \else \set n_estudiantes 1000 \endif
\if :{?n_examenes} \else \set n_examenes 100 \endif
\if :{?asignados_por_examen} \else \set asignados_por_examen 200 \endif
\if :{?n_auditoria} \else \set n_auditoria 300000 \endif
\timing on

BEGIN;
SET search_path TO examenes_app;
SELECT setseed(0.42);  -- datos reproducibles

-- Protección: no cargar dos veces
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM usuario WHERE usua_email = 'docente01@carga.test') THEN
        RAISE EXCEPTION 'La carga masiva ya existe en esta base. Usa una base nueva.';
    END IF;
END $$;

-- Desactivar triggers de usuario (no los de FK/CHECK)
DO $$
DECLARE t text;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'examenes_app' LOOP
        EXECUTE format('ALTER TABLE examenes_app.%I DISABLE TRIGGER USER', t);
    END LOOP;
END $$;

-- 1. Usuarios: 10 docentes y N estudiantes (contraseña ficticia)
INSERT INTO usuario (usua_nombre, usua_email, usua_password, usua_rol_id, usua_fecha_creacion)
SELECT 'Docente ' || g, format('docente%s@carga.test', lpad(g::text, 2, '0')), '!',
       (SELECT rol_id FROM rol WHERE rol_nombre = 'Docente'),
       now() - make_interval(days => (random() * 365)::int)
FROM generate_series(1, 10) g;

INSERT INTO usuario (usua_nombre, usua_email, usua_password, usua_rol_id, usua_fecha_creacion)
SELECT 'Estudiante ' || g, format('est%s@carga.test', lpad(g::text, 5, '0')), '!',
       (SELECT rol_id FROM rol WHERE rol_nombre = 'Estudiante'),
       now() - make_interval(days => (random() * 365)::int)
FROM generate_series(1, :n_estudiantes) g;

CREATE TEMP TABLE t_est AS
SELECT usua_id, row_number() OVER (ORDER BY usua_id) AS rn
FROM usuario WHERE usua_email LIKE 'est%@carga.test';
CREATE INDEX ON t_est (rn);
ANALYZE t_est;

-- 2. Materias, bancos (uno por materia) y preguntas (60 por banco)
INSERT INTO materia (mate_nombre, mate_descripcion)
SELECT 'Materia de carga ' || lpad(g::text, 2, '0'), 'Datos sintéticos'
FROM generate_series(1, 10) g;

INSERT INTO banco_pregunta (bapr_mate_id, bapr_usua_id, bapr_titulo)
SELECT m.mate_id, d.usua_id, 'Banco de ' || m.mate_nombre
FROM (SELECT mate_id, mate_nombre, row_number() OVER (ORDER BY mate_id) rn
      FROM materia WHERE mate_nombre LIKE 'Materia de carga%') m
JOIN (SELECT usua_id, row_number() OVER (ORDER BY usua_id) rn
      FROM usuario WHERE usua_email LIKE 'docente%@carga.test') d USING (rn);

INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo, preg_dificultad, preg_puntaje)
SELECT b.bapr_id, format('Pregunta %s del banco %s', g, b.bapr_id),
       CASE WHEN g % 10 < 5 THEN 'opcion_unica'
            WHEN g % 10 < 7 THEN 'opcion_multiple'
            WHEN g % 10 < 9 THEN 'verdadero_falso'
            ELSE 'abierta' END,
       (ARRAY['facil','media','dificil'])[1 + floor(random() * 3)::int],
       CASE WHEN g % 10 = 9 THEN 2.0 ELSE 1.0 END
FROM banco_pregunta b CROSS JOIN generate_series(1, 60) g;

INSERT INTO opcion_respuesta (opre_preg_id, opre_texto, opre_es_correcta)
SELECT p.preg_id, 'Opción ' || o,
       CASE p.preg_tipo WHEN 'opcion_multiple' THEN o <= 2 ELSE o = 1 END
FROM pregunta p
CROSS JOIN LATERAL generate_series(1, CASE p.preg_tipo WHEN 'verdadero_falso' THEN 2 ELSE 4 END) o
WHERE p.preg_tipo <> 'abierta';

-- 3. Exámenes cerrados (con fechas en el pasado) y 20 preguntas cada uno
INSERT INTO examen (exam_usua_id, exam_mate_id, exam_titulo, exam_fecha_inicio, exam_fecha_fin,
                    exam_duracion_minutos, exam_intentos_permitidos, exam_estado, exam_fecha_creacion)
SELECT b.bapr_usua_id, b.bapr_mate_id, 'Examen de carga ' || lpad(t.g::text, 4, '0'),
       t.t0, t.t0 + interval '7 days', 60, 2, 'cerrado', t.t0 - interval '10 days'
FROM (SELECT g, now() - make_interval(days => 15 + (random() * 150)::int) AS t0
      FROM generate_series(1, :n_examenes) g) t
JOIN LATERAL (SELECT bapr_usua_id, bapr_mate_id FROM banco_pregunta
              ORDER BY bapr_id OFFSET ((t.g - 1) % 10) LIMIT 1) b ON true;

INSERT INTO examen_pregunta (expr_exam_id, expr_preg_id, expr_orden, expr_puntaje)
SELECT x.exam_id, x.preg_id, x.rn - 1, x.preg_puntaje
FROM (SELECT e.exam_id, p.preg_id, p.preg_puntaje,
             row_number() OVER (PARTITION BY e.exam_id ORDER BY random()) rn
      FROM examen e
      JOIN banco_pregunta b ON b.bapr_mate_id = e.exam_mate_id
      JOIN pregunta p ON p.preg_bapr_id = b.bapr_id
      WHERE e.exam_titulo LIKE 'Examen de carga%') x
WHERE x.rn <= 20;

-- 4. Asignaciones (estudiantes al azar por examen) y notificación de cada una
INSERT INTO asignacion_examen (asex_exam_id, asex_usua_id, asex_fecha_asignacion, asex_estado)
SELECT e.exam_id, s.usua_id, e.exam_fecha_creacion + interval '1 day', 'pendiente'
FROM examen e
JOIN LATERAL (SELECT usua_id FROM t_est
               ORDER BY md5(e.exam_id::text || '-' || usua_id::text)
               LIMIT :asignados_por_examen) s ON true
WHERE e.exam_titulo LIKE 'Examen de carga%';

INSERT INTO notificacion (noti_usua_id, noti_tipo, noti_titulo, noti_mensaje, noti_entidad,
                          noti_entidad_id, noti_leida, noti_fecha_creacion, noti_fecha_lectura)
SELECT a.asex_usua_id, 'examen_asignado', 'Examen asignado', 'Tienes un examen asignado',
       'examen', a.asex_exam_id::text, a.leida, a.asex_fecha_asignacion,
       CASE WHEN a.leida THEN a.asex_fecha_asignacion + interval '2 hours' END
FROM (SELECT asex_usua_id, asex_exam_id, asex_fecha_asignacion, random() < 0.8 AS leida
      FROM asignacion_examen) a;

-- 5. Intentos: 1 o 2 por asignación; ~0.5 % del último intento queda "en_progreso" vencido
INSERT INTO intento (inte_asex_id, inte_numero_intento, inte_fecha_inicio, inte_fecha_limite,
                     inte_fecha_fin, inte_estado)
SELECT a.asex_id, n, t.ini, t.ini + interval '60 minutes',
       CASE WHEN n = a.k AND a.r < 0.005 THEN NULL
            ELSE t.ini + make_interval(mins => 10 + (random() * 45)::int) END,
       CASE WHEN n = a.k AND a.r < 0.005 THEN 'en_progreso' ELSE 'finalizado' END
FROM (SELECT a0.asex_id, e.exam_fecha_inicio,
             1 + (random() < 0.3)::int AS k, random() AS r
      FROM asignacion_examen a0 JOIN examen e ON e.exam_id = a0.asex_exam_id) a
CROSS JOIN LATERAL generate_series(1, a.k) n
CROSS JOIN LATERAL (SELECT a.exam_fecha_inicio
                    + make_interval(hours => (random() * 100)::int, mins => (random() * 59)::int) AS ini) t;

UPDATE asignacion_examen a
SET asex_estado = c.estado
FROM (SELECT inte_asex_id,
             CASE WHEN bool_or(inte_estado = 'en_progreso') THEN 'en_progreso'
                  WHEN count(*) FILTER (WHERE inte_estado <> 'anulado') >= 2 THEN 'completado'
                  ELSE 'pendiente' END AS estado
      FROM intento GROUP BY inte_asex_id) c
WHERE a.asex_id = c.inte_asex_id;

-- 6. Respuestas de los intentos finalizados (62 % de aciertos)
INSERT INTO respuesta_intento (rein_inte_id, rein_preg_id, rein_texto_respuesta,
                               rein_puntaje_obtenido, rein_es_correcta, rein_fecha_respuesta)
SELECT q.inte_id, q.expr_preg_id,
       CASE WHEN q.preg_tipo = 'abierta' THEN 'Respuesta de ejemplo' ELSE '' END,
       CASE WHEN q.ok THEN q.expr_puntaje ELSE 0 END, q.ok,
       q.inte_fecha_inicio + make_interval(secs => 20 + q.expr_orden * 25)
FROM (SELECT i.inte_id, i.inte_fecha_inicio, ep.expr_preg_id, ep.expr_orden, ep.expr_puntaje,
             p.preg_tipo, random() < 0.62 AS ok
      FROM intento i
      JOIN asignacion_examen a ON a.asex_id = i.inte_asex_id
      JOIN examen_pregunta ep ON ep.expr_exam_id = a.asex_exam_id
      JOIN pregunta p ON p.preg_id = ep.expr_preg_id
      WHERE i.inte_estado = 'finalizado') q;

CREATE TEMP TABLE t_inc AS
SELECT DISTINCT ON (opre_preg_id) opre_preg_id AS preg_id, opre_id
FROM opcion_respuesta WHERE NOT opre_es_correcta ORDER BY opre_preg_id, opre_id;
CREATE INDEX ON t_inc (preg_id);

INSERT INTO respuesta_opcion (reop_rein_id, reop_opre_id)
SELECT r.rein_id, o.opre_id
FROM respuesta_intento r
JOIN pregunta p ON p.preg_id = r.rein_preg_id AND p.preg_tipo <> 'abierta'
JOIN opcion_respuesta o ON o.opre_preg_id = p.preg_id
LEFT JOIN t_inc ti ON ti.preg_id = p.preg_id
WHERE (r.rein_es_correcta AND o.opre_es_correcta)
   OR (NOT r.rein_es_correcta AND o.opre_id = ti.opre_id);

-- 7. Resultados (85 % revisados, 15 % pendientes) y eventos anti-trampa
INSERT INTO resultado_examen (reex_inte_id, reex_puntaje_total, reex_puntaje_maximo, reex_nota_final,
                              reex_estado_revision, reex_revisado_por_id, reex_fecha_revision)
SELECT i.inte_id, LEAST(t.total, t.maximo), t.maximo,
       round((LEAST(t.total, t.maximo) / t.maximo * 5)::numeric, 1),
       CASE WHEN t.rev THEN 'revisado' ELSE 'pendiente' END,
       CASE WHEN t.rev THEN e.exam_usua_id END,
       CASE WHEN t.rev THEN i.inte_fecha_fin + interval '1 day' END
FROM intento i
JOIN asignacion_examen a ON a.asex_id = i.inte_asex_id
JOIN examen e ON e.exam_id = a.asex_exam_id
JOIN (SELECT r.rein_inte_id, sum(r.rein_puntaje_obtenido) total, sum(ep.expr_puntaje) maximo,
             random() < 0.85 AS rev
      FROM respuesta_intento r
      JOIN intento i2 ON i2.inte_id = r.rein_inte_id
      JOIN asignacion_examen a2 ON a2.asex_id = i2.inte_asex_id
      JOIN examen_pregunta ep ON ep.expr_exam_id = a2.asex_exam_id AND ep.expr_preg_id = r.rein_preg_id
      GROUP BY r.rein_inte_id) t ON t.rein_inte_id = i.inte_id;

INSERT INTO evento_intento (evin_inte_id, evin_tipo, evin_fecha, evin_duracion_segundos)
SELECT i.inte_id, CASE WHEN random() < 0.7 THEN 'salida_pestana' ELSE 'pegado' END,
       i.inte_fecha_inicio + make_interval(mins => ev), (random() * 30)::int
FROM (SELECT inte_id, inte_fecha_inicio, 1 + (random() * 4)::int AS cnt
      FROM intento WHERE inte_estado = 'finalizado' AND random() < 0.3) i
CROSS JOIN LATERAL generate_series(1, i.cnt) ev;

-- 8. Tabla de auditoría con fechas repartidas en los últimos 180 días
INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id,
                       audi_ip_address, audi_fecha, audi_detalle)
SELECT s.usua_id,
       (ARRAY['crear','editar','eliminar','login','asignar','calificar'])[1 + floor(random() * 6)::int],
       (ARRAY['Usuario','Examen','Pregunta','Materia','Intento'])[1 + floor(random() * 5)::int],
       (random() * 1000)::int::text,
       ('10.0.' || (random() * 255)::int || '.' || (random() * 255)::int)::inet,
       now() - make_interval(secs => (random() * 180 * 86400)::int),
       jsonb_build_object('origen', 'carga_masiva')
FROM (SELECT g, 1 + floor(random() * :n_estudiantes)::int AS r
      FROM generate_series(1, :n_auditoria) g) x
JOIN t_est s ON s.rn = x.r;

-- Reactivar triggers
DO $$
DECLARE t text;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'examenes_app' LOOP
        EXECUTE format('ALTER TABLE examenes_app.%I ENABLE TRIGGER USER', t);
    END LOOP;
END $$;
COMMIT;

SET search_path TO examenes_app;
ANALYZE;

-- Resumen
SELECT 'usuario' AS tabla, count(*) FROM usuario UNION ALL
SELECT 'examen', count(*) FROM examen UNION ALL
SELECT 'asignacion_examen', count(*) FROM asignacion_examen UNION ALL
SELECT 'intento', count(*) FROM intento UNION ALL
SELECT 'respuesta_intento', count(*) FROM respuesta_intento UNION ALL
SELECT 'respuesta_opcion', count(*) FROM respuesta_opcion UNION ALL
SELECT 'resultado_examen', count(*) FROM resultado_examen UNION ALL
SELECT 'evento_intento', count(*) FROM evento_intento UNION ALL
SELECT 'notificacion', count(*) FROM notificacion UNION ALL
SELECT 'auditoria', count(*) FROM auditoria;
