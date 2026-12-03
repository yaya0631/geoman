-- GeoMan v7 — Mise en place des rôles (Admin / Lecture seule) — ÉTAPE PRÉPARATOIRE SÛRE
--
-- Ce script est 100 % ADDITIF et RÉ-EXÉCUTABLE (idempotent) :
--   • Il crée la table public.user_roles et les fonctions de lecture sécurisées.
--   • Il NE verrouille encore aucune table existante : personne ne peut être bloqué.
--   • Après l'avoir exécuté et ajouté vos 4 emails administrateurs ci-dessous,
--     connectez-vous en fenêtre privée pour vérifier que le badge « Admin » apparaît,
--     puis seulement ensuite exécutez supabase-migration-v8-lock-rls.sql.

-- ═══ 1. Table des rôles utilisateurs ═══

CREATE TABLE IF NOT EXISTS public.user_roles (
  user_id    UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role       TEXT NOT NULL DEFAULT 'reader' CHECK (role IN ('admin', 'reader')),
  note       TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_user_roles_role ON public.user_roles(role);

CREATE OR REPLACE FUNCTION public.update_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS set_updated_at ON public.user_roles;
CREATE TRIGGER set_updated_at
  BEFORE UPDATE ON public.user_roles
  FOR EACH ROW EXECUTE FUNCTION public.update_updated_at();

ALTER TABLE public.user_roles ENABLE ROW LEVEL SECURITY;

-- ═══ 2. Fonctions de vérification de rôle (exécutées côté base de données) ═══

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.user_roles
    WHERE user_id = auth.uid()
      AND role = 'admin'
  );
$$;

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;

-- Tout compte connecté non présent comme 'admin' est automatiquement 'reader' (lecture seule)
CREATE OR REPLACE FUNCTION public.get_my_role()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(
    (SELECT role FROM public.user_roles WHERE user_id = auth.uid()),
    'reader'
  );
$$;

REVOKE ALL ON FUNCTION public.get_my_role() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_role() TO authenticated;

-- Politique RLS sur user_roles :
--   • Chaque utilisateur ne peut lire que son propre rôle (les admins peuvent voir toute la liste).
--   • Aucune politique INSERT / UPDATE / DELETE pour les comptes navigateur :
--     personne ne peut s'auto-promouvoir admin depuis le site web.
DROP POLICY IF EXISTS "user_roles_select_own_or_admin" ON public.user_roles;
CREATE POLICY "user_roles_select_own_or_admin" ON public.user_roles
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin());

-- ═══ 3. Fonctions de lecture seule pour les utilisateurs réguliers ═══
-- Exposent UNIQUEMENT les champs autorisés (aucune note interne, aucun montant/paiement).

CREATE OR REPLACE FUNCTION public.get_clients_readonly()
RETURNS TABLE (
  id             UUID,
  nom            TEXT,
  telephone      TEXT,
  adresse        TEXT,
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

-- ═══ 4. Étape suivante (à exécuter juste après en remplaçant par vos vrais emails admin) ═══
--
-- INSERT INTO public.user_roles (user_id, role, note)
-- SELECT id, 'admin', 'Administrateur Geoman'
-- FROM auth.users
-- WHERE lower(email) IN (
--   'admin1@exemple.com',
--   'admin2@exemple.com',
--   'admin3@exemple.com',
--   'admin4@exemple.com'
-- )
-- ON CONFLICT (user_id) DO UPDATE SET role = 'admin', updated_at = now();
--
-- -- Vérification : doit afficher vos comptes admin
-- SELECT u.email, r.role, r.created_at
-- FROM public.user_roles r
-- JOIN auth.users u ON u.id = r.user_id
-- ORDER BY r.role, u.email;
