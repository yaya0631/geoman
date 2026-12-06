-- GeoMan — Script d'annulation (Rollback) non destructif pour v13
--
-- Retire les 2 fonctions ajoutées par v13 et rétablit get_clients_stats() de v12.
-- Ne supprime aucune donnée et conserve tous les rattachements dossiers.client_id déjà effectués.
--
-- Pour revenir à l'étape 6 :
--   1. Annuler (Revert) la PR de l'étape 7 sur GitHub.
--   2. (Facultatif) Exécuter ce script dans Supabase SQL Editor.

BEGIN;

DROP FUNCTION IF EXISTS public.list_unlinked_dossiers();
DROP FUNCTION IF EXISTS public.link_dossier_to_client(TEXT, UUID);

CREATE OR REPLACE FUNCTION public.get_clients_stats()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin           BOOLEAN;
  v_today              DATE;
  v_cutoff1m           DATE;
  v_cutoff3m           DATE;
  v_trash_clients      INTEGER := 0;
  v_trash_dossiers     INTEGER := 0;
  v_result             JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin := public.is_admin();
  v_today    := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
  v_cutoff1m := (v_today - INTERVAL '1 month')::DATE;
  v_cutoff3m := (v_today - INTERVAL '3 months')::DATE;

  IF v_is_admin THEN
    SELECT COUNT(*)::INTEGER
    INTO v_trash_clients
    FROM public.clients
    WHERE COALESCE(in_trash, false) = true;

    SELECT COUNT(*)::INTEGER
    INTO v_trash_dossiers
    FROM public.dossiers
    WHERE COALESCE(in_trash, false) = true
      AND COALESCE(trashed_with_client, false) = false;
  END IF;

  WITH active_clients AS (
    SELECT c.*
    FROM public.clients c
    WHERE COALESCE(c.in_trash, false) = false
  ),
  linked_dossiers AS (
    SELECT
      d.client_id,
      d.id,
      d.etat,
      d.archived,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    JOIN active_clients ac ON ac.id = d.client_id
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NOT NULL
    UNION ALL
    SELECT
      ac.id AS client_id,
      d.id,
      d.etat,
      d.archived,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    JOIN active_clients ac
      ON public.geoman_norm(d.nom) = public.geoman_norm(ac.nom)
     AND public.geoman_norm(d.nom) <> ''
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NULL
  ),
  client_agg AS (
    SELECT
      client_id,
      CASE
        WHEN bool_or(NOT (COALESCE(archived, false) OR etat = 'Termine') AND COALESCE(etat, '') <> 'En attente') THEN 'actif'
        WHEN bool_or(NOT (COALESCE(archived, false) OR etat = 'Termine') AND etat = 'En attente') THEN 'instance'
        WHEN COUNT(*) > 0 THEN 'archive'
        ELSE NULL
      END AS statut,
      COUNT(*) FILTER (
        WHERE v_is_admin
          AND statut_paiement = 'non_paye'
          AND NOT (COALESCE(archived, false) OR etat = 'Termine')
          AND eff_depot <= v_cutoff1m
      ) AS impayes_1m,
      COUNT(*) FILTER (
        WHERE v_is_admin
          AND statut_paiement = 'non_paye'
          AND NOT (COALESCE(archived, false) OR etat = 'Termine')
          AND eff_depot <= v_cutoff3m
      ) AS impayes_3m
    FROM linked_dossiers
    GROUP BY client_id
  )
  SELECT jsonb_build_object(
    'total_clients',             COUNT(*),
    'total_dossiers',            (
      SELECT COUNT(*)
      FROM public.dossiers d
      WHERE COALESCE(d.in_trash, false) = false
        AND (
          d.client_id IS NULL
          OR EXISTS (
            SELECT 1 FROM public.clients c
            WHERE c.id = d.client_id AND COALESCE(c.in_trash, false) = false
          )
        )
    ),
    'count_actif',               COUNT(*) FILTER (WHERE ca.statut = 'actif'),
    'count_instance',            COUNT(*) FILTER (WHERE ca.statut = 'instance'),
    'count_archive',             COUNT(*) FILTER (WHERE ca.statut = 'archive'),
    'count_sortis',              COUNT(*) FILTER (WHERE NOT ac.en_archive),
    'count_en_retard',           0,
    'count_impayes_1m',          CASE WHEN v_is_admin THEN COUNT(*) FILTER (WHERE COALESCE(ca.impayes_1m, 0) > 0) ELSE 0 END,
    'count_impayes_dossiers_1m', CASE WHEN v_is_admin THEN COALESCE(SUM(ca.impayes_1m), 0) ELSE 0 END,
    'count_impayes_3m',          CASE WHEN v_is_admin THEN COUNT(*) FILTER (WHERE COALESCE(ca.impayes_3m, 0) > 0) ELSE 0 END,
    'trash_clients_count',       v_trash_clients,
    'trash_dossiers_count',      v_trash_dossiers,
    'trash_total_count',         v_trash_clients + v_trash_dossiers
  )
  INTO v_result
  FROM active_clients ac
  LEFT JOIN client_agg ca ON ca.client_id = ac.id;

  RETURN COALESCE(v_result, jsonb_build_object(
    'total_clients', 0,
    'total_dossiers', 0,
    'count_actif', 0,
    'count_instance', 0,
    'count_archive', 0,
    'count_sortis', 0,
    'count_en_retard', 0,
    'count_impayes_1m', 0,
    'count_impayes_dossiers_1m', 0,
    'count_impayes_3m', 0,
    'trash_clients_count', v_trash_clients,
    'trash_dossiers_count', v_trash_dossiers,
    'trash_total_count', v_trash_clients + v_trash_dossiers
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.get_clients_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_clients_stats() TO authenticated;

COMMIT;

SELECT 'v13 rollback done' AS status;
