-- GeoMan v8 — Verrouillage des permissions en base (Admin uniquement sur les tables brutes)
--
-- À exécuter UNIQUEMENT APRÈS :
--   1. Avoir exporté et vérifié vos 3 fichiers CSV de sauvegarde.
--   2. Avoir exécuté supabase-migration-v7-roles-setup.sql.
--   3. Avoir inscrit vos comptes administrateurs dans public.user_roles.
--   4. Avoir testé la connexion Admin en fenêtre privée et vu le badge « Admin ».
--
-- Ce que fait ce script :
--   • Refuse automatiquement de s'exécuter s'il n'y a aucun admin dans public.user_roles.
--   • Verrouille les 17 tables applicatives + le bucket Storage « dossiers » aux seuls admins.
--   • Les utilisateurs réguliers (lecture seule) continuent de consulter uniquement les champs
--     autorisés via get_clients_readonly() et get_dossiers_readonly() (aucune écriture,
--     aucune note interne, aucun champ financier).
--
-- Annulation : exécuter supabase-rollback-v7-v8-roles.sql (aucune donnée supprimée).

-- ═══ 1. Garde-fou anti-blocage ═══

DO $$
BEGIN
  IF to_regclass('public.user_roles') IS NULL
     OR to_regprocedure('public.is_admin()') IS NULL
     OR to_regprocedure('public.get_clients_readonly()') IS NULL
     OR to_regprocedure('public.get_dossiers_readonly()') IS NULL THEN
    RAISE EXCEPTION 'Exécutez d''abord supabase-migration-v7-roles-setup.sql avant ce script.';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.user_roles WHERE role = 'admin') THEN
    RAISE EXCEPTION 'Sécurité anti-blocage : aucun administrateur trouvé dans public.user_roles. Ajoutez au moins un compte admin et vérifiez votre connexion en fenêtre privée avant de verrouiller.';
  END IF;
END $$;

-- ═══ 2. Verrouillage RLS des 17 tables applicatives (admins uniquement) ═══

DO $$
DECLARE
  t TEXT;
  p RECORD;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'clients',
    'dossiers',
    'client_mouvements',
    'paiements',
    'fichiers',
    'historique',
    'taches',
    'evenements',
    'courriers_modeles',
    'courriers_envoyes',
    'contacts_administrations',
    'journal_bureau',
    'parametres_bureau',
    'documents_bureau',
    'devis',
    'factures',
    'reglements'
  ] LOOP
    IF to_regclass(format('public.%I', t)) IS NOT NULL THEN
      EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);

      -- Supprime toute politique existante (anon ou authenticated trop large)
      FOR p IN
        SELECT policyname
        FROM pg_policies
        WHERE schemaname = 'public' AND tablename = t
      LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', p.policyname, t);
      END LOOP;

      -- Accès complet réservé strictement aux comptes admin
      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin())',
        'admin_all_' || t,
        t
      );
    END IF;
  END LOOP;
END $$;

-- ═══ 3. Verrouillage du stockage (bucket « dossiers » réservé aux admins) ═══

DROP POLICY IF EXISTS "anon_storage_select"   ON storage.objects;
DROP POLICY IF EXISTS "anon_storage_insert"   ON storage.objects;
DROP POLICY IF EXISTS "auth_storage_select"   ON storage.objects;
DROP POLICY IF EXISTS "auth_storage_insert"   ON storage.objects;
DROP POLICY IF EXISTS "auth_storage_delete"   ON storage.objects;
DROP POLICY IF EXISTS "storage_select_authed" ON storage.objects;
DROP POLICY IF EXISTS "storage_insert_authed" ON storage.objects;
DROP POLICY IF EXISTS "storage_delete_authed" ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_select"  ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_insert"  ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_update"  ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_delete"  ON storage.objects;

CREATE POLICY "storage_admin_select" ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'dossiers' AND public.is_admin());

CREATE POLICY "storage_admin_insert" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'dossiers'
    AND (storage.foldername(name))[1] IS NOT NULL
    AND public.is_admin()
  );

CREATE POLICY "storage_admin_update" ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'dossiers' AND public.is_admin())
  WITH CHECK (
    bucket_id = 'dossiers'
    AND (storage.foldername(name))[1] IS NOT NULL
    AND public.is_admin()
  );

CREATE POLICY "storage_admin_delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'dossiers'
    AND (storage.foldername(name))[1] IS NOT NULL
    AND public.is_admin()
  );

-- ═══ 4. Vérification immédiate des politiques actives ═══

SELECT tablename, policyname, roles, cmd, qual
FROM pg_policies
WHERE schemaname = 'public'
ORDER BY tablename, policyname;
