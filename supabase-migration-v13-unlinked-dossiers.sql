-- GeoMan v13 — Rattachement sûr des dossiers non liés (client_id IS NULL)
--
-- À exécuter dans Supabase SQL Editor AVANT de fusionner la PR de l'étape 7.
--   • 100 % additif et rétrocompatible avec l'application étape 6 actuellement en ligne.
--   • Ne modifie aucune table, n'ajoute aucune colonne et ne supprime aucune donnée.
--   • Ré-exécutable sans erreur (idempotent) et exécuté dans une transaction unique.
--   • Respecte strictement les rôles : les fonctions de détection et de rattachement
--     sont réservées aux comptes Admin ; Lecture seule reçoit toujours 0.
--
-- Annulation : exécuter supabase-rollback-v13-unlinked-dossiers.sql
--              (retire uniquement les 2 fonctions ajoutées et rétablit get_clients_stats v12,
--               sans annuler aucun rattachement déjà effectué).

BEGIN;

-- ═══ 1. Compteurs globaux : ajoute unlinked_dossiers_count (Admin uniquement) ═══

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
  v_unlinked_dossiers  INTEGER := 0;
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

    SELECT COUNT(*)::INTEGER
    INTO v_unlinked_dossiers
    FROM public.dossiers
    WHERE COALESCE(in_trash, false) = false
      AND client_id IS NULL;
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
    'trash_total_count',         v_trash_clients + v_trash_dossiers,
    'unlinked_dossiers_count',   v_unlinked_dossiers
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
    'trash_total_count', v_trash_clients + v_trash_dossiers,
    'unlinked_dossiers_count', v_unlinked_dossiers
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.get_clients_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_clients_stats() TO authenticated;

-- ═══ 2. Liste des dossiers actifs non rattachés avec suggestions de clients (Admin uniquement) ═══

CREATE OR REPLACE FUNCTION public.list_unlinked_dossiers()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_items JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  WITH unlinked AS (
    SELECT
      d.id,
      d.nom,
      d.endroit,
      d.etat,
      COALESCE(d.archived, false) AS archived,
      d.statut_paiement,
      d.date_depot,
      d.observations,
      public.is_dossier_locked(d.etat, d.archived, d.statut_paiement, d.verrou_leve) AS is_locked,
      d.created_at,
      public.geoman_norm(d.nom) AS nom_norm
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NULL
    ORDER BY d.created_at DESC, d.id ASC
    LIMIT 50
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',              u.id,
        'nom',             u.nom,
        'endroit',         u.endroit,
        'etat',            u.etat,
        'archived',        u.archived,
        'statut_paiement', u.statut_paiement,
        'date_depot',      u.date_depot,
        'observations',    u.observations,
        'is_locked',       u.is_locked,
        'created_at',      u.created_at,
        'suggestions',     COALESCE(
          (
            SELECT jsonb_agg(
              jsonb_build_object(
                'id',          s.id,
                'nom',         s.nom,
                'numero',      s.numero,
                'boite',       s.boite,
                'code',        s.code,
                'adresse',     s.adresse,
                'exact_match', s.exact_match
              )
              ORDER BY s.exact_match DESC, s.nom_norm ASC, s.numero ASC NULLS LAST
            )
            FROM (
              SELECT
                c.id,
                c.nom,
                c.numero,
                c.boite,
                c.code,
                c.adresse,
                public.geoman_norm(c.nom) AS nom_norm,
                (u.nom_norm <> '' AND public.geoman_norm(c.nom) = u.nom_norm) AS exact_match
              FROM public.clients c
              WHERE COALESCE(c.in_trash, false) = false
                AND u.nom_norm <> ''
                AND (
                  public.geoman_norm(c.nom) = u.nom_norm
                  OR EXISTS (
                    SELECT 1
                    FROM unnest(regexp_split_to_array(u.nom_norm, '\s+')) AS tok
                    WHERE length(tok) > 2
                      AND public.geoman_norm(c.nom) LIKE '%' || public.geoman_escape_like(tok) || '%' ESCAPE '\'
                  )
                )
              ORDER BY
                (public.geoman_norm(c.nom) = u.nom_norm) DESC,
                public.geoman_norm(c.nom) ASC,
                c.numero ASC NULLS LAST
              LIMIT 5
            ) s
          ),
          '[]'::jsonb
        )
      )
      ORDER BY u.created_at DESC, u.id ASC
    ),
    '[]'::jsonb
  )
  INTO v_items
  FROM unlinked u;

  RETURN v_items;
