-- GeoMan v12 — Corbeille sûre (30 jours), verrouillage des dossiers terminés et payés
--              (déverrouillable par Admin avec motif) et journal d'audit Admin
--
-- À exécuter dans Supabase SQL Editor AVANT de fusionner la PR de l'étape 6.
--   • 100 % additif et rétrocompatible avec l'application étape 5 actuellement en ligne.
--   • Ré-exécutable sans erreur (idempotent) et exécuté dans une transaction unique.
--   • Ne supprime aucune ligne, aucune colonne et aucune table lors de la migration.
--     Les seules instructions DELETE sont strictement confinées aux fonctions Admin
--     de suppression définitive après 30 jours révolus dans la corbeille + confirmation.
--   • Respecte strictement les rôles : les comptes Lecture seule ne voient jamais la
--     corbeille, les éléments supprimés, les verrouillages ni le journal d'audit
--     (y compris via les anciennes fonctions get_clients_readonly / get_dossiers_readonly).
--
-- Annulation : exécuter supabase-rollback-v12-trash-lock-audit.sql
--              (restaure les éléments placés en corbeille par v12 et rétablit v11
--               sans supprimer aucune colonne ni le journal d'audit).

BEGIN;

-- ═══ 1. Nouvelles colonnes additives : Corbeille & verrouillage déverrouillable ═══

ALTER TABLE public.clients
  ADD COLUMN IF NOT EXISTS in_trash   BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS trashed_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS trashed_by TEXT;

CREATE INDEX IF NOT EXISTS idx_clients_in_trash
  ON public.clients(in_trash, trashed_at DESC);

ALTER TABLE public.dossiers
  ADD COLUMN IF NOT EXISTS trashed_at          TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS trashed_by          TEXT,
  ADD COLUMN IF NOT EXISTS trashed_with_client BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS verrou_leve         BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS unlocked_at         TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS unlocked_by         TEXT,
  ADD COLUMN IF NOT EXISTS unlock_reason       TEXT;

CREATE INDEX IF NOT EXISTS idx_dossiers_trashed_at
  ON public.dossiers(trashed_at DESC)
  WHERE COALESCE(in_trash, false) = true;

UPDATE public.dossiers
SET trashed_at = now()
WHERE COALESCE(in_trash, false) = true
  AND trashed_at IS NULL;

-- ═══ 2. Table du journal d'audit Admin (lecture seule Admin, écriture par triggers/RPC) ═══

CREATE TABLE IF NOT EXISTS public.geoman_audit_log (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  entity_type  TEXT NOT NULL CHECK (entity_type IN ('client', 'dossier')),
  entity_id    TEXT NOT NULL,
  client_id    UUID,
  entity_label TEXT,
  action       TEXT NOT NULL CHECK (action IN (
    'create', 'update', 'trash', 'restore', 'purge', 'unlock', 'relock'
  )),
  changes      JSONB NOT NULL DEFAULT '[]'::jsonb,
  reason       TEXT,
  actor_id     UUID,
  actor_email  TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_geoman_audit_log_created
  ON public.geoman_audit_log(created_at DESC, id DESC);

CREATE INDEX IF NOT EXISTS idx_geoman_audit_log_client
  ON public.geoman_audit_log(client_id, created_at DESC)
  WHERE client_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_geoman_audit_log_entity
  ON public.geoman_audit_log(entity_type, entity_id, created_at DESC);

ALTER TABLE public.geoman_audit_log ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "admin_select_geoman_audit_log" ON public.geoman_audit_log;
CREATE POLICY "admin_select_geoman_audit_log" ON public.geoman_audit_log
  FOR SELECT TO authenticated
  USING (public.is_admin());

-- Aucune politique INSERT / UPDATE / DELETE pour les comptes navigateur :
-- le journal est renseigné uniquement côté serveur (triggers & fonctions SECURITY DEFINER)
-- et ne peut pas être falsifié ni effacé depuis l'interface.

-- ═══ 3. Fonctions utilitaires de verrouillage ═══

CREATE OR REPLACE FUNCTION public.is_dossier_completed_and_paid(
  p_etat            TEXT,
  p_archived        BOOLEAN,
  p_statut_paiement TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT (COALESCE(p_archived, false) OR COALESCE(p_etat, '') = 'Termine')
     AND COALESCE(p_statut_paiement, '') = 'paye';
$$;

REVOKE ALL ON FUNCTION public.is_dossier_completed_and_paid(TEXT, BOOLEAN, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_dossier_completed_and_paid(TEXT, BOOLEAN, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.is_dossier_locked(
  p_etat            TEXT,
  p_archived        BOOLEAN,
  p_statut_paiement TEXT,
  p_verrou_leve     BOOLEAN
)
RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT public.is_dossier_completed_and_paid(p_etat, p_archived, p_statut_paiement)
     AND NOT COALESCE(p_verrou_leve, false);
$$;

REVOKE ALL ON FUNCTION public.is_dossier_locked(TEXT, BOOLEAN, TEXT, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_dossier_locked(TEXT, BOOLEAN, TEXT, BOOLEAN) TO authenticated;

-- ═══ 4. Triggers de protection et d'audit automatique (clients & dossiers) ═══

CREATE OR REPLACE FUNCTION public.geoman_clients_guard_fn()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF current_setting('geoman.allow_purge_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_DIRECT_DELETE_BLOCKED: La suppression directe est bloquée. Utilisez la corbeille.'
        USING ERRCODE = 'P0001';
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF COALESCE(NEW.in_trash, false) IS DISTINCT FROM COALESCE(OLD.in_trash, false)
       AND current_setting('geoman.allow_trash_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_TRASH_RPC_REQUIRED: Utilisez la corbeille pour déplacer ou restaurer ce client.'
        USING ERRCODE = 'P0001';
    END IF;

    IF COALESCE(OLD.in_trash, false) = true
       AND COALESCE(NEW.in_trash, false) = true
       AND current_setting('geoman.allow_trash_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_IN_TRASH_READONLY: Restaurez ce client depuis la corbeille avant de le modifier.'
        USING ERRCODE = 'P0001';
    END IF;

    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.geoman_clients_audit_fn()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor_id    UUID;
  v_actor_email TEXT;
  v_changes     JSONB := '[]'::jsonb;
  v_old_txt     TEXT;
  v_new_txt     TEXT;
BEGIN
  IF current_setting('geoman.skip_client_audit', true) = '1' THEN
    RETURN NULL;
  END IF;

  v_actor_id    := auth.uid();
  v_actor_email := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');

  IF TG_OP = 'INSERT' THEN
    IF NEW.numero IS NOT NULL THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'numero', 'before', NULL, 'after', NEW.numero));
    END IF;
    IF NULLIF(NEW.boite, 0) IS NOT NULL THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'boite', 'before', NULL, 'after', NEW.boite));
    END IF;
    IF NULLIF(trim(coalesce(NEW.code, '')), '') IS NOT NULL THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'code', 'before', NULL, 'after', trim(NEW.code)));
    END IF;

    INSERT INTO public.geoman_audit_log (
      entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
    ) VALUES (
      'client', NEW.id::TEXT, NEW.id, NEW.nom, 'create', v_changes, v_actor_id, v_actor_email
    );
    RETURN NULL;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    v_old_txt := NULLIF(trim(coalesce(OLD.nom, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.nom, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'nom', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.telephone, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.telephone, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'telephone', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.adresse, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.adresse, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'adresse', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.coordonnees, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.coordonnees, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'coordonnees', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.observation, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.observation, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'observation', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.code, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.code, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'code', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    IF OLD.numero IS DISTINCT FROM NEW.numero THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'numero', 'before', OLD.numero, 'after', NEW.numero));
    END IF;

    IF NULLIF(OLD.boite, 0) IS DISTINCT FROM NULLIF(NEW.boite, 0) THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'boite', 'before', NULLIF(OLD.boite, 0), 'after', NULLIF(NEW.boite, 0)));
    END IF;

    IF OLD.date_archivage IS DISTINCT FROM NEW.date_archivage THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'date_archivage', 'before', OLD.date_archivage, 'after', NEW.date_archivage));
    END IF;

    IF jsonb_array_length(v_changes) > 0 THEN
      INSERT INTO public.geoman_audit_log (
        entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
      ) VALUES (
        'client', NEW.id::TEXT, NEW.id, NEW.nom, 'update', v_changes, v_actor_id, v_actor_email
      );
    END IF;

    -- Synchronise dossiers.nom uniquement pour les dossiers liés NON verrouillés et NON en corbeille
    -- (les dossiers verrouillés restent intouchables et toujours liés via dossiers.client_id).
    IF NEW.nom IS DISTINCT FROM OLD.nom AND COALESCE(NEW.in_trash, false) = false THEN
      PERFORM set_config('geoman.skip_dossier_audit', '1', true);
      UPDATE public.dossiers
      SET nom = NEW.nom
      WHERE client_id = NEW.id
        AND COALESCE(in_trash, false) = false
        AND NOT public.is_dossier_locked(etat, archived, statut_paiement, verrou_leve)
        AND nom IS DISTINCT FROM NEW.nom;
      PERFORM set_config('geoman.skip_dossier_audit', '0', true);
    END IF;

    RETURN NULL;
  END IF;

  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.geoman_dossiers_guard_fn()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF current_setting('geoman.allow_purge_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_DIRECT_DELETE_BLOCKED: La suppression directe est bloquée. Utilisez la corbeille.'
        USING ERRCODE = 'P0001';
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    -- Autorise ON DELETE SET NULL sur dossiers.client_id pendant une purge définitive autorisée
    IF current_setting('geoman.allow_purge_op', true) = '1' THEN
      RETURN NEW;
    END IF;

    IF COALESCE(NEW.in_trash, false) IS DISTINCT FROM COALESCE(OLD.in_trash, false)
       AND current_setting('geoman.allow_trash_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_TRASH_RPC_REQUIRED: Utilisez la corbeille pour déplacer ou restaurer ce dossier.'
        USING ERRCODE = 'P0001';
    END IF;

    IF COALESCE(OLD.in_trash, false) = true
       AND COALESCE(NEW.in_trash, false) = true
       AND current_setting('geoman.allow_trash_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_IN_TRASH_READONLY: Restaurez ce dossier depuis la corbeille avant de le modifier.'
        USING ERRCODE = 'P0001';
    END IF;

    IF (
      COALESCE(NEW.verrou_leve, false) IS DISTINCT FROM COALESCE(OLD.verrou_leve, false)
      OR NEW.unlocked_at IS DISTINCT FROM OLD.unlocked_at
      OR NEW.unlocked_by IS DISTINCT FROM OLD.unlocked_by
      OR NEW.unlock_reason IS DISTINCT FROM OLD.unlock_reason
    ) AND current_setting('geoman.allow_locked_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_LOCK_RPC_REQUIRED: Utilisez les boutons Déverrouiller / Reverrouiller.'
        USING ERRCODE = 'P0001';
    END IF;

    IF public.is_dossier_locked(OLD.etat, OLD.archived, OLD.statut_paiement, OLD.verrou_leve)
       AND current_setting('geoman.allow_locked_op', true) IS DISTINCT FROM '1' THEN
      RAISE EXCEPTION 'GEOMAN_DOSSIER_LOCKED: Ce dossier est archivé et payé (verrouillé). Déverrouillez-le avec un motif pour le modifier.'
        USING ERRCODE = 'P0001';
    END IF;

    -- Si un dossier déverrouillé quitte l'état « Archivé + Payé », réarme automatiquement
    -- le verrou pour qu'il se reverrouille dès qu'il redevient Archivé + Payé.
    IF NOT public.is_dossier_completed_and_paid(NEW.etat, NEW.archived, NEW.statut_paiement) THEN
      NEW.verrou_leve   := false;
      NEW.unlocked_at   := NULL;
      NEW.unlocked_by   := NULL;
      NEW.unlock_reason := NULL;
    END IF;

    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.geoman_dossiers_audit_fn()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor_id    UUID;
  v_actor_email TEXT;
  v_client_nom  TEXT;
  v_label       TEXT;
  v_changes     JSONB := '[]'::jsonb;
  v_old_statut  TEXT;
  v_new_statut  TEXT;
  v_old_txt     TEXT;
  v_new_txt     TEXT;
BEGIN
  IF current_setting('geoman.skip_dossier_audit', true) = '1' THEN
    RETURN NULL;
  END IF;

  v_actor_id    := auth.uid();
  v_actor_email := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');

  IF NEW.client_id IS NOT NULL THEN
    SELECT c.nom INTO v_client_nom FROM public.clients c WHERE c.id = NEW.client_id;
  END IF;
  v_client_nom := COALESCE(NULLIF(trim(coalesce(v_client_nom, '')), ''), NULLIF(trim(coalesce(NEW.nom, '')), ''));
  v_label      := NEW.id || CASE WHEN v_client_nom IS NOT NULL THEN ' · ' || v_client_nom ELSE '' END;

  v_new_statut := CASE
    WHEN COALESCE(NEW.archived, false) OR COALESCE(NEW.etat, '') = 'Termine' THEN 'archive'
    WHEN COALESCE(NEW.etat, '') = 'En attente' THEN 'instance'
    ELSE 'actif'
  END;

  IF TG_OP = 'INSERT' THEN
    v_changes := v_changes || jsonb_build_array(
      jsonb_build_object('field', 'statut', 'before', NULL, 'after', v_new_statut),
      jsonb_build_object('field', 'statut_paiement', 'before', NULL, 'after', NEW.statut_paiement)
    );
    IF NEW.date_depot IS NOT NULL THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'date_depot', 'before', NULL, 'after', NEW.date_depot));
    END IF;
    IF NULLIF(trim(coalesce(NEW.observations, '')), '') IS NOT NULL THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'observations', 'before', NULL, 'after', trim(NEW.observations)));
    END IF;

    INSERT INTO public.geoman_audit_log (
      entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
    ) VALUES (
      'dossier', NEW.id, NEW.client_id, v_label, 'create', v_changes, v_actor_id, v_actor_email
    );
    RETURN NULL;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    v_old_statut := CASE
      WHEN COALESCE(OLD.archived, false) OR COALESCE(OLD.etat, '') = 'Termine' THEN 'archive'
      WHEN COALESCE(OLD.etat, '') = 'En attente' THEN 'instance'
      ELSE 'actif'
    END;

    IF v_old_statut IS DISTINCT FROM v_new_statut THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'statut', 'before', v_old_statut, 'after', v_new_statut));
    END IF;

    IF OLD.statut_paiement IS DISTINCT FROM NEW.statut_paiement THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'statut_paiement', 'before', OLD.statut_paiement, 'after', NEW.statut_paiement));
    END IF;

    IF OLD.date_depot IS DISTINCT FROM NEW.date_depot THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'date_depot', 'before', OLD.date_depot, 'after', NEW.date_depot));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.observations, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.observations, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'observations', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    v_old_txt := NULLIF(trim(coalesce(OLD.endroit, '')), '');
    v_new_txt := NULLIF(trim(coalesce(NEW.endroit, '')), '');
    IF v_old_txt IS DISTINCT FROM v_new_txt THEN
      v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'endroit', 'before', v_old_txt, 'after', v_new_txt));
    END IF;

    IF jsonb_array_length(v_changes) > 0 THEN
      INSERT INTO public.geoman_audit_log (
        entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
      ) VALUES (
        'dossier', NEW.id, NEW.client_id, v_label, 'update', v_changes, v_actor_id, v_actor_email
      );
    END IF;

    RETURN NULL;
  END IF;

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.geoman_clients_guard_fn()  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.geoman_clients_audit_fn()  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.geoman_dossiers_guard_fn() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.geoman_dossiers_audit_fn() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_clients_guard ON public.clients;
CREATE TRIGGER trg_clients_guard
  BEFORE UPDATE OR DELETE ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public.geoman_clients_guard_fn();

