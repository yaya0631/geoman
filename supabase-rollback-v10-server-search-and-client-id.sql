-- GeoMan — Script d'annulation (Rollback) pour v10
--
-- Supprime uniquement les nouvelles fonctions RPC v10 sans supprimer la colonne
-- dossiers.client_id ni aucune donnée déjà liée.
-- get_clients_readonly() et get_dossiers_readonly() restent intacts : il suffit
-- d'annuler (Revert) la PR de l'étape 4 sur GitHub pour revenir à l'étape 3.

BEGIN;

DROP FUNCTION IF EXISTS public.check_client_form(TEXT, INTEGER, TEXT);
DROP FUNCTION IF EXISTS public.get_next_client_suggestion();
DROP FUNCTION IF EXISTS public.get_admin_suggestions();
DROP FUNCTION IF EXISTS public.get_boxes_summary();
DROP FUNCTION IF EXISTS public.get_client_detail(UUID);
DROP FUNCTION IF EXISTS public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER);
DROP FUNCTION IF EXISTS public.get_clients_stats();

COMMIT;

SELECT 'v10 rollback done' AS status;
