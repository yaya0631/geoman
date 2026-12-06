-- GeoMan — Script d'annulation (Rollback) pour v11
--
-- Supprime move_clients_archive() et rétablit les signatures v10 des RPC sans
-- supprimer les colonnes dossiers.date_depot, dossiers.statut_paiement ni
-- client_mouvements.pris_par (aucune donnée perdue).
--
-- Pour revenir à l'étape 4 :
--   1. Annuler (Revert) la PR de l'étape 5 sur GitHub.
--   2. (Facultatif) Exécuter ce script dans Supabase SQL Editor.

BEGIN;

DROP FUNCTION IF EXISTS public.move_clients_archive(UUID[], TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER, BOOLEAN);

CREATE OR REPLACE FUNCTION public.get_clients_stats()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin BOOLEAN;
  v_result   JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin := public.is_admin();

  WITH linked_dossiers AS (
    SELECT d.client_id, d.id, d.etat, d.archived
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NOT NULL
    UNION ALL
    SELECT c.id AS client_id, d.id, d.etat, d.archived
    FROM public.dossiers d
    JOIN public.clients c
      ON public.geoman_norm(d.nom) = public.geoman_norm(c.nom)
     AND public.geoman_norm(d.nom) <> ''
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NULL
  ),
  client_statut AS (
    SELECT
      client_id,
      CASE
        WHEN bool_or(NOT (COALESCE(archived, false) OR etat = 'Termine') AND COALESCE(etat, '') <> 'En attente') THEN 'actif'
        WHEN bool_or(NOT (COALESCE(archived, false) OR etat = 'Termine') AND etat = 'En attente') THEN 'instance'
        WHEN COUNT(*) > 0 THEN 'archive'
        ELSE NULL
      END AS statut
    FROM linked_dossiers
    GROUP BY client_id
  ),
  last_sortie AS (
    SELECT DISTINCT ON (m.client_id)
      m.client_id,
      m.created_at
    FROM public.client_mouvements m
    WHERE v_is_admin AND m.type = 'sortie'
    ORDER BY m.client_id, m.created_at DESC
  )
  SELECT jsonb_build_object(
    'total_clients',  COUNT(*),
    'total_dossiers', (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false),
    'count_actif',    COUNT(*) FILTER (WHERE cs.statut = 'actif'),
    'count_instance', COUNT(*) FILTER (WHERE cs.statut = 'instance'),
    'count_archive',  COUNT(*) FILTER (WHERE cs.statut = 'archive'),
    'count_sortis',   COUNT(*) FILTER (WHERE NOT c.en_archive),
    'count_en_retard', CASE
      WHEN v_is_admin THEN COUNT(*) FILTER (
        WHERE NOT c.en_archive
          AND ls.created_at IS NOT NULL
          AND FLOOR(EXTRACT(EPOCH FROM (now() - ls.created_at)) / 86400) > 30
      )
      ELSE 0
    END
  )
  INTO v_result
  FROM public.clients c
  LEFT JOIN client_statut cs ON cs.client_id = c.id
  LEFT JOIN last_sortie ls ON ls.client_id = c.id;

  RETURN COALESCE(v_result, jsonb_build_object(
    'total_clients', 0,
    'total_dossiers', 0,
    'count_actif', 0,
    'count_instance', 0,
    'count_archive', 0,
    'count_sortis', 0,
    'count_en_retard', 0
  ));
END;
$$;

REVOKE ALL ON FUNCTION public.get_clients_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_clients_stats() TO authenticated;

CREATE FUNCTION public.search_clients(
  p_query       TEXT    DEFAULT '',
  p_filtre      TEXT    DEFAULT 'tous',
  p_lieu        TEXT    DEFAULT 'tous',
  p_retard_only BOOLEAN DEFAULT false,
  p_boite_mode  TEXT    DEFAULT 'all',
  p_boite       INTEGER DEFAULT NULL,
  p_tri         TEXT    DEFAULT 'numero',
  p_limit       INTEGER DEFAULT 60,
  p_offset      INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin    BOOLEAN;
  v_retard_only BOOLEAN;
  v_norm_query  TEXT;
  v_terms       TEXT[];
  v_limit       INTEGER;
  v_offset      INTEGER;
  v_tri         TEXT;
  v_result      JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin    := public.is_admin();
  v_retard_only := v_is_admin AND COALESCE(p_retard_only, false);
  v_norm_query  := public.geoman_norm(p_query);
  v_terms       := CASE
    WHEN v_norm_query = '' THEN ARRAY[]::TEXT[]
    ELSE regexp_split_to_array(v_norm_query, '\s+')
  END;
  v_limit  := LEAST(GREATEST(COALESCE(p_limit, 60), 1), 200);
  v_offset := GREATEST(COALESCE(p_offset, 0), 0);
  v_tri    := CASE
    WHEN v_retard_only THEN 'retard'
    WHEN p_tri IN ('numero', 'boite', 'nom', 'adresse', 'recent') THEN p_tri
    ELSE 'numero'
  END;

  WITH linked_dossiers AS (
    SELECT d.client_id, d.id, d.etat, d.archived, d.observations
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id IS NOT NULL
    UNION ALL
    SELECT c.id AS client_id, d.id, d.etat, d.archived, d.observations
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
      m.created_at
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
      CASE
        WHEN v_is_admin AND NOT c.en_archive AND ls.created_at IS NOT NULL
          THEN GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - ls.created_at)) / 86400)::INTEGER)
        ELSE NULL
      END AS jours_sorti,
      (
        v_is_admin
        AND NOT c.en_archive
        AND ls.created_at IS NOT NULL
        AND FLOOR(EXTRACT(EPOCH FROM (now() - ls.created_at)) / 86400) > 30
      ) AS en_retard,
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
          CASE WHEN v_is_admin THEN ' ' || public.geoman_norm(c.observation) ELSE '' END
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
      AND (NOT v_retard_only OR e.en_retard)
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
          CASE WHEN v_tri = 'retard'  THEN f.jours_sorti END DESC NULLS LAST,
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
            'id',             p.id,
            'nom',            p.nom,
            'telephone',      p.telephone,
            'adresse',        p.adresse,
            'coordonnees',    p.coordonnees,
            'observation',    p.observation,
            'code',           p.code,
            'numero',         p.numero,
            'boite',          p.boite,
            'date_archivage', p.date_archivage,
            'en_archive',     p.en_archive,
            'created_at',     p.created_at,
            'statut',         p.statut,
            'dossiers_count', p.dossiers_count,
            'sorti_le',       p.sorti_le,
            'jours_sorti',    p.jours_sorti,
            'en_retard',      p.en_retard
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

