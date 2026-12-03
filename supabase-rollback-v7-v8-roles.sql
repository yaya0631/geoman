-- GeoMan — Script d'annulation (Rollback) pour v7 / v8
--
-- À exécuter dans Supabase SQL Editor uniquement si vous souhaitez revenir aux règles
-- précédentes (tous les comptes connectés ont à nouveau accès aux tables comme en v5/v6).
--   • Aucune donnée n'est supprimée (clients, dossiers, mouvements, user_roles sont conservés).
--   • L'accès anonyme reste STRICTEMENT DÉSACTIVÉ.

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

      FOR p IN
        SELECT policyname
        FROM pg_policies
        WHERE schemaname = 'public' AND tablename = t
      LOOP
        EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', p.policyname, t);
      END LOOP;

      EXECUTE format(
        'CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (true) WITH CHECK (true)',
        'auth_all_' || t,
        t
      );
    END IF;
  END LOOP;
END $$;

-- Rétablir les politiques Storage v5 (utilisateurs connectés)
DROP POLICY IF EXISTS "storage_admin_select"  ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_insert"  ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_update"  ON storage.objects;
DROP POLICY IF EXISTS "storage_admin_delete"  ON storage.objects;
DROP POLICY IF EXISTS "storage_select_authed" ON storage.objects;
DROP POLICY IF EXISTS "storage_insert_authed" ON storage.objects;
DROP POLICY IF EXISTS "storage_delete_authed" ON storage.objects;

CREATE POLICY "storage_select_authed" ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'dossiers');

CREATE POLICY "storage_insert_authed" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'dossiers' AND (storage.foldername(name))[1] IS NOT NULL);

CREATE POLICY "storage_delete_authed" ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'dossiers' AND (storage.foldername(name))[1] IS NOT NULL);

-- Vérification
SELECT tablename, policyname, roles, cmd
FROM pg_policies
WHERE schemaname = 'public'
ORDER BY tablename, policyname;
