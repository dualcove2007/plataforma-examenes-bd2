-- =====================================================================
-- EVIDENCIAS DE FUNCIONAMIENTO - Base de Datos 2 (PostgreSQL 16)
-- Plataforma de exámenes en línea
--
-- Demuestra, con datos reales y sobre la base ya construida:
--   1) restricciones de integridad   2) funciones
--   3) triggers y reglas de negocio  4) control de transacciones (COMMIT / ROLLBACK)
--   5) procedimientos almacenados    6) tablas de auditoría y su inmutabilidad
--
-- REQUISITO: base con el esquema y los usuarios demo (manage.py seed).
-- Ejecutar sobre una COPIA (p. ej. examenes_restaurada), no sobre la base final:
--   psql -d examenes_restaurada -f 05_pruebas_funcionamiento.sql > salida.txt 2>&1
-- (el 2>&1 es necesario: los errores esperados se imprimen por stderr)
-- =====================================================================
\set ON_ERROR_STOP off
\set ECHO queries
\pset null '(null)'
\pset border 1
SET search_path TO examenes_app;
SET client_min_messages TO warning;

SELECT count(*) = 0 AS libre FROM materia WHERE mate_nombre = 'Evidencias BD2' \gset
\if :libre
\else
  \echo 'Este script ya se ejecutó en esta base. Usa una copia limpia.'
  \quit
\endif

SELECT clock_timestamp() AS t0 \gset
SELECT usua_id AS docente FROM usuario WHERE usua_email = 'docente@demo.com' \gset
SELECT usua_id AS est1 FROM usuario WHERE usua_email = 'estudiante@demo.com' \gset
SELECT usua_id AS est2 FROM usuario WHERE usua_email = 'laura.martinez@demo.com' \gset

-- Función auxiliar: ejecuta una sentencia y dice si fue RECHAZADA o ACEPTADA.
-- Si se acepta, la deshace (no deja datos de prueba).
CREATE FUNCTION pg_temp.probar(p_sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
    RAISE EXCEPTION USING ERRCODE = 'XX999', MESSAGE = 'ok';
  EXCEPTION
    WHEN SQLSTATE 'XX999' THEN RETURN 'ACEPTADO (revertido)';
    WHEN OTHERS THEN RETURN 'RECHAZADO [' || SQLSTATE || '] ' || left(SQLERRM, 95);
  END;
END $$;

\echo
\echo '########## 1. RESTRICCIONES DE INTEGRIDAD (todas deben ser RECHAZADAS) ##########'
SELECT t.caso, pg_temp.probar(t.sentencia) AS resultado FROM (VALUES
 ('CHECK: email sin @',
  $q$INSERT INTO usuario (usua_nombre, usua_email, usua_password, usua_rol_id) VALUES ('Prueba','sin-arroba','x',(SELECT min(rol_id) FROM rol))$q$),
 ('UNIQUE: email repetido',
  $q$INSERT INTO usuario (usua_nombre, usua_email, usua_password, usua_rol_id) VALUES ('Dup','docente@demo.com','x',(SELECT min(rol_id) FROM rol))$q$),
 ('UNIQUE: rol repetido',
  $q$INSERT INTO rol (rol_nombre) VALUES ('Docente')$q$),
 ('CHECK: pregunta con puntaje 0',
  $q$INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo, preg_puntaje) VALUES ((SELECT min(bapr_id) FROM banco_pregunta),'x','abierta',0)$q$),
 ('CHECK: tipo de pregunta inválido',
  $q$INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo) VALUES ((SELECT min(bapr_id) FROM banco_pregunta),'x','ensayo')$q$),
 ('CHECK: examen con fecha fin < inicio',
  $q$INSERT INTO examen (exam_usua_id, exam_mate_id, exam_titulo, exam_fecha_inicio, exam_fecha_fin, exam_duracion_minutos) VALUES ((SELECT usua_id FROM usuario WHERE usua_email='docente@demo.com'),(SELECT min(mate_id) FROM materia),'X', now(), now() - interval '1 day', 30)$q$),
 ('CHECK: examen con estado inválido',
  $q$INSERT INTO examen (exam_usua_id, exam_mate_id, exam_titulo, exam_fecha_inicio, exam_fecha_fin, exam_duracion_minutos, exam_estado) VALUES ((SELECT usua_id FROM usuario WHERE usua_email='docente@demo.com'),(SELECT min(mate_id) FROM materia),'X', now(), now() + interval '1 day', 30,'xyz')$q$),
 ('FK: asignar a un examen inexistente',
  $q$INSERT INTO asignacion_examen (asex_exam_id, asex_usua_id) VALUES (999999999,(SELECT usua_id FROM usuario WHERE usua_email='estudiante@demo.com'))$q$),
 ('CHECK: adjunto sin pregunta ni examen',
  $q$INSERT INTO archivo_adjunto (arad_subido_por_id, arad_archivo, arad_nombre_original, arad_tipo_mime, arad_tamano) VALUES ((SELECT usua_id FROM usuario WHERE usua_email='docente@demo.com'),'a','a','application/pdf',1)$q$),
 ('FK RESTRICT: borrar materia con bancos',
  $q$DELETE FROM materia WHERE mate_id = (SELECT bapr_mate_id FROM banco_pregunta LIMIT 1)$q$)
) AS t(caso, sentencia);

