-- =====================================================================
-- BLOQUE 3: Triggers (auditoría, historiales, notificaciones y reglas de negocio)
-- Requiere 01_esquema.sql y 02_funciones_procedimientos.sql.
--
-- Contexto de la aplicación (lo fija el backend al abrir cada transacción):
--   SELECT set_config('app.usuario',    'correo@dominio', true);  -- quién actúa
--   SELECT set_config('app.usuario_id', '15',             true);  -- su usua_id
--   SELECT set_config('app.ip',         '10.0.0.5',       true);  -- IP del cliente
-- Si no se fija, usuario_operacion = usuario de conexión y los demás quedan NULL.
-- =====================================================================
SET client_min_messages = warning;
SET search_path TO examenes_app;

-- ---------------------------------------------------------------------
-- 1. CONTEXTO DE LA APLICACIÓN
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION fn_app_usuario() RETURNS text
LANGUAGE sql STABLE AS $$
    SELECT COALESCE(NULLIF(current_setting('app.usuario', true), ''), current_user::text)
$$;

CREATE OR REPLACE FUNCTION fn_app_usuario_id() RETURNS bigint
LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN s ~ '^[0-9]+$' THEN s::bigint END
    FROM (SELECT current_setting('app.usuario_id', true) AS s) t
$$;

CREATE OR REPLACE FUNCTION fn_app_ip() RETURNS inet
LANGUAGE plpgsql STABLE AS $$
BEGIN
    RETURN NULLIF(current_setting('app.ip', true), '')::inet;
EXCEPTION WHEN OTHERS THEN
    RETURN NULL;
END $$;

-- ---------------------------------------------------------------------
-- 2. AUDITORÍA aud_<tabla> (20 tablas)
--    sp_instalar_auditoria genera, para cada tabla, una función de trigger
--    con la lista explícita de columnas (rápida) y el trigger AFTER I/U/D.
--      I = fila nueva, U = fila después del cambio, D = fila eliminada.
--    p_enmascarar: columnas cuyo valor no se guarda ('***').
--    p_ignorar:    si solo cambian estas columnas, no se audita el UPDATE.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE sp_instalar_auditoria(
    p_tabla text, p_enmascarar text[] DEFAULT '{}', p_ignorar text[] DEFAULT '{}')
LANGUAGE plpgsql AS $$
DECLARE
    v_cols  text[];
    v_lista text; v_new text; v_old text;
    v_fn    text := 'tg_aud_' || p_tabla;
