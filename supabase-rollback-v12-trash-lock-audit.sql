-- GeoMan — Script d'annulation (Rollback) non destructif pour v12
--
-- Ce que fait ce script :
--   • Retire les triggers et fonctions propres à v12 (corbeille, verrouillage, audit).
--   • Restaure automatiquement les clients et dossiers mis en corbeille sous v12
--     afin qu'ils redeviennent visibles dans l'application étape 5 (v11).
--   • Rétablit exactement les fonctions RPC de v11 / v10 / v9.
--   • NE SUPPRIME aucune colonne, aucune ligne et conserve la table geoman_audit_log.
--
-- Pour revenir à l'étape 5 :
--   1. Annuler (Revert) la PR de l'étape 6 sur GitHub.
--   2. Exécuter ce script dans Supabase SQL Editor.

BEGIN;

-- ═══ 1. Retrait des triggers v12 ═══

DROP TRIGGER IF EXISTS trg_clients_guard  ON public.clients;
DROP TRIGGER IF EXISTS trg_clients_audit  ON public.clients;
DROP TRIGGER IF EXISTS trg_dossiers_guard ON public.dossiers;
DROP TRIGGER IF EXISTS trg_dossiers_audit ON public.dossiers;

-- ═══ 2. Restauration sûre des éléments placés en corbeille sous v12 ═══

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'clients' AND column_name = 'in_trash'
  ) THEN
    UPDATE public.clients
    SET in_trash   = false,
        trashed_at = NULL,
        trashed_by = NULL
    WHERE COALESCE(in_trash, false) = true;
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'dossiers' AND column_name = 'trashed_at'
  ) THEN
    UPDATE public.dossiers
    SET in_trash            = false,
        trashed_at          = NULL,
        trashed_by          = NULL,
        trashed_with_client = false
    WHERE COALESCE(in_trash, false) = true
      AND trashed_at IS NOT NULL;
  END IF;
END $$;

-- ═══ 3. Suppression des fonctions propres à v12 (les données & colonnes restent intactes) ═══

DROP FUNCTION IF EXISTS public.geoman_clients_guard_fn();
DROP FUNCTION IF EXISTS public.geoman_clients_audit_fn();
DROP FUNCTION IF EXISTS public.geoman_dossiers_guard_fn();
DROP FUNCTION IF EXISTS public.geoman_dossiers_audit_fn();
DROP FUNCTION IF EXISTS public.trash_client(UUID);
DROP FUNCTION IF EXISTS public.restore_client(UUID);
DROP FUNCTION IF EXISTS public.trash_dossier(TEXT);
DROP FUNCTION IF EXISTS public.restore_dossier(TEXT);
DROP FUNCTION IF EXISTS public.purge_trashed_client(UUID, BOOLEAN);
DROP FUNCTION IF EXISTS public.purge_trashed_dossier(TEXT, BOOLEAN);
DROP FUNCTION IF EXISTS public.unlock_dossier(TEXT, TEXT);
DROP FUNCTION IF EXISTS public.relock_dossier(TEXT);
DROP FUNCTION IF EXISTS public.list_trash();
DROP FUNCTION IF EXISTS public.get_client_audit_log(UUID, INTEGER);
DROP FUNCTION IF EXISTS public.get_audit_log(TEXT, TEXT, TEXT, INTEGER, INTEGER);
DROP FUNCTION IF EXISTS public.is_dossier_locked(TEXT, BOOLEAN, TEXT, BOOLEAN);
DROP FUNCTION IF EXISTS public.is_dossier_completed_and_paid(TEXT, BOOLEAN, TEXT);

-- ═══ 4. Rétablissement exact des fonctions RPC v9 / v10 / v11 ═══

