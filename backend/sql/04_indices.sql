-- =====================================================================
-- BLOQUE 4: Índices y optimización de consultas
-- Base de datos II - Proyecto final: Plataforma de exámenes en línea
-- Se crea DESPUÉS de medir el "antes" con EXPLAIN ANALYZE
-- (ver optimizacion/02_consultas_explain.sql). Re-ejecutable.
-- Criterio: índices solo donde una consulta real los necesita. Las FK
-- que ya encabezan una restricción UNIQUE (p. ej. intento por asignación,
-- respuesta por intento) NO se duplican.
-- Después de crearlos conviene correr ANALYZE;
-- =====================================================================
BEGIN;
SET search_path TO examenes_app;

-- Consultas de pantallas y reportes (medidas en Q1-Q9)
CREATE INDEX IF NOT EXISTS idx_asex_usua              ON asignacion_examen (asex_usua_id);                 -- "Mis exámenes"
CREATE INDEX IF NOT EXISTS idx_noti_usua_fecha        ON notificacion (noti_usua_id, noti_fecha_creacion DESC); -- campana y listado
CREATE INDEX IF NOT EXISTS idx_rein_preg              ON respuesta_intento (rein_preg_id);                 -- estadística por pregunta
CREATE INDEX IF NOT EXISTS idx_reop_opre              ON respuesta_opcion (reop_opre_id);                  -- elecciones por opción
CREATE INDEX IF NOT EXISTS idx_audi_entidad_fecha     ON auditoria (audi_entidad, audi_fecha DESC);        -- filtro por entidad + fecha
CREATE INDEX IF NOT EXISTS idx_audi_usua_fecha        ON auditoria (audi_usua_id, audi_fecha DESC);        -- auditoría de un usuario
CREATE INDEX IF NOT EXISTS idx_exam_usua              ON examen (exam_usua_id);                            -- exámenes de un docente
CREATE INDEX IF NOT EXISTS idx_reex_pendientes        ON resultado_examen (reex_inte_id)
    WHERE reex_estado_revision <> 'revisado';                                                             -- cola de revisión (índice parcial)
CREATE INDEX IF NOT EXISTS idx_evin_inte              ON evento_intento (evin_inte_id);                    -- eventos de un intento

-- Llaves foráneas restantes (joins y borrados con ON DELETE)
CREATE INDEX IF NOT EXISTS idx_opre_preg              ON opcion_respuesta (opre_preg_id);                  -- calificación de preguntas
CREATE INDEX IF NOT EXISTS idx_preg_bapr              ON pregunta (preg_bapr_id);
CREATE INDEX IF NOT EXISTS idx_bapr_mate              ON banco_pregunta (bapr_mate_id);
CREATE INDEX IF NOT EXISTS idx_bapr_usua              ON banco_pregunta (bapr_usua_id);
CREATE INDEX IF NOT EXISTS idx_exam_mate              ON examen (exam_mate_id);
CREATE INDEX IF NOT EXISTS idx_expr_preg              ON examen_pregunta (expr_preg_id);
CREATE INDEX IF NOT EXISTS idx_arad_preg              ON archivo_adjunto (arad_preg_id) WHERE arad_preg_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_arad_exam              ON archivo_adjunto (arad_exam_id) WHERE arad_exam_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_arad_subido            ON archivo_adjunto (arad_subido_por_id);
CREATE INDEX IF NOT EXISTS idx_reto_usua              ON refresh_token (reto_usua_id);
CREATE INDEX IF NOT EXISTS idx_usua_rol               ON usuario (usua_rol_id);
CREATE INDEX IF NOT EXISTS idx_usro_rol               ON usuario_rol (usro_rol_id);
CREATE INDEX IF NOT EXISTS idx_rope_perm              ON rol_permiso (rope_perm_id);
CREATE INDEX IF NOT EXISTS idx_reex_revisor           ON resultado_examen (reex_revisado_por_id) WHERE reex_revisado_por_id IS NOT NULL;
COMMIT;