BEGIN
    SELECT array_agg(a.attname::text ORDER BY a.attnum) INTO v_cols
    FROM pg_attribute a
    WHERE a.attrelid = format('examenes_app.%I', p_tabla)::regclass
      AND a.attnum > 0 AND NOT a.attisdropped;

    SELECT string_agg(quote_ident(c), ', ' ORDER BY ord),
           string_agg(CASE WHEN c = ANY (p_enmascarar) THEN quote_literal('***')
                           ELSE 'NEW.' || quote_ident(c) END, ', ' ORDER BY ord),
           string_agg(CASE WHEN c = ANY (p_enmascarar) THEN quote_literal('***')
                           ELSE 'OLD.' || quote_ident(c) END, ', ' ORDER BY ord)
      INTO v_lista, v_new, v_old
    FROM unnest(v_cols) WITH ORDINALITY AS t(c, ord);

    EXECUTE format($f$
        CREATE OR REPLACE FUNCTION examenes_app.%I() RETURNS trigger
        LANGUAGE plpgsql AS $b$
        BEGIN
            IF TG_OP = 'UPDATE'
               AND (to_jsonb(OLD) - %L::text[]) = (to_jsonb(NEW) - %L::text[]) THEN
                RETURN NEW;
            END IF;
            IF TG_OP = 'DELETE' THEN
                INSERT INTO examenes_app.%I (%s, fecha_operacion, usuario_operacion, operacion)
                VALUES (%s, now(), examenes_app.fn_app_usuario(), 'D');
                RETURN OLD;
            END IF;
            INSERT INTO examenes_app.%I (%s, fecha_operacion, usuario_operacion, operacion)
            VALUES (%s, now(), examenes_app.fn_app_usuario(), left(TG_OP, 1));
            RETURN NEW;
        END $b$
        $f$,
        v_fn, p_ignorar, p_ignorar,
        'aud_' || p_tabla, v_lista, v_old,
        'aud_' || p_tabla, v_lista, v_new);

    EXECUTE format('DROP TRIGGER IF EXISTS trg_auditoria ON examenes_app.%I', p_tabla);
    EXECUTE format('CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON examenes_app.%I
                    FOR EACH ROW EXECUTE FUNCTION examenes_app.%I()', p_tabla, v_fn);
END $$;

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY[
        'archivo_adjunto','asignacion_examen','banco_pregunta','evento_intento','examen',
        'examen_pregunta','intento','materia','notificacion','opcion_respuesta','permiso',
        'pregunta','respuesta_intento','respuesta_opcion','resultado_examen','rol',
        'rol_permiso','usuario_rol']
    LOOP
        CALL sp_instalar_auditoria(t);
    END LOOP;
    -- Nunca se guardan hashes: contraseña y token quedan enmascarados
    CALL sp_instalar_auditoria('usuario',       ARRAY['usua_password'],   ARRAY['usua_last_login']);
    CALL sp_instalar_auditoria('refresh_token', ARRAY['reto_token_hash']);
END $$;

-- Las tablas aud_* son de solo inserción: nadie puede modificarlas ni borrarlas
CREATE OR REPLACE FUNCTION tg_aud_inmutable() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'Las tablas de auditoría son de solo inserción.' USING ERRCODE = 'P0001';
END $$;

DO $$
DECLARE t text;
BEGIN
    FOR t IN SELECT table_name FROM information_schema.tables
             WHERE table_schema = 'examenes_app' AND table_name LIKE 'aud\_%'
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_aud_inmutable ON examenes_app.%I', t);
        EXECUTE format('CREATE TRIGGER trg_aud_inmutable BEFORE UPDATE OR DELETE ON examenes_app.%I
                        FOR EACH ROW EXECUTE FUNCTION examenes_app.tg_aud_inmutable()', t);
    END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 3. REGISTRO DE CAMBIOS: auditoria + historial_cambio  (8 entidades)
--    Argumentos: entidad, columna PK, columnas excluidas (csv), columna de contraseña.
--    Equivale a las señales de Django que se retiran (audit/signals.py).
--    Los nombres de campo se guardan sin prefijo ('exam_titulo' -> 'titulo').
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_registro_cambios() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_entidad text   := TG_ARGV[0];
    v_excl    text[] := string_to_array(COALESCE(TG_ARGV[2], ''), ',');
    v_pass    text   := NULLIF(TG_ARGV[3], '');
    v_pk      text;
    v_campos  text[];
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_pk := to_jsonb(NEW) ->> TG_ARGV[1];
        INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_ip_address, audi_detalle)
        VALUES (fn_app_usuario_id(), 'crear', v_entidad, v_pk, fn_app_ip(),
                jsonb_build_object('repr', v_entidad || ' #' || v_pk));
    ELSIF TG_OP = 'DELETE' THEN
        v_pk := to_jsonb(OLD) ->> TG_ARGV[1];
        INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_ip_address, audi_detalle)
        VALUES (fn_app_usuario_id(), 'eliminar', v_entidad, v_pk, fn_app_ip(),
                jsonb_build_object('repr', v_entidad || ' #' || v_pk));
    ELSE
        v_pk := to_jsonb(NEW) ->> TG_ARGV[1];
        WITH diff AS (
            SELECT n.key, o.value AS ov, n.value AS nv
            FROM jsonb_each(to_jsonb(NEW)) n JOIN jsonb_each(to_jsonb(OLD)) o ON o.key = n.key
            WHERE n.value IS DISTINCT FROM o.value
        ), ins AS (
            INSERT INTO historial_cambio (hica_entidad, hica_entidad_id, hica_campo,
                                          hica_valor_anterior, hica_valor_nuevo, hica_usua_id)
            SELECT v_entidad, v_pk, regexp_replace(key, '^[a-z]+_', ''),
                   left(ov #>> '{}', 500), left(nv #>> '{}', 500), fn_app_usuario_id()
            FROM diff
            WHERE key <> ALL (v_excl) AND key IS DISTINCT FROM v_pass
            RETURNING hica_campo
        )
        SELECT array_agg(hica_campo) INTO v_campos FROM ins;

        IF v_pass IS NOT NULL AND (to_jsonb(NEW) -> v_pass) IS DISTINCT FROM (to_jsonb(OLD) -> v_pass) THEN
            INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_ip_address)
            VALUES (fn_app_usuario_id(), 'cambiar_password', v_entidad, v_pk, fn_app_ip());   -- nunca el valor
        END IF;
        IF v_campos IS NOT NULL THEN
            INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_ip_address, audi_detalle)
            VALUES (fn_app_usuario_id(), 'editar', v_entidad, v_pk, fn_app_ip(),
                    jsonb_build_object('campos', to_jsonb(v_campos)));
        END IF;
    END IF;
    RETURN NULL;