CREATE OR REPLACE FUNCTION public.get_clients_readonly()
RETURNS TABLE (
  id             UUID,
  nom            TEXT,
  telephone      TEXT,
  adresse        TEXT,
  coordonnees    TEXT,
  code           TEXT,
  numero         INTEGER,
  boite          INTEGER,
  date_archivage DATE,
  en_archive     BOOLEAN,
  created_at     TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    c.id,
    c.nom,
    c.telephone,
    c.adresse,
    c.coordonnees,
    c.code,
    c.numero,
    c.boite,
    c.date_archivage,
    c.en_archive,
    c.created_at
  FROM public.clients c
  WHERE auth.uid() IS NOT NULL
  ORDER BY c.nom;
$$;

REVOKE ALL ON FUNCTION public.get_clients_readonly() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_clients_readonly() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_dossiers_readonly()
RETURNS TABLE (
  id         TEXT,
  nom        TEXT,
  endroit    TEXT,
  etat       TEXT,
  archived   BOOLEAN,
  created_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    d.id,
    d.nom,
    d.endroit,
    d.etat,
    d.archived,
    d.created_at
  FROM public.dossiers d
  WHERE auth.uid() IS NOT NULL
    AND COALESCE(d.in_trash, false) = false;
$$;

REVOKE ALL ON FUNCTION public.get_dossiers_readonly() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dossiers_readonly() TO authenticated;

CREATE OR REPLACE FUNCTION public.move_clients_archive(
  p_client_ids UUID[],
  p_type       TEXT,
  p_pris_par   TEXT DEFAULT NULL,
  p_motif      TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_pris_par      TEXT;
  v_motif         TEXT;
  v_actor         TEXT;
  v_updated_ids   UUID[];
  v_updated_count INTEGER;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  IF p_type NOT IN ('sortie', 'retour') THEN
    RAISE EXCEPTION 'Type de mouvement invalide' USING ERRCODE = '22023';
  END IF;

  IF p_client_ids IS NULL OR cardinality(p_client_ids) = 0 THEN
    RETURN jsonb_build_object('updated_count', 0, 'updated_ids', '[]'::jsonb);
  END IF;

  v_pris_par := CASE WHEN p_type = 'sortie' THEN NULLIF(trim(coalesce(p_pris_par, '')), '') ELSE NULL END;
  v_motif    := NULLIF(trim(coalesce(p_motif, '')), '');
  v_actor    := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');

  WITH moved AS (
    UPDATE public.clients
    SET en_archive = (p_type = 'retour')
    WHERE id = ANY(p_client_ids)
      AND en_archive = (p_type = 'sortie')
    RETURNING id
  ),
  logged AS (
    INSERT INTO public.client_mouvements (client_id, type, pris_par, motif, par)
    SELECT m.id, p_type, v_pris_par, v_motif, v_actor
    FROM moved m
    RETURNING client_id
  )
  SELECT COALESCE(array_agg(client_id), ARRAY[]::UUID[])
  INTO v_updated_ids
  FROM logged;

  v_updated_count := COALESCE(cardinality(v_updated_ids), 0);

  RETURN jsonb_build_object(
    'updated_count', v_updated_count,
    'updated_ids', to_jsonb(v_updated_ids)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.move_clients_archive(UUID[], TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.move_clients_archive(UUID[], TEXT, TEXT, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_clients_stats()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin BOOLEAN;
  v_today    DATE;
  v_cutoff1m DATE;
  v_cutoff3m DATE;
  v_result   JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin := public.is_admin();
  v_today    := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
  v_cutoff1m := (v_today - INTERVAL '1 month')::DATE;
  v_cutoff3m := (v_today - INTERVAL '3 months')::DATE;

  WITH linked_dossiers AS (
    SELECT
      d.client_id,
      d.id,
      d.etat,
      d.archived,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NOT NULL
    UNION ALL
    SELECT
      c.id AS client_id,
      d.id,
      d.etat,
      d.archived,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    JOIN public.clients c
      ON public.geoman_norm(d.nom) = public.geoman_norm(c.nom)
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
    'total_dossiers',            (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false),
    'count_actif',               COUNT(*) FILTER (WHERE ca.statut = 'actif'),
    'count_instance',            COUNT(*) FILTER (WHERE ca.statut = 'instance'),
    'count_archive',             COUNT(*) FILTER (WHERE ca.statut = 'archive'),
    'count_sortis',              COUNT(*) FILTER (WHERE NOT c.en_archive),
    'count_en_retard',           0,
    'count_impayes_1m',          CASE WHEN v_is_admin THEN COUNT(*) FILTER (WHERE COALESCE(ca.impayes_1m, 0) > 0) ELSE 0 END,
    'count_impayes_dossiers_1m', CASE WHEN v_is_admin THEN COALESCE(SUM(ca.impayes_1m), 0) ELSE 0 END,
    'count_impayes_3m',          CASE WHEN v_is_admin THEN COUNT(*) FILTER (WHERE COALESCE(ca.impayes_3m, 0) > 0) ELSE 0 END
  )
  INTO v_result
  FROM public.clients c
  LEFT JOIN client_agg ca ON ca.client_id = c.id;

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
    'count_impayes_3m', 0
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.get_clients_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_clients_stats() TO authenticated;

CREATE OR REPLACE FUNCTION public.search_clients(
  p_query        TEXT    DEFAULT '',
  p_filtre       TEXT    DEFAULT 'tous',
  p_lieu         TEXT    DEFAULT 'tous',
  p_retard_only  BOOLEAN DEFAULT false,
  p_boite_mode   TEXT    DEFAULT 'all',
  p_boite        INTEGER DEFAULT NULL,
  p_tri          TEXT    DEFAULT 'numero',
  p_limit        INTEGER DEFAULT 60,
  p_offset       INTEGER DEFAULT 0,
  p_impayes_only BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin     BOOLEAN;
  v_impayes_only BOOLEAN;
  v_today        DATE;
  v_cutoff1m     DATE;
  v_cutoff3m     DATE;
  v_norm_query   TEXT;
  v_terms        TEXT[];
  v_limit        INTEGER;
  v_offset       INTEGER;
  v_tri          TEXT;
  v_result       JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin     := public.is_admin();
  v_impayes_only := v_is_admin AND COALESCE(p_impayes_only, false);
  v_today        := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
  v_cutoff1m     := (v_today - INTERVAL '1 month')::DATE;
  v_cutoff3m     := (v_today - INTERVAL '3 months')::DATE;
  v_norm_query   := public.geoman_norm(p_query);
  v_terms        := CASE
    WHEN v_norm_query = '' THEN ARRAY[]::TEXT[]
    ELSE regexp_split_to_array(v_norm_query, '\s+')
  END;
  v_limit  := LEAST(GREATEST(COALESCE(p_limit, 60), 1), 200);
  v_offset := GREATEST(COALESCE(p_offset, 0), 0);
  v_tri    := CASE
    WHEN v_impayes_only THEN 'impayes'
    WHEN p_tri IN ('numero', 'boite', 'nom', 'adresse', 'recent') THEN p_tri
    ELSE 'numero'
  END;

  WITH linked_dossiers AS (
    SELECT
      d.client_id,
      d.id,
      d.etat,
      d.archived,
      d.observations,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NOT NULL
    UNION ALL
    SELECT
      c.id AS client_id,
      d.id,
      d.etat,
      d.archived,
      d.observations,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    JOIN public.clients c
      ON public.geoman_norm(d.nom) = public.geoman_norm(c.nom)
     AND public.geoman_norm(d.nom) <> ''
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NULL
  ),
  dossier_agg AS (
    SELECT
      ld.client_id,
      COUNT(*)::INTEGER AS dossiers_count,
      CASE
        WHEN bool_or(NOT (COALESCE(ld.archived, false) OR ld.etat = 'Termine') AND COALESCE(ld.etat, '') <> 'En attente') THEN 'actif'
        WHEN bool_or(NOT (COALESCE(ld.archived, false) OR ld.etat = 'Termine') AND ld.etat = 'En attente') THEN 'instance'
        WHEN COUNT(*) > 0 THEN 'archive'
        ELSE NULL
      END AS statut,
      COUNT(*) FILTER (
        WHERE v_is_admin
          AND ld.statut_paiement = 'non_paye'
          AND NOT (COALESCE(ld.archived, false) OR ld.etat = 'Termine')
          AND ld.eff_depot <= v_cutoff1m
      )::INTEGER AS impayes_1m_count,
      COUNT(*) FILTER (
        WHERE v_is_admin
          AND ld.statut_paiement = 'non_paye'
          AND NOT (COALESCE(ld.archived, false) OR ld.etat = 'Termine')
          AND ld.eff_depot <= v_cutoff3m
      )::INTEGER AS impayes_3m_count,
      MIN(ld.eff_depot) FILTER (
        WHERE v_is_admin
          AND ld.statut_paiement = 'non_paye'
          AND NOT (COALESCE(ld.archived, false) OR ld.etat = 'Termine')
          AND ld.eff_depot <= v_cutoff1m
      ) AS oldest_unpaid_depot,
      CASE
        WHEN cardinality(v_terms) > 0 THEN COALESCE(
          string_agg(
            public.geoman_norm(ld.id) ||
            CASE WHEN v_is_admin THEN ' ' || public.geoman_norm(ld.observations) ELSE '' END,
            ' '
          ),
          ''
        )
        ELSE ''
      END AS dossier_haystack
    FROM linked_dossiers ld
    GROUP BY ld.client_id
  ),
  last_sortie AS (
    SELECT DISTINCT ON (m.client_id)
      m.client_id,
      m.created_at,
      m.pris_par
    FROM public.client_mouvements m
    WHERE v_is_admin AND m.type = 'sortie'
    ORDER BY m.client_id, m.created_at DESC
  ),
  enriched AS (
    SELECT
      c.id,
      c.nom,
      c.telephone,
      c.adresse,
      c.coordonnees,
      CASE WHEN v_is_admin THEN c.observation ELSE NULL END AS observation,
      c.code,
      c.numero,
      c.boite,
      c.date_archivage,
      c.en_archive,
      c.created_at,
      da.statut,
      COALESCE(da.dossiers_count, 0) AS dossiers_count,
      CASE WHEN v_is_admin AND NOT c.en_archive THEN ls.created_at ELSE NULL END AS sorti_le,
      CASE WHEN v_is_admin AND NOT c.en_archive THEN ls.pris_par ELSE NULL END AS sorti_pris_par,
      NULL::INTEGER AS jours_sorti,
      false AS en_retard,
      CASE WHEN v_is_admin THEN COALESCE(da.impayes_1m_count, 0) ELSE 0 END AS impayes_1m_count,
      CASE WHEN v_is_admin THEN COALESCE(da.impayes_3m_count, 0) ELSE 0 END AS impayes_3m_count,
      CASE WHEN v_is_admin THEN da.oldest_unpaid_depot ELSE NULL END AS oldest_unpaid_depot,
      CASE
        WHEN v_is_admin AND da.oldest_unpaid_depot IS NOT NULL
          THEN GREATEST(0, (v_today - da.oldest_unpaid_depot)::INTEGER)
        ELSE NULL
      END AS oldest_unpaid_days,
      public.geoman_norm(c.nom) AS nom_norm,
      public.geoman_norm(c.adresse) AS adresse_norm,
      (NULLIF(trim(coalesce(c.adresse, '')), '') IS NOT NULL) AS has_adresse,
      CASE
        WHEN cardinality(v_terms) > 0 THEN
          public.geoman_norm(c.nom) || ' ' ||
          public.geoman_norm(c.code) || ' ' ||
          coalesce(c.numero::TEXT, '') || ' ' ||
          CASE WHEN COALESCE(c.boite, 0) > 0 THEN 'boite ' || c.boite::TEXT ELSE '' END || ' ' ||
          public.geoman_norm(c.adresse) || ' ' ||
          public.geoman_norm(c.telephone) ||
          CASE WHEN v_is_admin THEN ' ' || public.geoman_norm(c.observation) ELSE '' END ||
          CASE WHEN v_is_admin AND NOT c.en_archive THEN ' ' || public.geoman_norm(ls.pris_par) ELSE '' END
        ELSE ''
      END AS client_haystack,
      COALESCE(da.dossier_haystack, '') AS dossier_haystack
    FROM public.clients c
    LEFT JOIN dossier_agg da ON da.client_id = c.id
    LEFT JOIN last_sortie ls ON ls.client_id = c.id
  ),
  filtered AS (
    SELECT e.*
    FROM enriched e
    WHERE (p_filtre = 'tous' OR e.statut = p_filtre)
      AND (
        p_lieu = 'tous'
        OR (p_lieu = 'in' AND e.en_archive)
        OR (p_lieu = 'out' AND NOT e.en_archive)
      )
      AND (NOT v_impayes_only OR e.impayes_1m_count > 0)
      AND (
        p_boite_mode = 'all'
        OR (p_boite_mode = 'none' AND COALESCE(e.boite, 0) = 0)
        OR (p_boite_mode = 'box' AND p_boite IS NOT NULL AND e.boite = p_boite)
      )
      AND (
        cardinality(v_terms) = 0
        OR NOT EXISTS (
          SELECT 1
          FROM unnest(v_terms) AS term
          WHERE strpos(e.client_haystack, term) = 0
            AND strpos(e.dossier_haystack, term) = 0
        )
      )
  ),
  ordered AS (
    SELECT
      f.*,
      ROW_NUMBER() OVER (
        ORDER BY
          CASE WHEN v_tri = 'impayes' THEN f.oldest_unpaid_depot END ASC NULLS LAST,
          CASE WHEN v_tri = 'numero'  THEN f.numero END ASC NULLS LAST,
          CASE WHEN v_tri = 'boite'   THEN NULLIF(f.boite, 0) END ASC NULLS LAST,
          CASE WHEN v_tri = 'boite'   THEN f.numero END ASC NULLS LAST,
          CASE WHEN v_tri = 'adresse' THEN (CASE WHEN f.has_adresse THEN 0 ELSE 1 END) END ASC,
          CASE WHEN v_tri = 'adresse' THEN f.adresse_norm END ASC,
          CASE WHEN v_tri = 'recent'  THEN f.created_at END DESC,
          f.nom_norm ASC,
          f.id ASC
      ) AS rn
    FROM filtered f
  ),
  paged AS (
    SELECT *
    FROM ordered
    WHERE rn > v_offset AND rn <= v_offset + v_limit
  )
  SELECT jsonb_build_object(
    'total', (SELECT COUNT(*) FROM filtered),
    'items', COALESCE(
      (
        SELECT jsonb_agg(
          jsonb_build_object(
            'id',                  p.id,
            'nom',                 p.nom,
            'telephone',           p.telephone,
            'adresse',             p.adresse,
            'coordonnees',         p.coordonnees,
            'observation',         p.observation,
            'code',                p.code,
            'numero',              p.numero,
            'boite',               p.boite,
            'date_archivage',      p.date_archivage,
            'en_archive',          p.en_archive,
            'created_at',          p.created_at,
            'statut',              p.statut,
            'dossiers_count',      p.dossiers_count,
            'sorti_le',            p.sorti_le,
            'sorti_pris_par',      p.sorti_pris_par,
            'jours_sorti',         p.jours_sorti,
            'en_retard',           p.en_retard,
            'impayes_1m_count',    p.impayes_1m_count,
            'impayes_3m_count',    p.impayes_3m_count,
            'oldest_unpaid_depot', p.oldest_unpaid_depot,
            'oldest_unpaid_days',  p.oldest_unpaid_days
          )
          ORDER BY p.rn
        )
        FROM paged p
      ),
      '[]'::jsonb
    )
  )
  INTO v_result;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER, BOOLEAN) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_client_detail(p_client_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin BOOLEAN;
  v_today    DATE;
  v_cutoff1m DATE;
  v_cutoff3m DATE;
  v_result   JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_client_id IS NULL THEN
    RETURN NULL;
  END IF;

  v_is_admin := public.is_admin();
  v_today    := (now() AT TIME ZONE 'Africa/Algiers')::DATE;
  v_cutoff1m := (v_today - INTERVAL '1 month')::DATE;
  v_cutoff3m := (v_today - INTERVAL '3 months')::DATE;

  WITH target AS (
    SELECT c.*
    FROM public.clients c
    WHERE c.id = p_client_id
  ),
  client_dossiers AS (
    SELECT
      d.id,
      d.client_id,
      d.nom,
      d.endroit,
      d.etat,
      d.observations,
      d.archived,
      d.date_depot,
      d.statut_paiement,
      d.created_at,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id = p_client_id
    UNION ALL
    SELECT
      d.id,
      d.client_id,
      d.nom,
      d.endroit,
      d.etat,
      d.observations,
      d.archived,
      d.date_depot,
      d.statut_paiement,
      d.created_at,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    JOIN target t
      ON public.geoman_norm(d.nom) = public.geoman_norm(t.nom)
     AND public.geoman_norm(t.nom) <> ''
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NULL
  ),
  dossier_meta AS (
    SELECT
      COUNT(*)::INTEGER AS dossiers_count,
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
      )::INTEGER AS impayes_1m_count,
      COUNT(*) FILTER (
        WHERE v_is_admin
          AND statut_paiement = 'non_paye'
          AND NOT (COALESCE(archived, false) OR etat = 'Termine')
          AND eff_depot <= v_cutoff3m
      )::INTEGER AS impayes_3m_count,
      MIN(eff_depot) FILTER (
        WHERE v_is_admin
          AND statut_paiement = 'non_paye'
          AND NOT (COALESCE(archived, false) OR etat = 'Termine')
          AND eff_depot <= v_cutoff1m
      ) AS oldest_unpaid_depot,
      COALESCE(
        jsonb_agg(
          jsonb_build_object(
            'id',              cd.id,
            'client_id',       cd.client_id,
            'nom',             cd.nom,
            'endroit',         cd.endroit,
            'etat',            cd.etat,
            'observations',    CASE WHEN v_is_admin THEN cd.observations ELSE NULL END,
            'archived',        COALESCE(cd.archived, false),
            'date_depot',      CASE WHEN v_is_admin THEN cd.date_depot ELSE NULL END,
            'statut_paiement', CASE WHEN v_is_admin THEN cd.statut_paiement ELSE NULL END,
            'created_at',      cd.created_at
          )
          ORDER BY cd.created_at DESC, cd.id ASC
        ),
        '[]'::jsonb
      ) AS dossiers
    FROM client_dossiers cd
  ),
  last_sortie AS (
    SELECT m.created_at, m.pris_par
    FROM public.client_mouvements m
    WHERE v_is_admin
      AND m.client_id = p_client_id
      AND m.type = 'sortie'
    ORDER BY m.created_at DESC
    LIMIT 1
  )
  SELECT jsonb_build_object(
    'id',                  t.id,
    'nom',                 t.nom,
    'telephone',           t.telephone,
    'adresse',             t.adresse,
    'coordonnees',         t.coordonnees,
    'observation',         CASE WHEN v_is_admin THEN t.observation ELSE NULL END,
    'code',                t.code,
    'numero',              t.numero,
    'boite',               t.boite,
    'date_archivage',      t.date_archivage,
    'en_archive',          t.en_archive,
    'created_at',          t.created_at,
    'statut',              dm.statut,
    'dossiers_count',      COALESCE(dm.dossiers_count, 0),
    'sorti_le',            CASE WHEN v_is_admin AND NOT t.en_archive THEN ls.created_at ELSE NULL END,
    'sorti_pris_par',      CASE WHEN v_is_admin AND NOT t.en_archive THEN ls.pris_par ELSE NULL END,
    'jours_sorti',         NULL,
    'en_retard',           false,
    'impayes_1m_count',    CASE WHEN v_is_admin THEN COALESCE(dm.impayes_1m_count, 0) ELSE 0 END,
    'impayes_3m_count',    CASE WHEN v_is_admin THEN COALESCE(dm.impayes_3m_count, 0) ELSE 0 END,
    'oldest_unpaid_depot', CASE WHEN v_is_admin THEN dm.oldest_unpaid_depot ELSE NULL END,
    'oldest_unpaid_days',  CASE
      WHEN v_is_admin AND dm.oldest_unpaid_depot IS NOT NULL
        THEN GREATEST(0, (v_today - dm.oldest_unpaid_depot)::INTEGER)
      ELSE NULL
    END,
    'dossiers',            COALESCE(dm.dossiers, '[]'::jsonb)
  )
  INTO v_result
  FROM target t
  CROSS JOIN dossier_meta dm
  LEFT JOIN last_sortie ls ON true;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.get_client_detail(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_client_detail(UUID) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_boxes_summary()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin BOOLEAN;
  v_boxes    JSONB;
  v_free     JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin := public.is_admin();

  WITH grouped AS (
    SELECT
      NULLIF(c.boite, 0) AS boite,
      COUNT(*)::INTEGER AS count,
      COUNT(*) FILTER (WHERE NOT c.en_archive)::INTEGER AS out_count,
      MIN(c.numero) AS min_numero,
      MAX(c.numero) AS max_numero
    FROM public.clients c
    GROUP BY NULLIF(c.boite, 0)
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'boite',      g.boite,
        'count',      g.count,
        'out_count',  g.out_count,
        'min_numero', g.min_numero,
        'max_numero', g.max_numero
      )
      ORDER BY g.boite ASC NULLS LAST
    ),
    '[]'::jsonb
  )
  INTO v_boxes
  FROM grouped g;

  IF v_is_admin THEN
    WITH ordered_nums AS (
      SELECT DISTINCT c.numero
      FROM public.clients c
      WHERE c.numero IS NOT NULL AND c.numero > 0
    ),
    gaps AS (
      SELECT
        numero + 1 AS gap_start,
        LEAD(numero) OVER (ORDER BY numero) - 1 AS gap_end
      FROM ordered_nums
    ),
    valid_gaps AS (
      SELECT
        gap_start,
        gap_end,
        (gap_end - gap_start + 1)::BIGINT AS gap_len,
        CASE
          WHEN gap_end > gap_start THEN gap_start::TEXT || '–' || gap_end::TEXT
          ELSE gap_start::TEXT
        END AS range_label,
        ROW_NUMBER() OVER (ORDER BY gap_start) AS rn
      FROM gaps
      WHERE gap_end IS NOT NULL AND gap_end >= gap_start
    )
    SELECT jsonb_build_object(
      'total', COALESCE(SUM(gap_len), 0),
      'label', COALESCE(
        string_agg(range_label, ', ' ORDER BY gap_start) FILTER (WHERE rn <= 40),
        ''
      ) || CASE WHEN COUNT(*) > 40 THEN '…' ELSE '' END
    )
    INTO v_free
    FROM valid_gaps;
  ELSE
    v_free := jsonb_build_object('total', 0, 'label', '');
  END IF;

  RETURN jsonb_build_object(
    'boxes', v_boxes,
    'free_numbers', COALESCE(v_free, jsonb_build_object('total', 0, 'label', ''))
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_boxes_summary() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_boxes_summary() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_admin_suggestions()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_motifs      JSONB;
  v_objets      JSONB;
  v_emprunteurs JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  WITH top_motifs AS (
    SELECT m.motif, COUNT(*) AS freq
    FROM public.client_mouvements m
    WHERE m.motif IS NOT NULL AND trim(m.motif) <> ''
    GROUP BY m.motif
    ORDER BY freq DESC, m.motif ASC
    LIMIT 30
  )
  SELECT COALESCE(jsonb_agg(motif ORDER BY freq DESC, motif ASC), '[]'::jsonb)
  INTO v_motifs
  FROM top_motifs;

  WITH top_emprunteurs AS (
    SELECT m.pris_par, COUNT(*) AS freq
    FROM public.client_mouvements m
    WHERE m.pris_par IS NOT NULL AND trim(m.pris_par) <> ''
    GROUP BY m.pris_par
    ORDER BY freq DESC, m.pris_par ASC
    LIMIT 30
  )
  SELECT COALESCE(jsonb_agg(pris_par ORDER BY freq DESC, pris_par ASC), '[]'::jsonb)
  INTO v_emprunteurs
  FROM top_emprunteurs;

  WITH top_objets AS (
    SELECT d.observations AS objet, COUNT(*) AS freq
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.observations IS NOT NULL
      AND trim(d.observations) <> ''
      AND length(d.observations) < 60
    GROUP BY d.observations
    ORDER BY freq DESC, d.observations ASC
    LIMIT 40
  )
  SELECT COALESCE(jsonb_agg(objet ORDER BY freq DESC, objet ASC), '[]'::jsonb)
  INTO v_objets
  FROM top_objets;

  RETURN jsonb_build_object(
    'motifs',      v_motifs,
    'objets',      v_objets,
    'emprunteurs', v_emprunteurs
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_admin_suggestions() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_suggestions() TO authenticated;

CREATE OR REPLACE FUNCTION public.get_next_client_suggestion()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_next_numero   INTEGER;
  v_suggested_box INTEGER;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  SELECT COALESCE(MAX(c.numero), 0) + 1
  INTO v_next_numero
  FROM public.clients c
  WHERE c.numero IS NOT NULL;

  SELECT NULLIF(c.boite, 0)
  INTO v_suggested_box
  FROM public.clients c
  WHERE c.numero IS NOT NULL
    AND c.numero < v_next_numero
    AND COALESCE(c.boite, 0) > 0
  ORDER BY c.numero DESC
  LIMIT 1;

  RETURN jsonb_build_object(
    'next_numero', v_next_numero,
    'suggested_boite', v_suggested_box
  );
END;
$$;

REVOKE ALL ON FUNCTION public.get_next_client_suggestion() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_next_client_suggestion() TO authenticated;

CREATE OR REPLACE FUNCTION public.check_client_form(
  p_nom    TEXT    DEFAULT '',
  p_numero INTEGER DEFAULT NULL,
  p_code   TEXT    DEFAULT ''
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_norm_nom      TEXT;
  v_norm_code     TEXT;
  v_name_terms    TEXT[];
  v_boite_sugg    INTEGER;
  v_numero_pris   JSONB;
  v_code_pris     JSONB;
  v_similar       JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  v_norm_nom  := public.geoman_norm(p_nom);
  v_norm_code := public.geoman_norm(p_code);

  IF p_numero IS NOT NULL AND p_numero > 0 THEN
    SELECT NULLIF(c.boite, 0)
    INTO v_boite_sugg
    FROM public.clients c
    WHERE c.numero IS NOT NULL
      AND c.numero < p_numero
      AND COALESCE(c.boite, 0) > 0
    ORDER BY c.numero DESC
    LIMIT 1;

    SELECT jsonb_build_object('id', c.id, 'nom', c.nom)
    INTO v_numero_pris
    FROM public.clients c
    WHERE c.numero = p_numero
    LIMIT 1;
  END IF;

  IF v_norm_code <> '' THEN
    SELECT jsonb_build_object('id', c.id, 'nom', c.nom)
    INTO v_code_pris
    FROM public.clients c
    WHERE c.code IS NOT NULL
      AND public.geoman_norm(c.code) = v_norm_code
    LIMIT 1;
  END IF;

  IF v_norm_nom <> '' THEN
    SELECT array_agg(t)
    INTO v_name_terms
    FROM unnest(regexp_split_to_array(v_norm_nom, '\s+')) AS t
    WHERE length(t) > 2;
  END IF;

  IF COALESCE(cardinality(v_name_terms), 0) > 0 THEN
    WITH matched AS (
      SELECT c.id, c.nom, c.adresse, public.geoman_norm(c.nom) AS nom_norm
      FROM public.clients c
      WHERE NOT EXISTS (
        SELECT 1
        FROM unnest(v_name_terms) AS term
        WHERE public.geoman_norm(c.nom) NOT LIKE '%' || public.geoman_escape_like(term) || '%' ESCAPE '\'
      )
      ORDER BY nom_norm ASC, c.id ASC
      LIMIT 3
    )
    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object('id', m.id, 'nom', m.nom, 'adresse', m.adresse)
        ORDER BY m.nom_norm ASC, m.id ASC
      ),
      '[]'::jsonb
    )
    INTO v_similar
    FROM matched m;
  ELSE
    v_similar := '[]'::jsonb;
  END IF;

  RETURN jsonb_build_object(
    'boite_suggeree', v_boite_sugg,
    'numero_pris',    v_numero_pris,
    'code_pris',      v_code_pris,
    'similar',        COALESCE(v_similar, '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.check_client_form(TEXT, INTEGER, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.check_client_form(TEXT, INTEGER, TEXT) TO authenticated;

COMMIT;

SELECT 'v12 rollback done' AS status;