\echo
\echo '########## 2. FUNCIONES ##########'
SELECT * FROM (VALUES
 (1, 'fn_nota_final(11, 20)  -> 2.75 redondea a 2.8',  fn_nota_final(11, 20)::text),
 (2, 'fn_nota_final(5, 0)    -> examen sin puntaje = 0', fn_nota_final(5, 0)::text),
 (3, 'fn_aprobado(2.9)',  fn_aprobado(2.9)::text),
 (4, 'fn_aprobado(3.0)',  fn_aprobado(3.0)::text),
 (5, 'fn_fraccion_puntaje(unica, {7}, {7})',                 fn_fraccion_puntaje('opcion_unica',    ARRAY[7]::bigint[],   ARRAY[7]::bigint[])::text),
 (6, 'fn_fraccion_puntaje(multiple, {1,2}, {1,2})',          fn_fraccion_puntaje('opcion_multiple', ARRAY[1,2]::bigint[], ARRAY[1,2]::bigint[])::text),
 (7, 'fn_fraccion_puntaje(multiple, {1,2}, {1})  -> parcial', fn_fraccion_puntaje('opcion_multiple', ARRAY[1,2]::bigint[], ARRAY[1]::bigint[])::text),
 (8, 'fn_fraccion_puntaje(multiple, {1,2}, {1,3}) -> aciertos-errores', fn_fraccion_puntaje('opcion_multiple', ARRAY[1,2]::bigint[], ARRAY[1,3]::bigint[])::text)
) AS f(n, llamada, resultado) ORDER BY n;

\echo
\echo '########## 3. PREPARACIÓN (el docente crea materia, banco, 4 preguntas y un examen) ##########'
SELECT set_config('app.usuario', 'docente@demo.com', false), set_config('app.usuario_id', :'docente', false), set_config('app.ip', '10.0.0.5', false);
INSERT INTO materia (mate_nombre, mate_descripcion) VALUES ('Evidencias BD2', 'Datos de prueba de funcionamiento') RETURNING mate_id AS mate \gset
INSERT INTO banco_pregunta (bapr_mate_id, bapr_usua_id, bapr_titulo) VALUES (:mate, :docente, 'Banco de evidencias') RETURNING bapr_id AS banco \gset
INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo, preg_puntaje) VALUES (:banco, '¿Qué identifica de forma única cada fila de una tabla?', 'opcion_unica', 1) RETURNING preg_id AS p1 \gset
INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo, preg_puntaje) VALUES (:banco, '¿Cuáles son propiedades ACID?', 'opcion_multiple', 2) RETURNING preg_id AS p2 \gset
INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo, preg_puntaje) VALUES (:banco, 'ROLLBACK deshace los cambios de la transacción actual.', 'verdadero_falso', 1) RETURNING preg_id AS p3 \gset
INSERT INTO pregunta (preg_bapr_id, preg_enunciado, preg_tipo, preg_puntaje) VALUES (:banco, 'Explique para qué sirve un índice.', 'abierta', 2) RETURNING preg_id AS p4 \gset
INSERT INTO opcion_respuesta (opre_preg_id, opre_texto, opre_es_correcta) VALUES
  (:p1, 'La llave primaria', true), (:p1, 'Una vista', false), (:p1, 'Un trigger', false),
  (:p2, 'Atomicidad', true), (:p2, 'Aislamiento', true), (:p2, 'Redundancia', false), (:p2, 'Fragmentación', false),
  (:p3, 'Verdadero', true), (:p3, 'Falso', false);
