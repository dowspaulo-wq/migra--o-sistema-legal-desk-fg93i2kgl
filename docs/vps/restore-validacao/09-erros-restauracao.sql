-- Execute only in the isolated restored database, never in production.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '30s';
SELECT 'auth.users PK' AS check_name, count(*) AS found
FROM pg_constraint WHERE conrelid=to_regclass('auth.users') AND contype='p';
SELECT 'auth.users inbound FK' AS check_name, count(*) AS found
FROM pg_constraint WHERE confrelid=to_regclass('auth.users') AND contype='f';
SELECT 'storage schema' AS check_name, count(*) AS found FROM pg_namespace WHERE nspname='storage';
SELECT 'storage relations' AS check_name, count(*) AS found FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='storage';
SELECT 'pg_net extension' AS check_name, count(*) AS found FROM pg_extension WHERE extname='pg_net';
SELECT 'net schema' AS check_name, count(*) AS found FROM pg_namespace WHERE nspname='net';
SELECT 'graphql signature' AS check_name, CASE WHEN to_regprocedure('graphql_public.graphql(text,text,jsonb,jsonb)') IS NULL THEN 0 ELSE 1 END AS found;
SELECT expected AS check_name, count(r.oid) AS found
FROM (VALUES ('supabase_functions_admin'),('supabase_realtime_admin')) AS e(expected)
LEFT JOIN pg_roles r ON r.rolname=e.expected GROUP BY expected ORDER BY expected;
ROLLBACK;