END $$;

DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT * FROM (VALUES
        ('usuario',          'Usuario',         'usua_id', 'usua_password,usua_last_login', 'usua_password'),
        ('rol',              'Rol',             'rol_id',  '',                              ''),
        ('materia',          'Materia',         'mate_id', '',                              ''),
        ('banco_pregunta',   'BancoPreguntas',  'bapr_id', '',                              ''),
        ('pregunta',         'Pregunta',        'preg_id', '',                              ''),
        ('examen',           'Examen',          'exam_id', 'exam_estado',                   ''),
        ('examen_pregunta',  'ExamenPregunta',  'expr_id', '',                              ''),
        ('resultado_examen', 'ResultadoExamen', 'reex_id', 'reex_estado_revision',          '')
    ) AS v(tabla, entidad, pk, excl, pass)
    LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS trg_registro_cambios ON examenes_app.%I', r.tabla);
        EXECUTE format('CREATE TRIGGER trg_registro_cambios AFTER INSERT OR UPDATE OR DELETE ON examenes_app.%I
                        FOR EACH ROW EXECUTE FUNCTION examenes_app.tg_registro_cambios(%L, %L, %L, %L)',
                       r.tabla, r.entidad, r.pk, r.excl, r.pass);
    END LOOP;
END $$;

-- Permisos de un rol: una fila de auditoría por cada cambio (como m2m_changed en Django)
CREATE OR REPLACE FUNCTION tg_rol_permiso_auditoria() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE r rol_permiso;
BEGIN
    r := CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_ip_address, audi_detalle)
    VALUES (fn_app_usuario_id(), 'editar_permisos', 'Rol', r.rope_rol_id::text, fn_app_ip(),
            jsonb_build_object('operacion', CASE WHEN TG_OP = 'DELETE' THEN 'post_remove' ELSE 'post_add' END,
                               'permisos', jsonb_build_array(r.rope_perm_id)));
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS trg_rol_permiso_auditoria ON rol_permiso;
CREATE TRIGGER trg_rol_permiso_auditoria AFTER INSERT OR DELETE ON rol_permiso
    FOR EACH ROW EXECUTE FUNCTION tg_rol_permiso_auditoria();

-- ---------------------------------------------------------------------
-- 4. HISTORIAL DE ESTADOS (examen, intento, resultado)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION tg_historial_estado() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_old text := to_jsonb(OLD) ->> TG_ARGV[1];
    v_new text := to_jsonb(NEW) ->> TG_ARGV[1];
BEGIN
    IF v_old IS DISTINCT FROM v_new THEN
        INSERT INTO historial_estado (hies_entidad, hies_entidad_id, hies_estado_anterior,
                                      hies_estado_nuevo, hies_usua_id)
        VALUES (TG_ARGV[0], to_jsonb(NEW) ->> TG_ARGV[2], COALESCE(v_old, ''), v_new, fn_app_usuario_id());
    END IF;
    RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS trg_historial_estado ON examen;