SELECT opre_id AS p1_ok FROM opcion_respuesta WHERE opre_preg_id = :p1 AND opre_es_correcta \gset
SELECT opre_id AS p2_c1 FROM opcion_respuesta WHERE opre_preg_id = :p2 AND opre_es_correcta ORDER BY opre_id LIMIT 1 \gset
SELECT opre_id AS p3_ok FROM opcion_respuesta WHERE opre_preg_id = :p3 AND opre_es_correcta \gset
SELECT opre_id AS p3_mal FROM opcion_respuesta WHERE opre_preg_id = :p3 AND NOT opre_es_correcta \gset
INSERT INTO examen (exam_usua_id, exam_mate_id, exam_titulo, exam_descripcion, exam_fecha_inicio, exam_fecha_fin, exam_duracion_minutos, exam_intentos_permitidos)
VALUES (:docente, :mate, 'Parcial de evidencias BD2', 'Examen de demostración', now() - interval '1 hour', now() + interval '1 day', 30, 2) RETURNING exam_id AS ex \gset
INSERT INTO examen (exam_usua_id, exam_mate_id, exam_titulo, exam_fecha_inicio, exam_fecha_fin, exam_duracion_minutos)
VALUES (:docente, :mate, 'Examen vacío de prueba', now(), now() + interval '1 day', 30) RETURNING exam_id AS ex_vacio \gset

\echo
\echo '########## 4. TRIGGERS Y REGLAS DE NEGOCIO ##########'
\echo '--- 4.1 Trigger de examen_pregunta: orden y puntaje se completan solos (se insertan NULL)'
INSERT INTO examen_pregunta (expr_exam_id, expr_preg_id, expr_orden, expr_puntaje) VALUES (:ex, :p1, NULL, NULL), (:ex, :p2, NULL, NULL), (:ex, :p3, NULL, NULL), (:ex, :p4, NULL, NULL);
SELECT ep.expr_orden AS orden, ep.expr_puntaje AS puntaje, p.preg_tipo AS tipo FROM examen_pregunta ep JOIN pregunta p ON p.preg_id = ep.expr_preg_id WHERE ep.expr_exam_id = :ex ORDER BY ep.expr_orden;

\echo '--- 4.2 Trigger de transición de estado y de publicación (reglas rechazadas)'
SELECT 'Publicar un examen SIN preguntas' AS caso, pg_temp.probar('UPDATE examen SET exam_estado = ''publicado'' WHERE exam_id = ' || :ex_vacio) AS resultado
UNION ALL
SELECT 'Saltar de borrador a cerrado', pg_temp.probar('UPDATE examen SET exam_estado = ''cerrado'' WHERE exam_id = ' || :ex)
UNION ALL
SELECT 'Asignar el examen a un docente (no estudiante)', pg_temp.probar('INSERT INTO asignacion_examen (asex_exam_id, asex_usua_id) VALUES (' || :ex || ', ' || :docente || ')');

\echo '--- 4.3 Trigger de asignación: asignar 2 estudiantes genera UNA fila de auditoría por sentencia'
INSERT INTO asignacion_examen (asex_exam_id, asex_usua_id) VALUES (:ex, :est1), (:ex, :est2);
SELECT audi_accion AS accion, audi_entidad AS entidad, audi_detalle AS detalle FROM auditoria WHERE audi_accion = 'asignar' AND audi_entidad_id = :'ex' ORDER BY audi_id DESC LIMIT 1;