DROP TRIGGER IF EXISTS trg_clients_audit ON public.clients;
CREATE TRIGGER trg_clients_audit
  AFTER INSERT OR UPDATE ON public.clients
  FOR EACH ROW EXECUTE FUNCTION public.geoman_clients_audit_fn();

DROP TRIGGER IF EXISTS trg_dossiers_guard ON public.dossiers;
CREATE TRIGGER trg_dossiers_guard
  BEFORE UPDATE OR DELETE ON public.dossiers
  FOR EACH ROW EXECUTE FUNCTION public.geoman_dossiers_guard_fn();

DROP TRIGGER IF EXISTS trg_dossiers_audit ON public.dossiers;
CREATE TRIGGER trg_dossiers_audit
  AFTER INSERT OR UPDATE ON public.dossiers
  FOR EACH ROW EXECUTE FUNCTION public.geoman_dossiers_audit_fn();

-- ═══ 5. Mise à jour des RPC existantes : exclure les éléments en corbeille partout ═══

-- 5a. Anciennes fonctions lecture seule (v7/v9) : exclure impérativement la corbeille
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
    AND COALESCE(c.in_trash, false) = false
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
    AND COALESCE(d.in_trash, false) = false
    AND (
      d.client_id IS NULL
      OR EXISTS (
        SELECT 1
        FROM public.clients c
        WHERE c.id = d.client_id
          AND COALESCE(c.in_trash, false) = false
      )
    );