CREATE TRIGGER trg_historial_estado AFTER UPDATE ON examen
    FOR EACH ROW EXECUTE FUNCTION tg_historial_estado('Examen', 'exam_estado', 'exam_id');
DROP TRIGGER IF EXISTS trg_historial_estado ON intento;
CREATE TRIGGER trg_historial_estado AFTER UPDATE ON intento
    FOR EACH ROW EXECUTE FUNCTION tg_historial_estado('Intento', 'inte_estado', 'inte_id');
DROP TRIGGER IF EXISTS trg_historial_estado ON resultado_examen;
CREATE TRIGGER trg_historial_estado AFTER UPDATE ON resultado_examen
    FOR EACH ROW EXECUTE FUNCTION tg_historial_estado('ResultadoExamen', 'reex_estado_revision', 'reex_id');

-- ---------------------------------------------------------------------
-- 5. REGLAS DE NEGOCIO: EXÁMENES
-- ---------------------------------------------------------------------
-- 5.1 Transiciones válidas del examen y requisitos para publicar
CREATE OR REPLACE FUNCTION tg_examen_estado() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.exam_estado = OLD.exam_estado THEN
        RETURN NEW;
    END IF;
    IF NOT ((OLD.exam_estado = 'borrador'  AND NEW.exam_estado IN ('publicado', 'archivado'))
         OR (OLD.exam_estado = 'publicado' AND NEW.exam_estado = 'cerrado')
         OR (OLD.exam_estado = 'cerrado'   AND NEW.exam_estado = 'archivado')) THEN
        RAISE EXCEPTION 'No se puede pasar de ''%'' a ''%''.', OLD.exam_estado, NEW.exam_estado
              USING ERRCODE = 'P0001';
    END IF;
    IF NEW.exam_estado = 'publicado' THEN
        IF NOT EXISTS (SELECT 1 FROM examen_pregunta WHERE expr_exam_id = NEW.exam_id) THEN
            RAISE EXCEPTION 'El examen necesita al menos una pregunta.' USING ERRCODE = 'P0001';
        END IF;
        IF NEW.exam_fecha_fin <= now() THEN
            RAISE EXCEPTION 'La fecha de fin del examen ya pasó.' USING ERRCODE = 'P0001';
        END IF;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_examen_estado ON examen;
CREATE TRIGGER trg_examen_estado BEFORE UPDATE ON examen
    FOR EACH ROW EXECUTE FUNCTION tg_examen_estado();

-- 5.2 Al publicar: avisar a los estudiantes que ya estaban asignados
CREATE OR REPLACE FUNCTION tg_examen_notificar_publicacion() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO notificacion (noti_usua_id, noti_tipo, noti_titulo, noti_mensaje, noti_entidad, noti_entidad_id)
    SELECT a.asex_usua_id, 'examen_publicado', 'Examen disponible',
           'El examen «' || NEW.exam_titulo || '» ya está publicado.', 'Examen', NEW.exam_id::text
    FROM asignacion_examen a WHERE a.asex_exam_id = NEW.exam_id;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS trg_examen_notificar ON examen;
CREATE TRIGGER trg_examen_notificar AFTER UPDATE ON examen
    FOR EACH ROW WHEN (OLD.exam_estado <> 'publicado' AND NEW.exam_estado = 'publicado')
    EXECUTE FUNCTION tg_examen_notificar_publicacion();

-- 5.3 Preguntas del examen: solo en borrador; pregunta activa y de la misma materia.
--     Si no se indica orden ni puntaje: orden = último + 1, puntaje = el de la pregunta.
CREATE OR REPLACE FUNCTION tg_examen_pregunta_reglas() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_estado  varchar(10);
    v_materia bigint;
    v_activa  boolean;
    v_mat_preg bigint;
    v_punt    double precision;