\echo '--- 4.4 Editar el examen: historial_cambio guarda cada campo modificado (valor anterior y nuevo)'
UPDATE examen SET exam_titulo = 'Parcial de evidencias BD2 (v2)', exam_duracion_minutos = 45 WHERE exam_id = :ex;
SELECT hica_campo AS campo, hica_valor_anterior AS anterior, hica_valor_nuevo AS nuevo FROM historial_cambio WHERE hica_entidad_id = :'ex' AND hica_fecha >= :'t0' ORDER BY hica_id;

\echo '--- 4.5 Publicar: valida reglas, registra historial_estado y notifica a los asignados'
UPDATE examen SET exam_estado = 'publicado' WHERE exam_id = :ex;
SELECT hies_entidad AS entidad, hies_estado_anterior AS anterior, hies_estado_nuevo AS nuevo FROM historial_estado WHERE hies_entidad_id = :'ex' ORDER BY hies_id;
SELECT u.usua_email AS destinatario, n.noti_tipo AS tipo, n.noti_titulo AS titulo FROM notificacion n JOIN usuario u ON u.usua_id = n.noti_usua_id WHERE n.noti_usua_id IN (:est1, :est2) AND n.noti_fecha_creacion >= :'t0' ORDER BY n.noti_id;
SELECT 'Agregar una pregunta a un examen ya publicado' AS caso, pg_temp.probar('INSERT INTO examen_pregunta (expr_exam_id, expr_preg_id) VALUES (' || :ex || ', ' || :p1 || ')') AS resultado;

\echo
\echo '########## 5. CONTROL DE TRANSACCIONES ##########'
SELECT set_config('app.usuario', 'estudiante@demo.com', false), set_config('app.usuario_id', :'est1', false), set_config('app.ip', '10.0.0.8', false);
SELECT asex_id AS asex1 FROM asignacion_examen WHERE asex_exam_id = :ex AND asex_usua_id = :est1 \gset
SELECT asex_id AS asex2 FROM asignacion_examen WHERE asex_exam_id = :ex AND asex_usua_id = :est2 \gset

\echo '--- 5.1 ROLLBACK: se inicia un intento dentro de una transacción y se deshace'
SELECT count(*) AS intentos_antes FROM intento WHERE inte_asex_id = :asex1;
BEGIN;
CALL sp_iniciar_intento(:est1, :asex1, NULL, NULL);
SELECT count(*) AS intentos_dentro_de_la_transaccion FROM intento WHERE inte_asex_id = :asex1;
ROLLBACK;
SELECT count(*) AS intentos_despues_del_rollback FROM intento WHERE inte_asex_id = :asex1;

\echo '--- 5.2 COMMIT: la misma operación, confirmada'
BEGIN;
CALL sp_iniciar_intento(:est1, :asex1, NULL, NULL) \gset r_
COMMIT;
SELECT inte_id, inte_numero_intento AS numero, inte_estado AS estado, inte_fecha_limite - inte_fecha_inicio AS duracion_permitida FROM intento WHERE inte_asex_id = :asex1;
\echo '--- 5.3 Reanudar: iniciar de nuevo NO crea otro intento (o_creado = false)'
CALL sp_iniciar_intento(:est1, :asex1, NULL, NULL);
SELECT 'Segundo intento "en_progreso" a la fuerza (índice único parcial)' AS caso, pg_temp.probar('INSERT INTO intento (inte_asex_id, inte_numero_intento, inte_fecha_limite) VALUES (' || :asex1 || ', 2, now() + interval ''1 hour'')') AS resultado;