$$;

REVOKE ALL ON FUNCTION public.get_dossiers_readonly() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_dossiers_readonly() TO authenticated;

-- 5b. Sortie / retour atomique : ignore les clients en corbeille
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
      AND COALESCE(in_trash, false) = false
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

-- 5c. Compteurs globaux : exclut la corbeille et expose les compteurs corbeille aux Admins uniquement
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

-- 5d. Recherche / pagination serveur : exclut les clients et dossiers en corbeille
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
      d.observations,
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
      d.observations,
      d.statut_paiement,
      COALESCE(d.date_depot, (d.created_at AT TIME ZONE 'Africa/Algiers')::DATE) AS eff_depot
    FROM public.dossiers d
    JOIN active_clients ac
      ON public.geoman_norm(d.nom) = public.geoman_norm(ac.nom)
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
    FROM active_clients c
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

-- 5e. Fiche client détaillée : exclut les clients en corbeille et expose le statut de verrouillage (Admin uniquement)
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
      AND COALESCE(c.in_trash, false) = false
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
      d.verrou_leve,
      d.unlocked_at,
      d.unlocked_by,
      d.unlock_reason,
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
      d.verrou_leve,
      d.unlocked_at,
      d.unlocked_by,
      d.unlock_reason,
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
            'is_locked',       CASE WHEN v_is_admin THEN public.is_dossier_locked(cd.etat, cd.archived, cd.statut_paiement, cd.verrou_leve) ELSE false END,
            'verrou_leve',     CASE WHEN v_is_admin THEN COALESCE(cd.verrou_leve, false) ELSE false END,
            'unlocked_at',     CASE WHEN v_is_admin THEN cd.unlocked_at ELSE NULL END,
            'unlocked_by',     CASE WHEN v_is_admin THEN cd.unlocked_by ELSE NULL END,
            'unlock_reason',   CASE WHEN v_is_admin THEN cd.unlock_reason ELSE NULL END,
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

