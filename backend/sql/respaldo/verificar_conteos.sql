-- Fotografía de la base para comparar origen vs. restaurada.
-- Se ejecuta sobre ambas y los resultados se comparan con diff.
\pset footer off
\echo '== Objetos del esquema examenes_app =='
SELECT 'tablas' AS objeto, count(*) AS total FROM pg_tables WHERE schemaname = 'examenes_app'
UNION ALL SELECT 'funciones y procedimientos', count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'examenes_app'
UNION ALL SELECT 'triggers', count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'examenes_app' AND NOT t.tgisinternal
UNION ALL SELECT 'indices', count(*) FROM pg_indexes WHERE schemaname = 'examenes_app'
UNION ALL SELECT 'restricciones CHECK', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid = k.connamespace WHERE n.nspname = 'examenes_app' AND k.contype = 'c'
UNION ALL SELECT 'llaves foraneas', count(*) FROM pg_constraint k JOIN pg_namespace n ON n.oid = k.connamespace WHERE n.nspname = 'examenes_app' AND k.contype = 'f'
ORDER BY 1;

\echo '== Filas por tabla =='
SELECT table_name AS tabla,
       (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text::bigint AS filas
FROM information_schema.tables
WHERE table_schema = 'examenes_app' AND table_type = 'BASE TABLE'
ORDER BY table_name;