\echo '--- 5.4 Registrar respuestas (sp_registrar_respuesta)'
CALL sp_registrar_respuesta(:r_o_inte_id, :p1, ARRAY[:p1_ok]::bigint[], NULL, NULL);
CALL sp_registrar_respuesta(:r_o_inte_id, :p2, ARRAY[:p2_c1]::bigint[], NULL, NULL);
CALL sp_registrar_respuesta(:r_o_inte_id, :p3, ARRAY[:p3_ok]::bigint[], NULL, NULL);
CALL sp_registrar_respuesta(:r_o_inte_id, :p4, ARRAY[]::bigint[], 'Un índice acelera las búsquedas evitando recorrer toda la tabla.', NULL);
SELECT 'Responder con una opción que no pertenece a la pregunta' AS caso, pg_temp.probar('CALL sp_registrar_respuesta(' || :r_o_inte_id || ', ' || :p1 || ', ARRAY[' || :p3_ok || ']::bigint[], NULL, NULL)') AS resultado;

\echo '--- 5.5 ROLLBACK dentro del procedimiento: cierre con estado inválido (ERROR esperado)'
CALL sp_finalizar_intento(:r_o_inte_id, 'inventado', NULL);
SELECT inte_estado AS estado_del_intento, (SELECT count(*) FROM resultado_examen WHERE reex_inte_id = :r_o_inte_id) AS resultados_creados FROM intento WHERE inte_id = :r_o_inte_id;

\echo '--- 5.6 COMMIT dentro del procedimiento: finalizar y calificar automáticamente'
CALL sp_finalizar_intento(:r_o_inte_id, 'finalizado', NULL) \gset r2_
SELECT reex_puntaje_total AS total, reex_puntaje_maximo AS maximo, reex_nota_final AS nota, reex_estado_revision AS revision FROM resultado_examen WHERE reex_id = :r2_o_reex_id;
SELECT p.preg_tipo AS tipo, r.rein_puntaje_obtenido AS puntaje, r.rein_es_correcta AS es_correcta FROM respuesta_intento r JOIN pregunta p ON p.preg_id = r.rein_preg_id WHERE r.rein_inte_id = :r_o_inte_id ORDER BY r.rein_id;
\echo '--- 5.7 Idempotencia: finalizar otra vez devuelve el mismo resultado'
CALL sp_finalizar_intento(:r_o_inte_id, 'finalizado', NULL);
SELECT 'Nota fuera de rango (7) en resultado_examen' AS caso, pg_temp.probar('UPDATE resultado_examen SET reex_nota_final = 7 WHERE reex_id = ' || :r2_o_reex_id) AS resultado;

\echo '--- 5.8 El docente califica la pregunta abierta (primero un puntaje inválido: ROLLBACK; luego el válido: COMMIT)'
SELECT set_config('app.usuario', 'docente@demo.com', false), set_config('app.usuario_id', :'docente', false);
SELECT rein_id AS rein4 FROM respuesta_intento WHERE rein_inte_id = :r_o_inte_id AND rein_preg_id = :p4 \gset
CALL sp_calificar_abierta(:r2_o_reex_id, :docente, ('[{"respuesta": ' || :rein4 || ', "puntaje": 99}]')::jsonb, NULL);
SELECT reex_estado_revision AS revision_tras_el_error, reex_nota_final AS nota FROM resultado_examen WHERE reex_id = :r2_o_reex_id;
CALL sp_calificar_abierta(:r2_o_reex_id, :docente, ('[{"respuesta": ' || :rein4 || ', "puntaje": 1.5}]')::jsonb, NULL);
SELECT reex_puntaje_total AS total, reex_puntaje_maximo AS maximo, reex_nota_final AS nota, reex_estado_revision AS revision, fn_aprobado(reex_nota_final) AS aprobado FROM resultado_examen WHERE reex_id = :r2_o_reex_id;
SELECT n.noti_tipo AS tipo, n.noti_titulo AS titulo FROM notificacion n WHERE n.noti_usua_id = :est1 AND n.noti_tipo = 'resultado_revisado' AND n.noti_fecha_creacion >= :'t0';