-- 5f. Vue Boîtes : exclut les clients en corbeille des boîtes, tout en gardant leurs numéros
--     réservés dans le calcul des numéros libres (Admin uniquement) pour éviter tout conflit à la restauration.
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
    WHERE COALESCE(c.in_trash, false) = false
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
    -- Inclut aussi les numéros réservés en corbeille (unicité garantie pendant 30 jours)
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

-- 5g. Suggestions Admin & aide création client : respecte la réservation des n°/codes en corbeille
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
    JOIN public.clients c ON c.id = m.client_id AND COALESCE(c.in_trash, false) = false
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
    JOIN public.clients c ON c.id = m.client_id AND COALESCE(c.in_trash, false) = false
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

  -- Prend en compte tous les clients (y compris en corbeille) pour respecter l'unicité de numero
  SELECT COALESCE(MAX(c.numero), 0) + 1
  INTO v_next_numero
  FROM public.clients c
  WHERE c.numero IS NOT NULL;

  SELECT NULLIF(c.boite, 0)
  INTO v_suggested_box
  FROM public.clients c
  WHERE COALESCE(c.in_trash, false) = false
    AND c.numero IS NOT NULL
    AND c.numero < v_next_numero
    AND COALESCE(c.boite, 0) > 0
  ORDER BY c.numero DESC
  LIMIT 1;

  RETURN jsonb_build_object(
    'next_numero',     v_next_numero,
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
    WHERE COALESCE(c.in_trash, false) = false
      AND c.numero IS NOT NULL
      AND c.numero < p_numero
      AND COALESCE(c.boite, 0) > 0
    ORDER BY c.numero DESC
    LIMIT 1;

    -- Vérifie aussi la corbeille (numéro réservé pendant 30 jours)
    SELECT jsonb_build_object('id', c.id, 'nom', c.nom, 'in_trash', COALESCE(c.in_trash, false))
    INTO v_numero_pris
    FROM public.clients c
    WHERE c.numero = p_numero
    LIMIT 1;
  END IF;

  IF v_norm_code <> '' THEN
    SELECT jsonb_build_object('id', c.id, 'nom', c.nom, 'in_trash', COALESCE(c.in_trash, false))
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
      WHERE COALESCE(c.in_trash, false) = false
        AND NOT EXISTS (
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

-- ═══ 6. Nouvelles RPC Admin : Corbeille (30 jours), déverrouillage & journal d'audit ═══

-- 6a. Mettre un client (et ses dossiers liés modifiables) à la corbeille
CREATE OR REPLACE FUNCTION public.trash_client(p_client_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_client        public.clients%ROWTYPE;
  v_locked_count  INTEGER;
  v_locked_first  TEXT;
  v_dossiers_cnt  INTEGER := 0;
  v_now           TIMESTAMPTZ := now();
  v_actor_id      UUID := auth.uid();
  v_actor_email   TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
  v_changes       JSONB := '[]'::jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_client
  FROM public.clients
  WHERE id = p_client_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Client introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_client.in_trash, false) = true THEN
    RETURN jsonb_build_object('client_id', p_client_id, 'dossiers_trashed', 0);
  END IF;

  SELECT COUNT(*)::INTEGER, MIN(d.id)
  INTO v_locked_count, v_locked_first
  FROM public.dossiers d
  WHERE d.client_id = p_client_id
    AND COALESCE(d.in_trash, false) = false
    AND public.is_dossier_locked(d.etat, d.archived, d.statut_paiement, d.verrou_leve);

  IF v_locked_count > 0 THEN
    RAISE EXCEPTION 'GEOMAN_CLIENT_HAS_LOCKED_DOSSIER: Impossible de mettre ce client à la corbeille : % dossier(s) verrouillé(s) (ex. %). Déverrouillez-le(s) d''abord.',
      v_locked_count, v_locked_first
      USING ERRCODE = 'P0001';
  END IF;

  PERFORM set_config('geoman.allow_trash_op', '1', true);
  PERFORM set_config('geoman.skip_client_audit', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.clients
  SET in_trash   = true,
      trashed_at = v_now,
      trashed_by = v_actor_email
  WHERE id = p_client_id;

  WITH moved AS (
    UPDATE public.dossiers
    SET in_trash            = true,
        trashed_at          = v_now,
        trashed_by          = v_actor_email,
        trashed_with_client = true
    WHERE client_id = p_client_id
      AND COALESCE(in_trash, false) = false
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_dossiers_cnt FROM moved;

  IF v_dossiers_cnt > 0 THEN
    v_changes := jsonb_build_array(
      jsonb_build_object('field', 'dossiers_inclus', 'before', NULL, 'after', v_dossiers_cnt)
    );
  END IF;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'client', p_client_id::TEXT, p_client_id, v_client.nom, 'trash', v_changes, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object(
    'client_id', p_client_id,
    'dossiers_trashed', v_dossiers_cnt
  );
END;
$$;

REVOKE ALL ON FUNCTION public.trash_client(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.trash_client(UUID) TO authenticated;

-- 6b. Restaurer un client (et les dossiers mis en corbeille avec lui)
CREATE OR REPLACE FUNCTION public.restore_client(p_client_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_client        public.clients%ROWTYPE;
  v_dossiers_cnt  INTEGER := 0;
  v_actor_id      UUID := auth.uid();
  v_actor_email   TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
  v_changes       JSONB := '[]'::jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_client
  FROM public.clients
  WHERE id = p_client_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Client introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_client.in_trash, false) = false THEN
    RETURN jsonb_build_object('client_id', p_client_id, 'dossiers_restored', 0);
  END IF;

  PERFORM set_config('geoman.allow_trash_op', '1', true);
  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_client_audit', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.clients
  SET in_trash   = false,
      trashed_at = NULL,
      trashed_by = NULL
  WHERE id = p_client_id;

  WITH restored AS (
    UPDATE public.dossiers
    SET in_trash            = false,
        trashed_at          = NULL,
        trashed_by          = NULL,
        trashed_with_client = false
    WHERE client_id = p_client_id
      AND COALESCE(in_trash, false) = true
      AND COALESCE(trashed_with_client, false) = true
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_dossiers_cnt FROM restored;

  IF v_dossiers_cnt > 0 THEN
    v_changes := jsonb_build_array(
      jsonb_build_object('field', 'dossiers_inclus', 'before', NULL, 'after', v_dossiers_cnt)
    );
  END IF;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'client', p_client_id::TEXT, p_client_id, v_client.nom, 'restore', v_changes, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object(
    'client_id', p_client_id,
    'dossiers_restored', v_dossiers_cnt
  );
END;
$$;

REVOKE ALL ON FUNCTION public.restore_client(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.restore_client(UUID) TO authenticated;

-- 6c. Mettre un dossier individuel (non verrouillé) à la corbeille
CREATE OR REPLACE FUNCTION public.trash_dossier(p_dossier_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dossier     public.dossiers%ROWTYPE;
  v_client_nom  TEXT;
  v_label       TEXT;
  v_actor_id    UUID := auth.uid();
  v_actor_email TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_dossier
  FROM public.dossiers
  WHERE id = p_dossier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_dossier.in_trash, false) = true THEN
    RETURN jsonb_build_object('dossier_id', p_dossier_id);
  END IF;

  IF public.is_dossier_locked(v_dossier.etat, v_dossier.archived, v_dossier.statut_paiement, v_dossier.verrou_leve) THEN
    RAISE EXCEPTION 'GEOMAN_DOSSIER_LOCKED: Ce dossier est archivé et payé (verrouillé). Déverrouillez-le avec un motif pour le placer en corbeille.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_dossier.client_id IS NOT NULL THEN
    SELECT c.nom INTO v_client_nom FROM public.clients c WHERE c.id = v_dossier.client_id;
  END IF;
  v_client_nom := COALESCE(NULLIF(trim(coalesce(v_client_nom, '')), ''), NULLIF(trim(coalesce(v_dossier.nom, '')), ''));
  v_label      := v_dossier.id || CASE WHEN v_client_nom IS NOT NULL THEN ' · ' || v_client_nom ELSE '' END;

  PERFORM set_config('geoman.allow_trash_op', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.dossiers
  SET in_trash            = true,
      trashed_at          = now(),
      trashed_by          = v_actor_email,
      trashed_with_client = false
  WHERE id = p_dossier_id;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'dossier', v_dossier.id, v_dossier.client_id, v_label, 'trash', '[]'::jsonb, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object('dossier_id', p_dossier_id);
END;
$$;

REVOKE ALL ON FUNCTION public.trash_dossier(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.trash_dossier(TEXT) TO authenticated;

-- 6d. Restaurer un dossier individuel depuis la corbeille
CREATE OR REPLACE FUNCTION public.restore_dossier(p_dossier_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dossier        public.dossiers%ROWTYPE;
  v_parent_trashed BOOLEAN := false;
  v_client_nom     TEXT;
  v_label          TEXT;
  v_actor_id       UUID := auth.uid();
  v_actor_email    TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_dossier
  FROM public.dossiers
  WHERE id = p_dossier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_dossier.in_trash, false) = false THEN
    RETURN jsonb_build_object('dossier_id', p_dossier_id);
  END IF;

  IF v_dossier.client_id IS NOT NULL THEN
    SELECT c.nom, COALESCE(c.in_trash, false)
    INTO v_client_nom, v_parent_trashed
    FROM public.clients c
    WHERE c.id = v_dossier.client_id;

    IF v_parent_trashed THEN
      RAISE EXCEPTION 'GEOMAN_PARENT_CLIENT_IN_TRASH: Le client associé est dans la corbeille. Restaurez d''abord le client.'
        USING ERRCODE = 'P0001';
    END IF;
  END IF;

  v_client_nom := COALESCE(NULLIF(trim(coalesce(v_client_nom, '')), ''), NULLIF(trim(coalesce(v_dossier.nom, '')), ''));
  v_label      := v_dossier.id || CASE WHEN v_client_nom IS NOT NULL THEN ' · ' || v_client_nom ELSE '' END;

  PERFORM set_config('geoman.allow_trash_op', '1', true);
  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.dossiers
  SET in_trash            = false,
      trashed_at          = NULL,
      trashed_by          = NULL,
      trashed_with_client = false
  WHERE id = p_dossier_id;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'dossier', v_dossier.id, v_dossier.client_id, v_label, 'restore', '[]'::jsonb, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object('dossier_id', p_dossier_id);
END;
$$;

REVOKE ALL ON FUNCTION public.restore_dossier(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.restore_dossier(TEXT) TO authenticated;

-- 6e. Suppression définitive MANUELLE d'un client en corbeille (>= 30 jours + confirmation)
CREATE OR REPLACE FUNCTION public.purge_trashed_client(
  p_client_id UUID,
  p_confirm   BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_client        public.clients%ROWTYPE;
  v_dossiers_cnt  INTEGER := 0;
  v_actor_id      UUID := auth.uid();
  v_actor_email   TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
  v_changes       JSONB := '[]'::jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  IF p_confirm IS NOT TRUE THEN
    RAISE EXCEPTION 'GEOMAN_PURGE_CONFIRM_REQUIRED: Confirmation explicite requise.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_client
  FROM public.clients
  WHERE id = p_client_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Client introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_client.in_trash, false) = false THEN
    RAISE EXCEPTION 'GEOMAN_DIRECT_DELETE_BLOCKED: Ce client n''est pas dans la corbeille.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_client.trashed_at IS NULL OR v_client.trashed_at > now() - INTERVAL '30 days' THEN
    RAISE EXCEPTION 'GEOMAN_RETENTION_NOT_ELAPSED: Suppression définitive impossible avant 30 jours dans la corbeille.'
      USING ERRCODE = 'P0001';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.dossiers d
    WHERE d.client_id = p_client_id
      AND COALESCE(d.in_trash, false) = false
  ) THEN
    RAISE EXCEPTION 'GEOMAN_CLIENT_HAS_ACTIVE_DOSSIER: Ce client possède encore un dossier actif.'
      USING ERRCODE = 'P0001';
  END IF;

  PERFORM set_config('geoman.allow_purge_op', '1', true);
  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_client_audit', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  WITH purged_dossiers AS (
    DELETE FROM public.dossiers
    WHERE client_id = p_client_id
      AND COALESCE(in_trash, false) = true
      AND COALESCE(trashed_with_client, false) = true
      AND COALESCE(trashed_at, v_client.trashed_at) <= now() - INTERVAL '30 days'
    RETURNING id
  )
  SELECT COUNT(*)::INTEGER INTO v_dossiers_cnt FROM purged_dossiers;

  DELETE FROM public.clients WHERE id = p_client_id;

  IF v_client.numero IS NOT NULL THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'numero', 'before', v_client.numero, 'after', NULL));
  END IF;
  IF NULLIF(v_client.boite, 0) IS NOT NULL THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'boite', 'before', v_client.boite, 'after', NULL));
  END IF;
  IF NULLIF(trim(coalesce(v_client.code, '')), '') IS NOT NULL THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'code', 'before', trim(v_client.code), 'after', NULL));
  END IF;
  IF v_dossiers_cnt > 0 THEN
    v_changes := v_changes || jsonb_build_array(jsonb_build_object('field', 'dossiers_supprimes', 'before', v_dossiers_cnt, 'after', NULL));
  END IF;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'client', p_client_id::TEXT, p_client_id, v_client.nom, 'purge', v_changes, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object(
    'purged_client_id', p_client_id,
    'dossiers_purged',  v_dossiers_cnt
  );
END;
$$;

REVOKE ALL ON FUNCTION public.purge_trashed_client(UUID, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_trashed_client(UUID, BOOLEAN) TO authenticated;

-- 6f. Suppression définitive MANUELLE d'un dossier en corbeille (>= 30 jours + confirmation)
CREATE OR REPLACE FUNCTION public.purge_trashed_dossier(
  p_dossier_id TEXT,
  p_confirm    BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dossier     public.dossiers%ROWTYPE;
  v_client_nom  TEXT;
  v_label       TEXT;
  v_actor_id    UUID := auth.uid();
  v_actor_email TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  IF p_confirm IS NOT TRUE THEN
    RAISE EXCEPTION 'GEOMAN_PURGE_CONFIRM_REQUIRED: Confirmation explicite requise.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_dossier
  FROM public.dossiers
  WHERE id = p_dossier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_dossier.in_trash, false) = false THEN
    RAISE EXCEPTION 'GEOMAN_DIRECT_DELETE_BLOCKED: Ce dossier n''est pas dans la corbeille.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_dossier.trashed_at IS NULL OR v_dossier.trashed_at > now() - INTERVAL '30 days' THEN
    RAISE EXCEPTION 'GEOMAN_RETENTION_NOT_ELAPSED: Suppression définitive impossible avant 30 jours dans la corbeille.'
      USING ERRCODE = 'P0001';
  END IF;

  IF v_dossier.client_id IS NOT NULL THEN
    SELECT c.nom INTO v_client_nom FROM public.clients c WHERE c.id = v_dossier.client_id;
  END IF;
  v_client_nom := COALESCE(NULLIF(trim(coalesce(v_client_nom, '')), ''), NULLIF(trim(coalesce(v_dossier.nom, '')), ''));
  v_label      := v_dossier.id || CASE WHEN v_client_nom IS NOT NULL THEN ' · ' || v_client_nom ELSE '' END;

  PERFORM set_config('geoman.allow_purge_op', '1', true);
  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  DELETE FROM public.dossiers WHERE id = p_dossier_id;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'dossier', v_dossier.id, v_dossier.client_id, v_label, 'purge', '[]'::jsonb, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object('purged_dossier_id', p_dossier_id);
END;
$$;

REVOKE ALL ON FUNCTION public.purge_trashed_dossier(TEXT, BOOLEAN) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_trashed_dossier(TEXT, BOOLEAN) TO authenticated;

-- 6g. Déverrouiller un dossier terminé & payé (Admin uniquement, motif obligatoire, tracé dans l'audit)
CREATE OR REPLACE FUNCTION public.unlock_dossier(
  p_dossier_id TEXT,
  p_reason     TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dossier     public.dossiers%ROWTYPE;
  v_reason      TEXT;
  v_client_nom  TEXT;
  v_label       TEXT;
  v_now         TIMESTAMPTZ := now();
  v_actor_id    UUID := auth.uid();
  v_actor_email TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  v_reason := NULLIF(trim(coalesce(p_reason, '')), '');
  IF v_reason IS NULL OR length(v_reason) < 3 THEN
    RAISE EXCEPTION 'GEOMAN_UNLOCK_REASON_REQUIRED: Indiquez un motif d''au moins 3 caractères.'
      USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_dossier
  FROM public.dossiers
  WHERE id = p_dossier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_dossier.in_trash, false) = true THEN
    RAISE EXCEPTION 'GEOMAN_IN_TRASH_READONLY: Restaurez ce dossier depuis la corbeille avant de le déverrouiller.'
      USING ERRCODE = 'P0001';
  END IF;

  IF NOT public.is_dossier_locked(v_dossier.etat, v_dossier.archived, v_dossier.statut_paiement, v_dossier.verrou_leve) THEN
    RETURN jsonb_build_object(
      'dossier_id',    v_dossier.id,
      'unlocked_at',   v_dossier.unlocked_at,
      'unlocked_by',   v_dossier.unlocked_by,
      'unlock_reason', v_dossier.unlock_reason
    );
  END IF;

  IF v_dossier.client_id IS NOT NULL THEN
    SELECT c.nom INTO v_client_nom FROM public.clients c WHERE c.id = v_dossier.client_id;
  END IF;
  v_client_nom := COALESCE(NULLIF(trim(coalesce(v_client_nom, '')), ''), NULLIF(trim(coalesce(v_dossier.nom, '')), ''));
  v_label      := v_dossier.id || CASE WHEN v_client_nom IS NOT NULL THEN ' · ' || v_client_nom ELSE '' END;

  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.dossiers
  SET verrou_leve   = true,
      unlocked_at   = v_now,
      unlocked_by   = v_actor_email,
      unlock_reason = v_reason
  WHERE id = p_dossier_id;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, reason, actor_id, actor_email
  ) VALUES (
    'dossier', v_dossier.id, v_dossier.client_id, v_label, 'unlock', '[]'::jsonb, v_reason, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object(
    'dossier_id',    v_dossier.id,
    'unlocked_at',   v_now,
    'unlocked_by',   v_actor_email,
    'unlock_reason', v_reason
  );
END;
$$;

REVOKE ALL ON FUNCTION public.unlock_dossier(TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.unlock_dossier(TEXT, TEXT) TO authenticated;

-- 6h. Reverrouiller manuellement un dossier déverrouillé (toujours Archivé + Payé)
CREATE OR REPLACE FUNCTION public.relock_dossier(p_dossier_id TEXT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_dossier     public.dossiers%ROWTYPE;
  v_client_nom  TEXT;
  v_label       TEXT;
  v_actor_id    UUID := auth.uid();
  v_actor_email TEXT := NULLIF(trim(coalesce(auth.jwt() ->> 'email', '')), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_dossier
  FROM public.dossiers
  WHERE id = p_dossier_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Dossier introuvable.' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_dossier.in_trash, false) = true THEN
    RAISE EXCEPTION 'GEOMAN_IN_TRASH_READONLY: Ce dossier est dans la corbeille.'
      USING ERRCODE = 'P0001';
  END IF;

  IF NOT (
    public.is_dossier_completed_and_paid(v_dossier.etat, v_dossier.archived, v_dossier.statut_paiement)
    AND COALESCE(v_dossier.verrou_leve, false) = true
  ) THEN
    RETURN jsonb_build_object('dossier_id', v_dossier.id);
  END IF;

  IF v_dossier.client_id IS NOT NULL THEN
    SELECT c.nom INTO v_client_nom FROM public.clients c WHERE c.id = v_dossier.client_id;
  END IF;
  v_client_nom := COALESCE(NULLIF(trim(coalesce(v_client_nom, '')), ''), NULLIF(trim(coalesce(v_dossier.nom, '')), ''));
  v_label      := v_dossier.id || CASE WHEN v_client_nom IS NOT NULL THEN ' · ' || v_client_nom ELSE '' END;

  PERFORM set_config('geoman.allow_locked_op', '1', true);
  PERFORM set_config('geoman.skip_dossier_audit', '1', true);

  UPDATE public.dossiers
  SET verrou_leve   = false,
      unlocked_at   = NULL,
      unlocked_by   = NULL,
      unlock_reason = NULL
  WHERE id = p_dossier_id;

  INSERT INTO public.geoman_audit_log (
    entity_type, entity_id, client_id, entity_label, action, changes, actor_id, actor_email
  ) VALUES (
    'dossier', v_dossier.id, v_dossier.client_id, v_label, 'relock', '[]'::jsonb, v_actor_id, v_actor_email
  );

  RETURN jsonb_build_object('dossier_id', v_dossier.id);
END;
$$;

REVOKE ALL ON FUNCTION public.relock_dossier(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.relock_dossier(TEXT) TO authenticated;

-- 6i. Contenu de la corbeille (Admin uniquement)
CREATE OR REPLACE FUNCTION public.list_trash()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_clients  JSONB;
  v_dossiers JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  WITH trashed_clients AS (
    SELECT
      c.id,
      c.nom,
      c.numero,
      c.boite,
      c.code,
      c.adresse,
      c.trashed_at,
      c.trashed_by,
      (
        SELECT COUNT(*)::INTEGER
        FROM public.dossiers d
        WHERE d.client_id = c.id
          AND COALESCE(d.in_trash, false) = true
          AND COALESCE(d.trashed_with_client, false) = true
      ) AS dossiers_count,
      (c.trashed_at IS NOT NULL AND c.trashed_at <= now() - INTERVAL '30 days') AS can_purge,
      CASE
        WHEN c.trashed_at IS NULL THEN 0
        ELSE GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - c.trashed_at)) / 86400)::INTEGER)
      END AS days_in_trash,
      CASE
        WHEN c.trashed_at IS NULL THEN 30
        WHEN c.trashed_at <= now() - INTERVAL '30 days' THEN 0
        ELSE GREATEST(1, CEIL(EXTRACT(EPOCH FROM ((c.trashed_at + INTERVAL '30 days') - now())) / 86400)::INTEGER)
      END AS days_remaining
    FROM public.clients c
    WHERE COALESCE(c.in_trash, false) = true
    ORDER BY c.trashed_at DESC NULLS LAST, c.nom ASC
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',             tc.id,
        'nom',            tc.nom,
        'numero',         tc.numero,
        'boite',          tc.boite,
        'code',           tc.code,
        'adresse',        tc.adresse,
        'trashed_at',     tc.trashed_at,
        'trashed_by',     tc.trashed_by,
        'dossiers_count', tc.dossiers_count,
        'can_purge',      tc.can_purge,
        'days_in_trash',  tc.days_in_trash,
        'days_remaining', tc.days_remaining
      )
      ORDER BY tc.trashed_at DESC NULLS LAST, tc.nom ASC
    ),
    '[]'::jsonb
  )
  INTO v_clients
  FROM trashed_clients tc;

  WITH trashed_dossiers AS (
    SELECT
      d.id,
      d.client_id,
      COALESCE(c.nom, d.nom) AS client_nom,
      COALESCE(c.in_trash, false) AS parent_in_trash,
      d.etat,
      COALESCE(d.archived, false) AS archived,
      d.statut_paiement,
      d.date_depot,
      d.observations,
      d.trashed_at,
      d.trashed_by,
      (d.trashed_at IS NOT NULL AND d.trashed_at <= now() - INTERVAL '30 days') AS can_purge,
      CASE
        WHEN d.trashed_at IS NULL THEN 0
        ELSE GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - d.trashed_at)) / 86400)::INTEGER)
      END AS days_in_trash,
      CASE
        WHEN d.trashed_at IS NULL THEN 30
        WHEN d.trashed_at <= now() - INTERVAL '30 days' THEN 0
        ELSE GREATEST(1, CEIL(EXTRACT(EPOCH FROM ((d.trashed_at + INTERVAL '30 days') - now())) / 86400)::INTEGER)
      END AS days_remaining
    FROM public.dossiers d
    LEFT JOIN public.clients c ON c.id = d.client_id
    WHERE COALESCE(d.in_trash, false) = true
      AND COALESCE(d.trashed_with_client, false) = false
    ORDER BY d.trashed_at DESC NULLS LAST, d.id ASC
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',              td.id,
        'client_id',       td.client_id,
        'client_nom',      td.client_nom,
        'parent_in_trash', td.parent_in_trash,
        'etat',            td.etat,
        'archived',        td.archived,
        'statut_paiement', td.statut_paiement,
        'date_depot',      td.date_depot,
        'observations',    td.observations,
        'trashed_at',      td.trashed_at,
        'trashed_by',      td.trashed_by,
        'can_purge',       td.can_purge,
        'days_in_trash',   td.days_in_trash,
        'days_remaining',  td.days_remaining
      )
      ORDER BY td.trashed_at DESC NULLS LAST, td.id ASC
    ),
    '[]'::jsonb
  )
  INTO v_dossiers
  FROM trashed_dossiers td;

  RETURN jsonb_build_object(
    'retention_days', 30,
    'clients',        v_clients,
    'dossiers',       v_dossiers
  );