BEGIN
    SELECT exam_estado, exam_mate_id INTO v_estado, v_materia
    FROM examen WHERE exam_id = CASE WHEN TG_OP = 'DELETE' THEN OLD.expr_exam_id ELSE NEW.expr_exam_id END;

    IF NOT FOUND THEN                       -- el examen se está eliminando (cascada)
        RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    END IF;
    IF v_estado <> 'borrador' THEN
        RAISE EXCEPTION 'Solo se puede modificar un examen en borrador.' USING ERRCODE = 'P0001';
    END IF;
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;

    SELECT p.preg_activo, b.bapr_mate_id, p.preg_puntaje INTO v_activa, v_mat_preg, v_punt
    FROM pregunta p JOIN banco_pregunta b ON b.bapr_id = p.preg_bapr_id
    WHERE p.preg_id = NEW.expr_preg_id;

    IF TG_OP = 'INSERT' OR NEW.expr_preg_id <> OLD.expr_preg_id THEN
        IF NOT v_activa THEN
            RAISE EXCEPTION 'La pregunta está inactiva.' USING ERRCODE = 'P0001';
        END IF;
        IF v_mat_preg <> v_materia THEN
            RAISE EXCEPTION 'La pregunta pertenece a otra materia.' USING ERRCODE = 'P0001';
        END IF;
    END IF;
    IF NEW.expr_orden IS NULL THEN
        SELECT COALESCE(max(expr_orden), 0) + 1 INTO NEW.expr_orden
        FROM examen_pregunta WHERE expr_exam_id = NEW.expr_exam_id;
    END IF;
    IF NEW.expr_puntaje IS NULL THEN
        NEW.expr_puntaje := v_punt;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_examen_pregunta_reglas ON examen_pregunta;
CREATE TRIGGER trg_examen_pregunta_reglas BEFORE INSERT OR UPDATE OR DELETE ON examen_pregunta
    FOR EACH ROW EXECUTE FUNCTION tg_examen_pregunta_reglas();

-- ---------------------------------------------------------------------
-- 6. ASIGNACIONES
-- ---------------------------------------------------------------------
-- 6.1 Solo exámenes en borrador/publicado y solo estudiantes activos
CREATE OR REPLACE FUNCTION tg_asignacion_validar() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_estado varchar(10);
BEGIN
    SELECT exam_estado INTO v_estado FROM examen WHERE exam_id = NEW.asex_exam_id;
    IF v_estado NOT IN ('borrador', 'publicado') THEN
        RAISE EXCEPTION 'Solo se asigna en exámenes en borrador o publicados.' USING ERRCODE = 'P0001';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM usuario u
        WHERE u.usua_id = NEW.asex_usua_id AND u.usua_activo
          AND (u.usua_rol_id IN (SELECT rol_id FROM rol WHERE rol_nombre = 'Estudiante')
               OR EXISTS (SELECT 1 FROM usuario_rol ur JOIN rol r ON r.rol_id = ur.usro_rol_id
                          WHERE ur.usro_usua_id = u.usua_id AND r.rol_nombre = 'Estudiante'))
    ) THEN
        RAISE EXCEPTION 'El usuario % no es un estudiante activo.', NEW.asex_usua_id
              USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_asignacion_validar ON asignacion_examen;
CREATE TRIGGER trg_asignacion_validar BEFORE INSERT ON asignacion_examen
    FOR EACH ROW EXECUTE FUNCTION tg_asignacion_validar();

-- 6.2 Por sentencia (tabla de transición): una fila 'asignar' por examen con la lista
--     de estudiantes, y notificación si el examen ya está publicado.
CREATE OR REPLACE FUNCTION tg_asignacion_posterior() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO auditoria (audi_usua_id, audi_accion, audi_entidad, audi_entidad_id, audi_ip_address, audi_detalle)
    SELECT fn_app_usuario_id(), 'asignar', 'Examen', asex_exam_id::text, fn_app_ip(),
           jsonb_build_object('estudiantes', jsonb_agg(asex_usua_id ORDER BY asex_usua_id))
    FROM nuevas GROUP BY asex_exam_id;

    INSERT INTO notificacion (noti_usua_id, noti_tipo, noti_titulo, noti_mensaje, noti_entidad, noti_entidad_id)
    SELECT n.asex_usua_id, 'examen_asignado', 'Nuevo examen asignado',
           'Te asignaron el examen «' || e.exam_titulo || '».', 'Examen', e.exam_id::text
    FROM nuevas n JOIN examen e ON e.exam_id = n.asex_exam_id
    WHERE e.exam_estado = 'publicado';
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS trg_asignacion_posterior ON asignacion_examen;
CREATE TRIGGER trg_asignacion_posterior AFTER INSERT ON asignacion_examen
    REFERENCING NEW TABLE AS nuevas
    FOR EACH STATEMENT EXECUTE FUNCTION tg_asignacion_posterior();