\echo '--- 5.9 Tareas programadas (pg_cron): intento vencido -> sp_expirar_intentos_vencidos'
SELECT set_config('app.usuario', 'laura.martinez@demo.com', false), set_config('app.usuario_id', :'est2', false);
CALL sp_iniciar_intento(:est2, :asex2, NULL, NULL) \gset r3_
UPDATE intento SET inte_fecha_inicio = now() - interval '3 hours', inte_fecha_limite = now() - interval '2 hours' WHERE inte_id = :r3_o_inte_id;
SELECT fn_segundos_restantes(:r3_o_inte_id) AS segundos_restantes, inte_estado AS estado_antes FROM intento WHERE inte_id = :r3_o_inte_id;
CALL sp_expirar_intentos_vencidos(NULL);
SELECT i.inte_estado AS estado_despues, r.reex_nota_final AS nota, r.reex_estado_revision AS revision FROM intento i LEFT JOIN resultado_examen r ON r.reex_inte_id = i.inte_id WHERE i.inte_id = :r3_o_inte_id;

\echo '--- 5.10 Tareas programadas: examen vencido -> sp_cerrar_examenes_vencidos'
UPDATE examen SET exam_fecha_inicio = now() - interval '2 days', exam_fecha_fin = now() - interval '1 hour' WHERE exam_id = :ex;
SELECT exam_estado AS estado_antes FROM examen WHERE exam_id = :ex;
CALL sp_cerrar_examenes_vencidos(NULL);
SELECT exam_estado AS estado_despues FROM examen WHERE exam_id = :ex;
SELECT hies_estado_anterior AS anterior, hies_estado_nuevo AS nuevo FROM historial_estado WHERE hies_entidad_id = :'ex' ORDER BY hies_id;

\echo
\echo '########## 6. TABLAS DE AUDITORÍA ##########'
\echo '--- 6.1 Tabla auditoria (acciones de negocio registradas por triggers durante esta prueba)'
SELECT audi_accion AS accion, audi_entidad AS entidad, count(*) AS veces FROM auditoria WHERE audi_fecha >= :'t0' GROUP BY 1, 2 ORDER BY 2, 1;
\echo '--- 6.2 Tablas aud_* (copia fila a fila: I = insert, U = update, D = delete)'
SELECT t.tabla, a.operacion, count(*) AS filas FROM (
  SELECT 'aud_examen' AS tabla, operacion, fecha_operacion FROM aud_examen UNION ALL
  SELECT 'aud_asignacion_examen', operacion, fecha_operacion FROM aud_asignacion_examen UNION ALL
  SELECT 'aud_intento', operacion, fecha_operacion FROM aud_intento UNION ALL
  SELECT 'aud_respuesta_intento', operacion, fecha_operacion FROM aud_respuesta_intento UNION ALL
  SELECT 'aud_resultado_examen', operacion, fecha_operacion FROM aud_resultado_examen) a
JOIN (VALUES ('aud_examen'), ('aud_asignacion_examen'), ('aud_intento'), ('aud_respuesta_intento'), ('aud_resultado_examen')) t(tabla) ON t.tabla = a.tabla
WHERE a.fecha_operacion >= :'t0' GROUP BY 1, 2 ORDER BY 1, 2;
\echo '--- 6.3 Historia de UN intento en aud_intento: quién y cuándo cambió su estado'
SELECT aud_id, operacion, usuario_operacion AS usuario, inte_estado AS estado FROM aud_intento WHERE inte_id = :r_o_inte_id ORDER BY aud_id;
\echo '--- 6.4 Las contraseñas se enmascaran en la auditoría'
SELECT operacion, usua_email AS email, usua_password AS password_auditada FROM aud_usuario ORDER BY aud_id DESC LIMIT 3;
\echo '--- 6.5 Las tablas aud_* son de solo inserción (UPDATE y DELETE se rechazan)'
SELECT 'UPDATE sobre aud_examen' AS caso, pg_temp.probar('UPDATE aud_examen SET operacion = ''D''') AS resultado
UNION ALL SELECT 'DELETE sobre aud_examen', pg_temp.probar('DELETE FROM aud_examen');

\echo
\echo '########## FIN DE LAS PRUEBAS ##########'
