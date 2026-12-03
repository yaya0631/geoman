-- GeoMan v9 — Champ « coordonnees » (GPS ou lien Maps) pour le bouton Carte
--
-- À exécuter dans Supabase SQL Editor AVANT de fusionner la PR correspondante.
--   • 100 % additif et rétrocompatible avec l'application actuellement en ligne.
--   • Ré-exécutable sans erreur (idempotent).
--   • Met à jour get_clients_readonly() de façon atomique afin que le bouton Carte
--     des comptes Lecture seule utilise aussi les coordonnées (toujours sans notes internes).
--
-- Annulation : exécuter supabase-rollback-v9-coordonnees.sql (aucune donnée supprimée).

BEGIN;

ALTER TABLE public.clients
  ADD COLUMN IF NOT EXISTS coordonnees TEXT;

DROP FUNCTION IF EXISTS public.get_clients_readonly();

CREATE FUNCTION public.get_clients_readonly()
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

COMMIT;