-- ---------------------------------------------------------------------
-- 7. INTENTOS, RESPUESTAS Y RESULTADOS
-- ---------------------------------------------------------------------
-- 7.1 Un intento cerrado no se reabre; solo puede anularse
CREATE OR REPLACE FUNCTION tg_intento_transicion() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.inte_estado = OLD.inte_estado THEN
        RETURN NEW;
    END IF;
    IF NOT ((OLD.inte_estado = 'en_progreso' AND NEW.inte_estado IN ('finalizado', 'expirado', 'anulado'))
         OR (OLD.inte_estado IN ('finalizado', 'expirado') AND NEW.inte_estado = 'anulado')) THEN
        RAISE EXCEPTION 'Transición de intento no permitida: % -> %.', OLD.inte_estado, NEW.inte_estado
              USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_intento_transicion ON intento;
CREATE TRIGGER trg_intento_transicion BEFORE UPDATE ON intento
    FOR EACH ROW EXECUTE FUNCTION tg_intento_transicion();

-- 7.2 La asignación siempre refleja sus intentos (también ante cambios manuales)
CREATE OR REPLACE FUNCTION tg_intento_asignacion() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM fn_actualizar_asignacion(NEW.inte_asex_id);
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS trg_intento_asignacion ON intento;
CREATE TRIGGER trg_intento_asignacion AFTER INSERT OR UPDATE OF inte_estado ON intento
    FOR EACH ROW EXECUTE FUNCTION tg_intento_asignacion();

-- 7.3 Respuestas: el contenido solo cambia con el intento en progreso y a tiempo.
--     (Las filas en blanco y los puntajes que escribe la calificación sí se permiten.)
CREATE OR REPLACE FUNCTION tg_respuesta_intento_reglas() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_int       intento%ROWTYPE;
    v_contenido boolean;
BEGIN
    SELECT * INTO v_int FROM intento WHERE inte_id = NEW.rein_inte_id;
    v_contenido := CASE WHEN TG_OP = 'INSERT' THEN btrim(NEW.rein_texto_respuesta) <> ''
                        ELSE NEW.rein_texto_respuesta IS DISTINCT FROM OLD.rein_texto_respuesta END;

    IF v_int.inte_estado = 'en_progreso' THEN
        IF now() > v_int.inte_fecha_limite + interval '5 seconds' THEN
            RAISE EXCEPTION 'El tiempo del intento terminó.' USING ERRCODE = 'P0001';
        END IF;
    ELSIF v_contenido THEN
        RAISE EXCEPTION 'El intento ya no está en progreso.' USING ERRCODE = 'P0001';
    END IF;

    IF TG_OP = 'INSERT' AND NOT EXISTS (
        SELECT 1 FROM asignacion_examen a JOIN examen_pregunta ep ON ep.expr_exam_id = a.asex_exam_id
        WHERE a.asex_id = v_int.inte_asex_id AND ep.expr_preg_id = NEW.rein_preg_id) THEN
        RAISE EXCEPTION 'La pregunta no pertenece a este examen.' USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_respuesta_intento_reglas ON respuesta_intento;
CREATE TRIGGER trg_respuesta_intento_reglas BEFORE INSERT OR UPDATE ON respuesta_intento
    FOR EACH ROW EXECUTE FUNCTION tg_respuesta_intento_reglas();

-- 7.4 Opciones marcadas: intento en progreso y opción perteneciente a la pregunta
CREATE OR REPLACE FUNCTION tg_respuesta_opcion_reglas() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
    v_rein_id bigint := CASE WHEN TG_OP = 'DELETE' THEN OLD.reop_rein_id ELSE NEW.reop_rein_id END;
    v_inte_id bigint; v_preg_id bigint; v_estado varchar(12); v_limite timestamptz;
