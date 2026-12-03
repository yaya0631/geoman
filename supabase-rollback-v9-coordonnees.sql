-- GeoMan — Script d'annulation (Rollback) pour v9
--
-- Rétablit la signature v7 de get_clients_readonly() sans supprimer la colonne
-- clients.coordonnees, afin qu'aucune coordonnée déjà saisie ne soit perdue.

BEGIN;

DROP FUNCTION IF EXISTS public.get_clients_readonly();

CREATE FUNCTION public.get_clients_readonly()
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

COMMIT;
