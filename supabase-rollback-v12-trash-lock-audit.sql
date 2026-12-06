-- GeoMan v12 — Annulation non destructive
-- À utiliser avec le retour du code à l’étape 5. Les éléments placés en Corbeille par v12
-- sont restaurés ; les colonnes et le journal d’audit restent conservés.
BEGIN;

-- Restaure d’abord tous les éléments supprimés par v12.
UPDATE public.clients SET in_trash=false, deleted_at=NULL, deleted_by=NULL WHERE in_trash AND deleted_at IS NOT NULL;
UPDATE public.dossiers SET in_trash=false, deleted_at=NULL, deleted_by=NULL, trashed_with_client=NULL WHERE COALESCE(in_trash,false) AND deleted_at IS NOT NULL;

DROP TRIGGER IF EXISTS protect_locked_dossier_trigger ON public.dossiers;
DROP TRIGGER IF EXISTS audit_clients_trigger ON public.clients;
DROP TRIGGER IF EXISTS audit_dossiers_trigger ON public.dossiers;
DROP FUNCTION IF EXISTS public.protect_locked_dossier();
DROP FUNCTION IF EXISTS public.audit_geoman_change();
DROP FUNCTION IF EXISTS public.trash_client(UUID);
DROP FUNCTION IF EXISTS public.trash_dossier(TEXT);
DROP FUNCTION IF EXISTS public.restore_trash_item(TEXT,TEXT);
DROP FUNCTION IF EXISTS public.purge_trash_item(TEXT,TEXT);
DROP FUNCTION IF EXISTS public.get_trash_items();
DROP FUNCTION IF EXISTS public.get_entity_audit(TEXT,TEXT);

CREATE OR REPLACE FUNCTION public.get_clients_readonly()
RETURNS TABLE (
  id UUID, nom TEXT, telephone TEXT, adresse TEXT, code TEXT, numero INTEGER,
  boite INTEGER, date_archivage DATE, en_archive BOOLEAN, created_at TIMESTAMPTZ
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT c.id, c.nom, c.telephone, c.adresse, c.code, c.numero, c.boite,
         c.date_archivage, c.en_archive, c.created_at
  FROM public.clients c
  WHERE auth.uid() IS NOT NULL
  ORDER BY c.nom;
$$;
REVOKE ALL ON FUNCTION public.get_clients_readonly() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_clients_readonly() TO authenticated;

-- Rétablit exactement les fonctions de lecture de l’étape 5.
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
    'total_clients',           COUNT(*),
    'total_dossiers',          (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false),
    'count_actif',             COUNT(*) FILTER (WHERE ca.statut = 'actif'),
    'count_instance',          COUNT(*) FILTER (WHERE ca.statut = 'instance'),
    'count_archive',           COUNT(*) FILTER (WHERE ca.statut = 'archive'),
    'count_sortis',            COUNT(*) FILTER (WHERE NOT c.en_archive),
    'count_en_retard',         0,
    'count_impayes_1m',        CASE WHEN v_is_admin THEN COUNT(*) FILTER (WHERE COALESCE(ca.impayes_1m, 0) > 0) ELSE 0 END,
    'count_impayes_dossiers_1m', CASE WHEN v_is_admin THEN COALESCE(SUM(ca.impayes_1m), 0) ELSE 0 END,
    'count_impayes_3m',        CASE WHEN v_is_admin THEN COUNT(*) FILTER (WHERE COALESCE(ca.impayes_3m, 0) > 0) ELSE 0 END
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

DROP FUNCTION IF EXISTS public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER);
DROP FUNCTION IF EXISTS public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER, BOOLEAN);

CREATE FUNCTION public.search_clients(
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

COMMIT;

SELECT 'v12 rollback done' AS status;
