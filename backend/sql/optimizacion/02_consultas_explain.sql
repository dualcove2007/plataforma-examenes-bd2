-- =====================================================================
-- FASE 5 - Consultas representativas para medir con EXPLAIN ANALYZE
-- Correr ANTES de crear los índices (evidencia "antes") y DESPUÉS
-- (evidencia "después"). Misma base, mismos datos, mismas consultas.
--
-- Uso:  psql -d examenes_opt -f 02_consultas_explain.sql > explain_antes.txt
-- Para repetir la medición con la caché caliente, corre el archivo 2 veces
-- y quédate con la segunda salida.
-- =====================================================================
SET search_path TO examenes_app;
SET max_parallel_workers_per_gather = 0;  -- planes comparables y estables

\echo '--- Q1: exámenes asignados a un estudiante (pantalla "Mis exámenes")'
EXPLAIN (ANALYZE, BUFFERS)
SELECT a.asex_id, e.exam_titulo, a.asex_estado
FROM asignacion_examen a JOIN examen e ON e.exam_id = a.asex_exam_id
WHERE a.asex_usua_id = (SELECT usua_id FROM usuario WHERE usua_email = 'est00500@carga.test')
ORDER BY a.asex_fecha_asignacion DESC;

\echo '--- Q2: notificaciones no leídas de un usuario (campana)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM notificacion
WHERE noti_usua_id = (SELECT usua_id FROM usuario WHERE usua_email = 'est00500@carga.test')
  AND NOT noti_leida;

\echo '--- Q3: intentos en progreso con el tiempo vencido (lo que usa sp_expirar_intentos_vencidos)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT inte_id FROM intento
WHERE inte_estado = 'en_progreso' AND inte_fecha_limite < now();

\echo '--- Q4: estadística de una pregunta (aciertos por pregunta)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*), avg(rein_es_correcta::int)
FROM respuesta_intento
WHERE rein_preg_id = (SELECT rein_preg_id FROM respuesta_intento WHERE rein_id = 1000);

\echo '--- Q5: cuántas veces se eligió una opción'
EXPLAIN (ANALYZE, BUFFERS)
SELECT count(*) FROM respuesta_opcion
WHERE reop_opre_id = (SELECT reop_opre_id FROM respuesta_opcion WHERE reop_id = 1000);

\echo '--- Q6: auditoría reciente por entidad (pantalla de auditoría)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT audi_id, audi_accion, audi_entidad, audi_fecha
FROM auditoria
WHERE audi_fecha >= now() - interval '7 days' AND audi_entidad = 'Examen'
ORDER BY audi_fecha DESC LIMIT 50;

\echo '--- Q7: auditoría de un usuario'
EXPLAIN (ANALYZE, BUFFERS)
SELECT audi_id, audi_accion, audi_fecha FROM auditoria
WHERE audi_usua_id = (SELECT usua_id FROM usuario WHERE usua_email = 'est00500@carga.test')
ORDER BY audi_fecha DESC LIMIT 20;

\echo '--- Q8: resultados pendientes de revisión de los exámenes de un docente'
EXPLAIN (ANALYZE, BUFFERS)
SELECT r.reex_id, e.exam_titulo, i.inte_fecha_fin
FROM resultado_examen r
JOIN intento i ON i.inte_id = r.reex_inte_id
JOIN asignacion_examen a ON a.asex_id = i.inte_asex_id
JOIN examen e ON e.exam_id = a.asex_exam_id
WHERE e.exam_usua_id = (SELECT usua_id FROM usuario WHERE usua_email = 'docente03@carga.test')
  AND r.reex_estado_revision = 'pendiente';

\echo '--- Q9: eventos anti-trampa de un intento'
EXPLAIN (ANALYZE, BUFFERS)
SELECT * FROM evento_intento
WHERE evin_inte_id = (SELECT min(evin_inte_id) FROM evento_intento);

\echo '--- Q10: opciones de las preguntas de un examen (calificación)'
EXPLAIN (ANALYZE, BUFFERS)
SELECT ep.expr_preg_id, o.opre_id, o.opre_es_correcta
FROM examen_pregunta ep JOIN opcion_respuesta o ON o.opre_preg_id = ep.expr_preg_id
WHERE ep.expr_exam_id = (SELECT min(exam_id) FROM examen);