END;
$$;

REVOKE ALL ON FUNCTION public.list_trash() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_trash() TO authenticated;

-- 6j. Journal d'audit d'un client (Admin uniquement)
CREATE OR REPLACE FUNCTION public.get_client_audit_log(
  p_client_id UUID,
  p_limit     INTEGER DEFAULT 30
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_limit  INTEGER;
  v_items  JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  IF p_client_id IS NULL THEN
    RETURN '[]'::jsonb;
  END IF;

  v_limit := LEAST(GREATEST(COALESCE(p_limit, 30), 1), 100);

  WITH recent AS (
    SELECT
      l.id,
      l.entity_type,
      l.entity_id,
      l.client_id,
      l.entity_label,
      l.action,
      l.changes,
      l.reason,
      l.actor_email,
      l.created_at
    FROM public.geoman_audit_log l
    WHERE l.client_id = p_client_id
       OR (l.entity_type = 'client' AND l.entity_id = p_client_id::TEXT)
    ORDER BY l.created_at DESC, l.id DESC
    LIMIT v_limit
  )
  SELECT COALESCE(
    jsonb_agg(
      jsonb_build_object(
        'id',           r.id,
        'entity_type',  r.entity_type,
        'entity_id',    r.entity_id,
        'client_id',    r.client_id,
        'entity_label', r.entity_label,
        'action',       r.action,
        'changes',      r.changes,
        'reason',       r.reason,
        'actor_email',  r.actor_email,
        'created_at',   r.created_at
      )
      ORDER BY r.created_at DESC, r.id DESC
    ),
    '[]'::jsonb
  )
  INTO v_items
  FROM recent r;

  RETURN v_items;
END;
$$;

REVOKE ALL ON FUNCTION public.get_client_audit_log(UUID, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_client_audit_log(UUID, INTEGER) TO authenticated;

-- 6k. Journal d'audit global du bureau (Admin uniquement, filtrable et paginé)
CREATE OR REPLACE FUNCTION public.get_audit_log(
  p_action      TEXT    DEFAULT 'all',
  p_entity_type TEXT    DEFAULT 'all',
  p_query       TEXT    DEFAULT '',
  p_limit       INTEGER DEFAULT 40,
  p_offset      INTEGER DEFAULT 0
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_action      TEXT;
  v_entity_type TEXT;
  v_norm_query  TEXT;
  v_terms       TEXT[];
  v_limit       INTEGER;
  v_offset      INTEGER;
  v_result      JSONB;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Admin required' USING ERRCODE = '42501';
  END IF;

  v_action := CASE
    WHEN p_action IN ('create', 'update', 'trash', 'restore', 'purge', 'unlock', 'relock') THEN p_action
    ELSE 'all'
  END;
  v_entity_type := CASE
    WHEN p_entity_type IN ('client', 'dossier') THEN p_entity_type
    ELSE 'all'
  END;
  v_norm_query := public.geoman_norm(p_query);
  v_terms := CASE
    WHEN v_norm_query = '' THEN ARRAY[]::TEXT[]
    ELSE regexp_split_to_array(v_norm_query, '\s+')
  END;
  v_limit  := LEAST(GREATEST(COALESCE(p_limit, 40), 1), 100);
  v_offset := GREATEST(COALESCE(p_offset, 0), 0);

  WITH filtered AS (
    SELECT
      l.id,
      l.entity_type,
      l.entity_id,
      l.client_id,
      l.entity_label,
      l.action,
      l.changes,
      l.reason,
      l.actor_email,
      l.created_at,
      (c.id IS NOT NULL AND COALESCE(c.in_trash, false) = false) AS client_active,
      (c.id IS NOT NULL AND COALESCE(c.in_trash, false) = true)  AS client_in_trash
    FROM public.geoman_audit_log l
    LEFT JOIN public.clients c ON c.id = l.client_id
    WHERE (v_action = 'all' OR l.action = v_action)
      AND (v_entity_type = 'all' OR l.entity_type = v_entity_type)
      AND (
        cardinality(v_terms) = 0
        OR NOT EXISTS (
          SELECT 1
          FROM unnest(v_terms) AS term
          WHERE strpos(
            public.geoman_norm(
              coalesce(l.entity_label, '') || ' ' ||
              coalesce(l.entity_id, '') || ' ' ||
              coalesce(l.actor_email, '') || ' ' ||
              coalesce(l.reason, '')
            ),
            term
          ) = 0
        )
      )
  ),
  ordered AS (
    SELECT
      f.*,
      ROW_NUMBER() OVER (ORDER BY f.created_at DESC, f.id DESC) AS rn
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
            'id',              p.id,
            'entity_type',     p.entity_type,
            'entity_id',       p.entity_id,
            'client_id',       p.client_id,
            'entity_label',    p.entity_label,
            'action',          p.action,
            'changes',         p.changes,
            'reason',          p.reason,
            'actor_email',     p.actor_email,
            'created_at',      p.created_at,
            'client_active',   p.client_active,
            'client_in_trash', p.client_in_trash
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

REVOKE ALL ON FUNCTION public.get_audit_log(TEXT, TEXT, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_audit_log(TEXT, TEXT, TEXT, INTEGER, INTEGER) TO authenticated;

COMMIT;

-- Vérification rapide après exécution
SELECT
  'v12 done' AS status,
  30 AS retention_jours,
  (SELECT COUNT(*) FROM public.clients WHERE COALESCE(in_trash, false) = false) AS clients_actifs,
  (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false) AS dossiers_actifs,
  (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = false AND public.is_dossier_locked(etat, archived, statut_paiement, verrou_leve)) AS dossiers_verrouilles,
  (SELECT COUNT(*) FROM public.clients WHERE COALESCE(in_trash, false) = true) AS clients_corbeille,
  (SELECT COUNT(*) FROM public.dossiers WHERE COALESCE(in_trash, false) = true) AS dossiers_corbeille;