END;
$$;

REVOKE ALL ON FUNCTION public.list_unlinked_dossiers() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_unlinked_dossiers() TO authenticated;

-- ═══ 3. Rattacher un dossier non lié à un client actif (Admin uniquement, audité) ═══

CREATE OR REPLACE FUNCTION public.link_dossier_to_client(
  p_dossier_id TEXT,
  p_client_id  UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dossier     public.dossiers%ROWTYPE;
  v_client      public.clients%ROWTYPE;
  v_is_locked   BOOLEAN;
  v_label       TEXT;
  v_actor_id    UUID := auth.uid();
  v_actor_email TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
  v_changes     JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  IF p_client_id IS NULL THEN
    RAISE EXCEPTION 'Client introuvable.' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_dossier
  FROM public.dossiers
  WHERE id = p_dossier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_dossier.in_trash, false) = true THEN
    RAISE EXCEPTION 'GEOMAN_IN_TRASH_READONLY: Restaurez ce dossier depuis la corbeille avant de le rattacher.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_dossier.client_id IS NOT NULL THEN
    IF v_dossier.client_id = p_client_id THEN
      SELECT * INTO v_client FROM public.clients WHERE id = p_client_id;
      RETURN jsonb_build_object(
        'dossier_id', v_dossier.id,
        'client_id',  p_client_id,
        'client_nom', COALESCE(v_client.nom, v_dossier.nom)
      );
    END IF;
    RAISE EXCEPTION 'GEOMAN_DOSSIER_ALREADY_LINKED: Ce dossier est déjà rattaché à un client.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_client
  FROM public.clients
  WHERE id = p_client_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Client introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_client.in_trash, false) = true THEN
    RAISE EXCEPTION 'GEOMAN_IN_TRASH_READONLY: Restaurez ce client depuis la corbeille avant d''y rattacher un dossier.'
      USING ERRCODE = 'P0001';
  END IF;

  v_is_locked := public.is_dossier_locked(
    v_dossier.etat, v_dossier.archived, v_dossier.statut_paiement, v_dossier.verrou_leve
  );

  -- Autorise le rattachement d'un dossier même verrouillé sans modifier son statut, son paiement ni son verrou
  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.dossiers
  SET client_id = v_client.id,
      nom       = CASE WHEN v_is_locked THEN nom ELSE v_client.nom END
  WHERE id = p_dossier_id;

  v_label := v_dossier.id || ' · ' || v_client.nom;
  v_changes := jsonb_build_array(
    jsonb_build_object(
      'field',  'client_rattache',
      'before', NULLIF(trim(coalesce(v_dossier.nom, '')), ''),
      'after',  v_client.nom
    )
  );

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'dossier', v_dossier.id, v_client.id, v_label, 'update', v_changes, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object(
    'dossier_id', v_dossier.id,
    'client_id',  v_client.id,
    'client_nom', v_client.nom
  );
END;
$$;

REVOKE ALL ON FUNCTION public.link_dossier_to_client(TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.link_dossier_to_client(TEXT, UUID) TO authenticated;

COMMIT;

-- Vérification rapide après exécution
SELECT
  'v13 done' AS status,
  (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false) AS dossiers_actifs,
  (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false AND client_id IS NOT NULL) AS dossiers_lies,
  (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false AND client_id IS NULL) AS dossiers_non_lies;
