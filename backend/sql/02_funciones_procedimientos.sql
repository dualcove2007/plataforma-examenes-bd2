-- =====================================================================
-- BLOQUE 2: Funciones y procedimientos almacenados
-- Requiere haber ejecutado antes 01_esquema.sql.
--
-- Convención:
--   fn_*  funciones. Las de cálculo son puras; las que escriben datos
--         (fn_calificar_intento, fn_recalcular_resultado, ...) NO controlan
--         transacciones y las usan los procedimientos.
--   sp_*  procedimientos (se invocan con CALL). Los que llevan COMMIT /
--         ROLLBACK deben llamarse en modo autocommit (fuera de un BEGIN).
-- Errores de negocio: SQLSTATE P0001 (validación) y P0002 (no encontrado).
-- =====================================================================
SET search_path TO examenes_app;

-- ---------------------------------------------------------------------
-- 1. FUNCIONES DE CÁLCULO
-- ---------------------------------------------------------------------

-- Fracción (0 a 1) del puntaje de una pregunta cerrada.
--  * opcion_unica / verdadero_falso: todo o nada.
--  * opcion_multiple: (aciertos - errores) / total de correctas, mínimo 0.
CREATE OR REPLACE FUNCTION fn_fraccion_puntaje(
    p_tipo          varchar,
    p_correctas     bigint[],
    p_seleccionadas bigint[]
) RETURNS double precision
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE
    c bigint[] := COALESCE(p_correctas, '{}');
    s bigint[] := COALESCE(p_seleccionadas, '{}');
    aciertos int;
    errores  int;
BEGIN
    IF p_tipo IN ('opcion_unica', 'verdadero_falso') THEN
        RETURN CASE WHEN c @> s AND s @> c THEN 1.0 ELSE 0.0 END;
    END IF;
    IF cardinality(c) = 0 THEN
        RETURN 0.0;
    END IF;
    aciertos := cardinality(ARRAY(SELECT unnest(s) INTERSECT SELECT unnest(c)));
    errores  := cardinality(ARRAY(SELECT unnest(s) EXCEPT    SELECT unnest(c)));
    RETURN GREATEST(0.0, (aciertos - errores)::double precision / cardinality(c));
END $$;

-- Nota en escala 0 a 5.0 (un decimal).
CREATE OR REPLACE FUNCTION fn_nota_final(p_total double precision, p_maximo double precision)
RETURNS double precision
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN COALESCE(p_maximo, 0) > 0
                THEN round((p_total / p_maximo * 5.0)::numeric, 1)::double precision
                ELSE 0.0 END
$$;

-- Nota mínima para aprobar (NOTA_APROBATORIA del backend original = 3.0)
CREATE OR REPLACE FUNCTION fn_aprobado(p_nota double precision)
RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$ SELECT p_nota >= 3.0 $$;

-- Segundos que le quedan a un intento en progreso (0 si ya no lo está).
CREATE OR REPLACE FUNCTION fn_segundos_restantes(p_inte_id bigint)
RETURNS integer
LANGUAGE sql STABLE AS $$
    SELECT COALESCE(
        (SELECT CASE WHEN inte_estado = 'en_progreso'
                     THEN GREATEST(0, floor(extract(epoch FROM inte_fecha_limite - now())))::int
                     ELSE 0 END
         FROM intento WHERE inte_id = p_inte_id), 0)
$$;

-- Intentos usados de una asignación (los anulados no cuentan).
CREATE OR REPLACE FUNCTION fn_intentos_usados(p_asex_id bigint)
RETURNS integer
LANGUAGE sql STABLE AS $$
    SELECT count(*)::int FROM intento
    WHERE inte_asex_id = p_asex_id AND inte_estado <> 'anulado'
$$;

-- ---------------------------------------------------------------------
-- 2. FUNCIONES DE APOYO QUE ESCRIBEN DATOS (sin control de transacción)
-- ---------------------------------------------------------------------

-- Deja la asignación en el estado que corresponde según sus intentos.
CREATE OR REPLACE FUNCTION fn_actualizar_asignacion(p_asex_id bigint)
RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    v_permitidos smallint;
    v_nuevo      varchar(12);