BEGIN
    SELECT r.rein_inte_id, r.rein_preg_id, i.inte_estado, i.inte_fecha_limite
      INTO v_inte_id, v_preg_id, v_estado, v_limite
    FROM respuesta_intento r JOIN intento i ON i.inte_id = r.rein_inte_id
    WHERE r.rein_id = v_rein_id;

    IF NOT FOUND THEN                       -- se está eliminando la respuesta o el intento (cascada)
        RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
    END IF;
    IF v_estado <> 'en_progreso' THEN
        RAISE EXCEPTION 'El intento ya no está en progreso.' USING ERRCODE = 'P0001';
    END IF;
    IF now() > v_limite + interval '5 seconds' THEN
        RAISE EXCEPTION 'El tiempo del intento terminó.' USING ERRCODE = 'P0001';
    END IF;
    IF TG_OP = 'INSERT' AND NOT EXISTS (
        SELECT 1 FROM opcion_respuesta WHERE opre_id = NEW.reop_opre_id AND opre_preg_id = v_preg_id) THEN
        RAISE EXCEPTION 'La opción no pertenece a la pregunta.' USING ERRCODE = 'P0001';
    END IF;
    RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS trg_respuesta_opcion_reglas ON respuesta_opcion;
CREATE TRIGGER trg_respuesta_opcion_reglas BEFORE INSERT OR DELETE ON respuesta_opcion
    FOR EACH ROW EXECUTE FUNCTION tg_respuesta_opcion_reglas();

-- 7.5 Eventos anti-trampa: solo en progreso y tope de 200 por intento (el excedente se ignora)
CREATE OR REPLACE FUNCTION tg_evento_reglas() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE v_estado varchar(12);
BEGIN
    SELECT inte_estado INTO v_estado FROM intento WHERE inte_id = NEW.evin_inte_id;
    IF v_estado IS DISTINCT FROM 'en_progreso' THEN
        RAISE EXCEPTION 'El intento ya no está en progreso.' USING ERRCODE = 'P0001';
    END IF;
    IF (SELECT count(*) FROM evento_intento WHERE evin_inte_id = NEW.evin_inte_id) >= 200 THEN
        RETURN NULL;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_evento_reglas ON evento_intento;
CREATE TRIGGER trg_evento_reglas BEFORE INSERT ON evento_intento
    FOR EACH ROW EXECUTE FUNCTION tg_evento_reglas();

-- 7.6 Resultado revisado -> notificación al estudiante (sin incluir la nota)
CREATE OR REPLACE FUNCTION tg_resultado_notificar() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO notificacion (noti_usua_id, noti_tipo, noti_titulo, noti_mensaje, noti_entidad, noti_entidad_id)
    SELECT a.asex_usua_id, 'resultado_revisado', 'Resultado disponible',
           'Tu resultado del examen «' || e.exam_titulo || '» ya fue revisado.', 'Resultado', NEW.reex_id::text
    FROM intento i
    JOIN asignacion_examen a ON a.asex_id = i.inte_asex_id
    JOIN examen e            ON e.exam_id = a.asex_exam_id
    WHERE i.inte_id = NEW.reex_inte_id;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS trg_resultado_notificar_ins ON resultado_examen;
CREATE TRIGGER trg_resultado_notificar_ins AFTER INSERT ON resultado_examen
    FOR EACH ROW WHEN (NEW.reex_estado_revision = 'revisado')
    EXECUTE FUNCTION tg_resultado_notificar();
DROP TRIGGER IF EXISTS trg_resultado_notificar_upd ON resultado_examen;
CREATE TRIGGER trg_resultado_notificar_upd AFTER UPDATE OF reex_estado_revision ON resultado_examen
    FOR EACH ROW WHEN (OLD.reex_estado_revision <> 'revisado' AND NEW.reex_estado_revision = 'revisado')
    EXECUTE FUNCTION tg_resultado_notificar();
