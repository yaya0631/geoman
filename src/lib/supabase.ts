import { createClient } from '@supabase/supabase-js'

const supabaseUrl = import.meta.env.VITE_SUPABASE_URL || ''
const supabaseAnonKey = import.meta.env.VITE_SUPABASE_ANON_KEY || ''

export const supabase = createClient(supabaseUrl, supabaseAnonKey)

export type Client = {
  id: string
  nom: string
  telephone: string | null
  adresse: string | null
  coordonnees: string | null
  observation: string | null
  code: string | null
  numero: number | null
  boite: number | null
  date_archivage: string | null
  en_archive: boolean
  created_at: string
}

export type Mouvement = {
  id: string
  client_id: string
  type: 'sortie' | 'retour'
  motif: string | null
  par: string | null
  created_at: string
}

export const CLIENT_COLS = 'id, nom, telephone, adresse, coordonnees, observation, code, numero, boite, date_archivage, en_archive, created_at'

export type Dossier = {
  id: string
  client_id?: string | null
  nom: string
  endroit: string | null
  etat: string
  observations: string | null
  archived: boolean
  created_at: string
}

export type Statut = 'actif' | 'instance' | 'archive'

export type ClientListItem = Client & {
  statut: Statut | null
  dossiers_count: number
  sorti_le: string | null
  jours_sorti: number | null
  en_retard: boolean
}

export type ClientDetailData = ClientListItem & {
  dossiers: Dossier[]
}

export type ClientsSearchPage = {
  total: number
  items: ClientListItem[]
}

export type ClientsStats = {
  total_clients: number
  total_dossiers: number
  count_actif: number
  count_instance: number
  count_archive: number
  count_sortis: number
  count_en_retard: number
}

export type BoxSummary = {
  boite: number | null
  count: number
  out_count: number
  min_numero: number | null
  max_numero: number | null
}

export type BoxesSummaryData = {
  boxes: BoxSummary[]
  free_numbers: {
    total: number
    label: string
  }
}

export type AdminSuggestions = {
  motifs: string[]
  objets: string[]
}

export type NextClientSuggestion = {
  next_numero: number
  suggested_boite: number | null
}

export type ClientFormCheck = {
  boite_suggeree: number | null
  numero_pris: { id: string; nom: string } | null
  code_pris: { id: string; nom: string } | null
  similar: { id: string; nom: string; adresse: string | null }[]
}

export function statutOf(d: Pick<Dossier, 'etat' | 'archived'>): Statut {
  if (d.archived || d.etat === 'Termine') return 'archive'
  if (d.etat === 'En attente') return 'instance'
  return 'actif'
}

export const STATUT_LABEL: Record<Statut, string> = {
  actif: 'En cours',
  instance: 'En instance',
  archive: 'Archivé',
}
