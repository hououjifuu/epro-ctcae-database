-- =============================================================================
-- 09_verify_installation.sql
-- ePRO-CTCAE Platform — installation smoke test
-- Run after 01 -> 08. This file does not modify clinical data.
-- =============================================================================

SET search_path TO epro_ctcae, public;

\echo '--- ePRO-CTCAE installation verification ---'

SELECT current_database() AS database_name,
       current_schema() AS active_schema;

SELECT count(*) AS table_count
FROM information_schema.tables
WHERE table_schema = 'epro_ctcae'
  AND table_type = 'BASE TABLE';

SELECT count(*) AS view_count
FROM information_schema.views
WHERE table_schema = 'epro_ctcae';

SELECT count(*) AS enum_type_count
FROM pg_type t
JOIN pg_namespace n ON n.oid = t.typnamespace
WHERE n.nspname = 'epro_ctcae'
  AND t.typtype = 'e';

SELECT count(*) AS seeded_protocols FROM followup_protocol;
SELECT count(*) AS seeded_rules FROM rule_definition;
SELECT count(*) AS registered_ai_models FROM ai_model;

\echo 'Expected structural counts: 34 tables, 6 views, 17 enum types.'
\echo 'If the script reaches this line without ERROR, the schema loaded successfully.'