BEGIN
    SELECT e.exam_intentos_permitidos INTO v_permitidos
    FROM asignacion_examen a JOIN examen e ON e.exam_id = a.asex_exam_id
    WHERE a.asex_id = p_asex_id;
    IF NOT FOUND THEN RETURN; END IF;

    IF EXISTS (SELECT 1 FROM intento WHERE inte_asex_id = p_asex_id AND inte_estado = 'en_progreso') THEN
        v_nuevo := 'en_progreso';
    ELSIF fn_intentos_usados(p_asex_id) >= v_permitidos THEN
        v_nuevo := 'completado';
    ELSE
        v_nuevo := 'pendiente';
    END IF;

    UPDATE asignacion_examen SET asex_estado = v_nuevo
    WHERE asex_id = p_asex_id AND asex_estado IS DISTINCT FROM v_nuevo;
END $$;

-- Califica todas las preguntas del examen de un intento (incluye las sin responder).
--  * cerradas: puntaje = puntaje de la pregunta en el examen x fracción
--  * abiertas con texto: puntaje NULL (pendiente de revisión docente)
--  * abiertas vacías: 0
CREATE OR REPLACE FUNCTION fn_calificar_intento(p_inte_id bigint)
RETURNS void
LANGUAGE sql AS $$
    INSERT INTO respuesta_intento (rein_inte_id, rein_preg_id, rein_puntaje_obtenido, rein_es_correcta)
    SELECT i.inte_id, ep.expr_preg_id, calc.puntaje, calc.correcta
    FROM intento i
    JOIN asignacion_examen a  ON a.asex_id = i.inte_asex_id
    JOIN examen_pregunta  ep  ON ep.expr_exam_id = a.asex_exam_id
    JOIN pregunta         p   ON p.preg_id = ep.expr_preg_id
    LEFT JOIN respuesta_intento r
           ON r.rein_inte_id = i.inte_id AND r.rein_preg_id = ep.expr_preg_id
    CROSS JOIN LATERAL (
        SELECT fn_fraccion_puntaje(
                   p.preg_tipo,
                   ARRAY(SELECT o.opre_id FROM opcion_respuesta o
                         WHERE o.opre_preg_id = p.preg_id AND o.opre_es_correcta),
                   ARRAY(SELECT ro.reop_opre_id FROM respuesta_opcion ro
                         WHERE ro.reop_rein_id = r.rein_id)) AS fr
    ) f
    CROSS JOIN LATERAL (
        SELECT CASE
                 WHEN p.preg_tipo = 'abierta' THEN
                      CASE WHEN btrim(COALESCE(r.rein_texto_respuesta, '')) <> ''
                           THEN NULL::double precision ELSE 0.0 END
                 ELSE round((ep.expr_puntaje * f.fr)::numeric, 2)::double precision
               END AS puntaje,
               CASE
                 WHEN p.preg_tipo = 'abierta' THEN
                      CASE WHEN btrim(COALESCE(r.rein_texto_respuesta, '')) <> ''
                           THEN NULL::boolean ELSE false END
                 ELSE f.fr = 1.0
               END AS correcta
    ) calc
    WHERE i.inte_id = p_inte_id
    ON CONFLICT (rein_inte_id, rein_preg_id) DO UPDATE
        SET rein_puntaje_obtenido = EXCLUDED.rein_puntaje_obtenido,
            rein_es_correcta      = EXCLUDED.rein_es_correcta
$$;