REVOKE ALL ON FUNCTION public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_clients(TEXT, TEXT, TEXT, BOOLEAN, TEXT, INTEGER, TEXT, INTEGER, INTEGER) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_client_detail(p_client_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_is_admin BOOLEAN;
  v_result   JSONB;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_client_id IS NULL THEN
    RETURN NULL;
  END IF;

  v_is_admin := public.is_admin();

  WITH target AS (
    SELECT c.*
    FROM public.clients c
    WHERE c.id = p_client_id
  ),
  client_dossiers AS (
    SELECT d.id, d.client_id, d.nom, d.endroit, d.etat, d.observations, d.archived, d.created_at
    FROM public.dossiers d
    WHERE COALESCE(d.in_trash, false) = false
      AND d.client_id = p_client_id
    UNION ALL
    SELECT d.id, d.client_id, d.nom, d.endroit, d.etat, d.observations, d.archived, d.created_at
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
      COALESCE(
        jsonb_agg(
          jsonb_build_object(
            'id',           cd.id,
            'client_id',    cd.client_id,
            'nom',          cd.nom,
            'endroit',      cd.endroit,
            'etat',         cd.etat,
            'observations', CASE WHEN v_is_admin THEN cd.observations ELSE NULL END,
            'archived',     COALESCE(cd.archived, false),
            'created_at',   cd.created_at
          )
          ORDER BY cd.created_at DESC, cd.id ASC
        ),
        '[]'::jsonb
      ) AS dossiers
    FROM client_dossiers cd
  ),
  last_sortie AS (
    SELECT m.created_at
    FROM public.client_mouvements m
    WHERE v_is_admin
      AND m.client_id = p_client_id
      AND m.type = 'sortie'
    ORDER BY m.created_at DESC
    LIMIT 1
  )
  SELECT jsonb_build_object(
    'id',             t.id,
    'nom',            t.nom,
    'telephone',      t.telephone,
    'adresse',        t.adresse,
    'coordonnees',    t.coordonnees,
    'observation',    CASE WHEN v_is_admin THEN t.observation ELSE NULL END,
    'code',           t.code,
    'numero',         t.numero,
    'boite',          t.boite,
    'date_archivage', t.date_archivage,
    'en_archive',     t.en_archive,
    'created_at',     t.created_at,
    'statut',         dm.statut,
    'dossiers_count', COALESCE(dm.dossiers_count, 0),
    'sorti_le',       CASE WHEN v_is_admin AND NOT t.en_archive THEN ls.created_at ELSE NULL END,
    'jours_sorti',    CASE
      WHEN v_is_admin AND NOT t.en_archive AND ls.created_at IS NOT NULL
        THEN GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - ls.created_at)) / 86400)::INTEGER)
      ELSE NULL
    END,
    'en_retard',      (
      v_is_admin
      AND NOT t.en_archive
      AND ls.created_at IS NOT NULL
      AND FLOOR(EXTRACT(EPOCH FROM (now() - ls.created_at)) / 86400) > 30
    ),
    'dossiers',       COALESCE(dm.dossiers, '[]'::jsonb)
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

CREATE OR REPLACE FUNCTION public.get_admin_suggestions()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_motifs JSONB;
  v_objets JSONB;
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

  RETURN jsonb_build_object('motifs', v_motifs, 'objets', v_objets);
END;
$$;

REVOKE ALL ON FUNCTION public.get_admin_suggestions() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_suggestions() TO authenticated;

COMMIT;

SELECT 'v11 rollback done' AS status;