-- Recalcula (o crea) el resultado del intento. Devuelve reex_id.
--  * sin pendientes            -> 'revisado' (y registra al docente si intervino)
--  * con pendientes + docente  -> 'en_revision'
--  * con pendientes sin docente-> 'pendiente'
CREATE OR REPLACE FUNCTION fn_recalcular_resultado(p_inte_id bigint, p_docente_id bigint DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    v_maximo     double precision;
    v_total      double precision;
    v_pendientes int;
    v_estado     varchar(12);
    v_reex_id    bigint;
BEGIN
    SELECT COALESCE(sum(ep.expr_puntaje), 0) INTO v_maximo
    FROM intento i
    JOIN asignacion_examen a ON a.asex_id = i.inte_asex_id
    JOIN examen_pregunta ep  ON ep.expr_exam_id = a.asex_exam_id
    WHERE i.inte_id = p_inte_id;

    SELECT COALESCE(sum(COALESCE(rein_puntaje_obtenido, 0)), 0),
           count(*) FILTER (WHERE rein_puntaje_obtenido IS NULL)
      INTO v_total, v_pendientes
    FROM respuesta_intento WHERE rein_inte_id = p_inte_id;

    v_estado := CASE WHEN v_pendientes = 0 THEN 'revisado'
                     WHEN p_docente_id IS NOT NULL THEN 'en_revision'
                     ELSE 'pendiente' END;

    INSERT INTO resultado_examen (reex_inte_id, reex_puntaje_total, reex_puntaje_maximo,
                                  reex_nota_final, reex_estado_revision,
                                  reex_revisado_por_id, reex_fecha_revision)
    VALUES (p_inte_id, round(v_total::numeric, 2), round(v_maximo::numeric, 2),
            fn_nota_final(v_total, v_maximo), v_estado,
            CASE WHEN v_estado = 'revisado' THEN p_docente_id END,
            CASE WHEN v_estado = 'revisado' AND p_docente_id IS NOT NULL THEN now() END)
    ON CONFLICT (reex_inte_id) DO UPDATE SET
        reex_puntaje_total   = EXCLUDED.reex_puntaje_total,
        reex_puntaje_maximo  = EXCLUDED.reex_puntaje_maximo,
        reex_nota_final      = EXCLUDED.reex_nota_final,
        reex_estado_revision = EXCLUDED.reex_estado_revision,
        reex_revisado_por_id = CASE WHEN EXCLUDED.reex_estado_revision = 'revisado' AND p_docente_id IS NOT NULL
                                    THEN p_docente_id ELSE resultado_examen.reex_revisado_por_id END,
        reex_fecha_revision  = CASE WHEN EXCLUDED.reex_estado_revision = 'revisado' AND p_docente_id IS NOT NULL
                                    THEN now() ELSE resultado_examen.reex_fecha_revision END
    RETURNING reex_id INTO v_reex_id;

    RETURN v_reex_id;
END $$;

-- Cierra un intento en progreso: estado + fecha de fin, califica, genera el
-- resultado y actualiza la asignación. Todo o nada (lo envuelven los sp_*).
CREATE OR REPLACE FUNCTION fn_cerrar_intento(p_inte_id bigint, p_estado varchar)
RETURNS bigint
LANGUAGE plpgsql AS $$
DECLARE
    v_asex_id bigint;
BEGIN
    IF p_estado NOT IN ('finalizado', 'expirado') THEN
        RAISE EXCEPTION 'Estado de cierre inválido: %', p_estado USING ERRCODE = 'P0001';
    END IF;

    UPDATE intento
       SET inte_estado = p_estado,
           inte_fecha_fin = LEAST(now(), inte_fecha_limite)
     WHERE inte_id = p_inte_id AND inte_estado = 'en_progreso'
    RETURNING inte_asex_id INTO v_asex_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El intento % no está en progreso.', p_inte_id USING ERRCODE = 'P0001';
    END IF;

    PERFORM fn_calificar_intento(p_inte_id);
    PERFORM fn_actualizar_asignacion(v_asex_id);
    RETURN fn_recalcular_resultado(p_inte_id);
END $$;

-- ---------------------------------------------------------------------
-- 3. PROCEDIMIENTOS ALMACENADOS
-- ---------------------------------------------------------------------

-- Inicia un intento o reanuda el que esté en progreso.
-- Devuelve: o_inte_id y o_creado (true = nuevo, false = reanudado).
CREATE OR REPLACE PROCEDURE sp_iniciar_intento(
    p_usua_id bigint,
    p_asex_id bigint,
    INOUT o_inte_id bigint  DEFAULT NULL,
    INOUT o_creado  boolean DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_exam   examen%ROWTYPE;
    v_limite timestamptz;
    r        record;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM asignacion_examen
                   WHERE asex_id = p_asex_id AND asex_usua_id = p_usua_id) THEN
        RAISE EXCEPTION 'No tienes esa asignación.' USING ERRCODE = 'P0002';
    END IF;

    -- Bloquea la asignación: evita dos intentos simultáneos del mismo estudiante
    PERFORM 1 FROM asignacion_examen WHERE asex_id = p_asex_id FOR UPDATE;

    -- Cierra primero los intentos vencidos (tolerancia de 5 segundos)
    FOR r IN SELECT inte_id FROM intento
             WHERE inte_asex_id = p_asex_id AND inte_estado = 'en_progreso'
               AND now() > inte_fecha_limite + interval '5 seconds'
    LOOP
        PERFORM fn_cerrar_intento(r.inte_id, 'expirado');
    END LOOP;

    SELECT inte_id INTO o_inte_id FROM intento
    WHERE inte_asex_id = p_asex_id AND inte_estado = 'en_progreso';
    IF FOUND THEN
        o_creado := false;      -- reanuda el mismo intento
        RETURN;
    END IF;

    SELECT e.* INTO v_exam
    FROM asignacion_examen a JOIN examen e ON e.exam_id = a.asex_exam_id
    WHERE a.asex_id = p_asex_id;

    IF v_exam.exam_estado <> 'publicado' THEN
        RAISE EXCEPTION 'El examen no está publicado.' USING ERRCODE = 'P0001';
    ELSIF now() < v_exam.exam_fecha_inicio THEN
        RAISE EXCEPTION 'El examen aún no ha comenzado.' USING ERRCODE = 'P0001';
    ELSIF now() >= v_exam.exam_fecha_fin THEN
        RAISE EXCEPTION 'El examen ya terminó.' USING ERRCODE = 'P0001';
    ELSIF fn_intentos_usados(p_asex_id) >= v_exam.exam_intentos_permitidos THEN
        RAISE EXCEPTION 'Ya usaste todos tus intentos.' USING ERRCODE = 'P0001';
    END IF;

    v_limite := LEAST(now() + make_interval(mins => v_exam.exam_duracion_minutos),
                      v_exam.exam_fecha_fin);

    INSERT INTO intento (inte_asex_id, inte_numero_intento, inte_fecha_limite)
    VALUES (p_asex_id,
            (SELECT count(*) + 1 FROM intento WHERE inte_asex_id = p_asex_id),
            v_limite)
    RETURNING inte_id INTO o_inte_id;

    PERFORM fn_actualizar_asignacion(p_asex_id);
    o_creado := true;
END $$;

-- Guarda (o reemplaza) la respuesta a una pregunta.
-- o_estado = 'guardada' | 'expirado' (el tiempo se acabó: el intento se cierra y califica)
-- Nota: no lanza error cuando expira, para que el cierre no se deshaga.
CREATE OR REPLACE PROCEDURE sp_registrar_respuesta(
    p_inte_id  bigint,
    p_preg_id  bigint,
    p_opciones bigint[],
    p_texto    text,
    INOUT o_estado text DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_int     intento%ROWTYPE;
    v_tipo    varchar(20);
    v_validas bigint[];
    v_opc     bigint[] := ARRAY(SELECT DISTINCT unnest(COALESCE(p_opciones, '{}')));
    v_texto   text     := COALESCE(p_texto, '');
    v_rein_id bigint;
BEGIN
    SELECT * INTO v_int FROM intento WHERE inte_id = p_inte_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Intento no encontrado.' USING ERRCODE = 'P0002';
    END IF;

    IF v_int.inte_estado = 'en_progreso'
       AND now() > v_int.inte_fecha_limite + interval '5 seconds' THEN
        PERFORM fn_cerrar_intento(p_inte_id, 'expirado');
        o_estado := 'expirado';
        RETURN;
    END IF;

    IF v_int.inte_estado <> 'en_progreso' THEN
        RAISE EXCEPTION '%', CASE WHEN v_int.inte_estado = 'expirado'
                                  THEN 'Se acabó el tiempo: tu intento se cerró.'
                                  ELSE 'El intento ya no está en progreso.' END
              USING ERRCODE = 'P0001';
    END IF;

    SELECT p.preg_tipo INTO v_tipo
    FROM asignacion_examen a
    JOIN examen_pregunta ep ON ep.expr_exam_id = a.asex_exam_id AND ep.expr_preg_id = p_preg_id
    JOIN pregunta p         ON p.preg_id = ep.expr_preg_id
    WHERE a.asex_id = v_int.inte_asex_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La pregunta no pertenece a este examen.' USING ERRCODE = 'P0001';
    END IF;

    IF v_tipo = 'abierta' THEN
        IF cardinality(v_opc) > 0 THEN
            RAISE EXCEPTION 'Esta pregunta es abierta: responde con texto.' USING ERRCODE = 'P0001';
        END IF;
    ELSE
        IF btrim(v_texto) <> '' THEN
            RAISE EXCEPTION 'Esta pregunta no admite texto.' USING ERRCODE = 'P0001';
        END IF;
        v_validas := ARRAY(SELECT opre_id FROM opcion_respuesta WHERE opre_preg_id = p_preg_id);
        IF NOT (v_validas @> v_opc) THEN
            RAISE EXCEPTION 'Hay opciones que no son de esta pregunta.' USING ERRCODE = 'P0001';
        END IF;
        IF v_tipo IN ('opcion_unica', 'verdadero_falso') AND cardinality(v_opc) > 1 THEN
            RAISE EXCEPTION 'Esta pregunta admite una sola opción.' USING ERRCODE = 'P0001';
        END IF;
    END IF;

    INSERT INTO respuesta_intento (rein_inte_id, rein_preg_id, rein_texto_respuesta, rein_fecha_respuesta)
    VALUES (p_inte_id, p_preg_id, v_texto, now())
    ON CONFLICT (rein_inte_id, rein_preg_id) DO UPDATE
        SET rein_texto_respuesta = EXCLUDED.rein_texto_respuesta,
            rein_fecha_respuesta = EXCLUDED.rein_fecha_respuesta
    RETURNING rein_id INTO v_rein_id;

    DELETE FROM respuesta_opcion WHERE reop_rein_id = v_rein_id;
    INSERT INTO respuesta_opcion (reop_rein_id, reop_opre_id)
    SELECT v_rein_id, unnest(v_opc);

    o_estado := 'guardada';
END $$;

-- Finaliza (envía) un intento: cierra, califica y genera el resultado.
-- CONTROL DE TRANSACCIONES: el trabajo se hace en un bloque interno con manejo
-- de excepciones; si algo falla se hace ROLLBACK y se relanza el error; si todo
-- sale bien se hace COMMIT. Es idempotente: si ya estaba cerrado solo devuelve el resultado.
-- Si el estudiante envía después del límite (+5 s), se cierra como 'expirado'.
-- Llamar en autocommit (sin BEGIN previo).
CREATE OR REPLACE PROCEDURE sp_finalizar_intento(
    p_inte_id bigint,
    p_estado  varchar DEFAULT 'finalizado',
    INOUT o_reex_id bigint DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_int   intento%ROWTYPE;
    v_final varchar;
    v_msg   text;
    v_state text;
BEGIN
    SELECT * INTO v_int FROM intento WHERE inte_id = p_inte_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Intento no encontrado.' USING ERRCODE = 'P0002';
    END IF;
    IF v_int.inte_estado = 'anulado' THEN
        RAISE EXCEPTION 'El intento fue anulado.' USING ERRCODE = 'P0001';
    END IF;

    IF v_int.inte_estado = 'en_progreso' THEN
        v_final := CASE WHEN p_estado = 'finalizado'
                         AND now() > v_int.inte_fecha_limite + interval '5 seconds'
                        THEN 'expirado' ELSE p_estado END;
        BEGIN
            o_reex_id := fn_cerrar_intento(p_inte_id, v_final);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
            ROLLBACK;
            RAISE EXCEPTION '%', v_msg USING ERRCODE = v_state;
        END;
        COMMIT;
    ELSE
        SELECT reex_id INTO o_reex_id FROM resultado_examen WHERE reex_inte_id = p_inte_id;
    END IF;
END $$;

-- El docente califica preguntas abiertas.
-- p_calificaciones: [{"respuesta": <rein_id>, "puntaje": <numero>}, ...]
-- Valida, aplica todo en un bloque con ROLLBACK ante error y COMMIT al final.
-- Devuelve el estado de revisión resultante ('en_revision' | 'revisado').
CREATE OR REPLACE PROCEDURE sp_calificar_abierta(
    p_reex_id         bigint,
    p_docente_id      bigint,
    p_calificaciones  jsonb,
    INOUT o_estado_revision text DEFAULT NULL
)
LANGUAGE plpgsql AS $$
DECLARE
    v_inte_id bigint;
    v_estado  varchar(12);
    c         jsonb;
    v_rein    bigint;
    v_punt    double precision;
    v_max     double precision;
    v_msg     text;
    v_state   text;
BEGIN
    SELECT i.inte_id, i.inte_estado INTO v_inte_id, v_estado
    FROM resultado_examen r JOIN intento i ON i.inte_id = r.reex_inte_id
    WHERE r.reex_id = p_reex_id FOR UPDATE OF r;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Resultado no encontrado.' USING ERRCODE = 'P0002';
    END IF;
    IF v_estado = 'en_progreso' THEN
        RAISE EXCEPTION 'El intento sigue en progreso.' USING ERRCODE = 'P0001';
    END IF;
    IF jsonb_typeof(p_calificaciones) IS DISTINCT FROM 'array'
       OR jsonb_array_length(p_calificaciones) = 0 THEN
        RAISE EXCEPTION 'Debes enviar al menos una calificación.' USING ERRCODE = 'P0001';
    END IF;

    BEGIN
        FOR c IN SELECT * FROM jsonb_array_elements(p_calificaciones) LOOP
            v_rein := (c ->> 'respuesta')::bigint;
            v_punt := (c ->> 'puntaje')::double precision;

            SELECT ep.expr_puntaje INTO v_max
            FROM respuesta_intento r
            JOIN pregunta p         ON p.preg_id = r.rein_preg_id AND p.preg_tipo = 'abierta'
            JOIN intento i          ON i.inte_id = r.rein_inte_id
            JOIN asignacion_examen a ON a.asex_id = i.inte_asex_id
            JOIN examen_pregunta ep ON ep.expr_exam_id = a.asex_exam_id AND ep.expr_preg_id = r.rein_preg_id
            WHERE r.rein_id = v_rein AND r.rein_inte_id = v_inte_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'La respuesta % no es una pregunta abierta de este intento.', v_rein
                      USING ERRCODE = 'P0001';
            END IF;
            IF v_punt < 0 OR v_punt > v_max THEN
                RAISE EXCEPTION 'El puntaje de la respuesta % debe estar entre 0 y %.', v_rein, v_max
                      USING ERRCODE = 'P0001';
            END IF;

            UPDATE respuesta_intento
               SET rein_puntaje_obtenido = v_punt,
                   rein_es_correcta      = (v_punt >= v_max)
             WHERE rein_id = v_rein;
        END LOOP;

        PERFORM fn_recalcular_resultado(v_inte_id, p_docente_id);

        INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_detalle)
        VALUES (p_docente_id, 'calificar', 'Resultado', p_reex_id::text,
                jsonb_build_object('calificaciones', p_calificaciones));
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT, v_state = RETURNED_SQLSTATE;
        ROLLBACK;
        RAISE EXCEPTION '%', v_msg USING ERRCODE = v_state;
    END;
    COMMIT;

    SELECT reex_estado_revision INTO o_estado_revision
    FROM resultado_examen WHERE reex_id = p_reex_id;
END $$;

-- Tarea programada (pg_cron, cada minuto): cierra intentos abandonados.
-- Hace COMMIT por cada intento: si uno falla, se deshace solo ese y se sigue.
CREATE OR REPLACE PROCEDURE sp_expirar_intentos_vencidos(INOUT o_cerrados integer DEFAULT 0)
LANGUAGE plpgsql AS $$
DECLARE
    v_ids bigint[];
    v_id  bigint;
    v_ok  boolean;
BEGIN
    o_cerrados := 0;
    v_ids := ARRAY(SELECT inte_id FROM intento
                   WHERE inte_estado = 'en_progreso'
                     AND inte_fecha_limite < now() - interval '5 seconds'
                   ORDER BY inte_id);
    FOREACH v_id IN ARRAY v_ids LOOP
        BEGIN
            PERFORM fn_cerrar_intento(v_id, 'expirado');
            v_ok := true;
        EXCEPTION WHEN OTHERS THEN
            v_ok := false;
            RAISE WARNING 'No se pudo expirar el intento %: %', v_id, SQLERRM;
        END;
        COMMIT;
        IF v_ok THEN o_cerrados := o_cerrados + 1; END IF;
    END LOOP;
END $$;

-- Tarea programada (pg_cron, cada 5 minutos): cierra exámenes publicados vencidos
-- (60 s de margen para que primero expiren los intentos abiertos).
CREATE OR REPLACE PROCEDURE sp_cerrar_examenes_vencidos(INOUT o_cerrados integer DEFAULT 0)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE examen SET exam_estado = 'cerrado'
    WHERE exam_estado = 'publicado' AND exam_fecha_fin < now() - interval '60 seconds';
    GET DIAGNOSTICS o_cerrados = ROW_COUNT;
    COMMIT;
END $$;
