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
  pris_par: string | null
  motif: string | null
  par: string | null
  created_at: string
}

export const CLIENT_COLS = 'id, nom, telephone, adresse, coordonnees, observation, code, numero, boite, date_archivage, en_archive, created_at'

export type Statut = 'actif' | 'instance' | 'archive'
export type StatutPaiement = 'non_paye' | 'acompte' | 'paye'

export type Dossier = {
  id: string
  client_id?: string | null
  nom: string
  endroit: string | null
  etat: string
  observations: string | null
  archived: boolean
  date_depot?: string | null
  statut_paiement?: StatutPaiement | null
  locked?: boolean
  created_at: string
}

export type TrashItem = {
  type: 'client' | 'dossier'
  id: string
  label: string
  detail: string | null
  deleted_at: string
  eligible_at: string
  can_purge: boolean
  dossiers_count: number
}

export type TrashData = {
  retention_days: number
  items: TrashItem[]
}

export type AuditEntry = {
  id: string
  action: 'modification' | 'corbeille' | 'restauration' | 'suppression_definitive'
  before_data: Record<string, unknown> | null
  after_data: Record<string, unknown> | null
  actor_email: string | null
  created_at: string
  entity_type?: 'client' | 'dossier'
  entity_id?: string
}

export type ClientListItem = Client & {
  statut: Statut | null
  dossiers_count: number
  sorti_le: string | null
  sorti_pris_par: string | null
  impayes_1m_count: number
  impayes_3m_count: number
  oldest_unpaid_depot: string | null
  oldest_unpaid_days: number | null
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
  count_impayes_1m: number
  count_impayes_dossiers_1m: number
  count_impayes_3m: number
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
  emprunteurs: string[]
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

export const PAIEMENT_LABEL: Record<StatutPaiement, string> = {
  non_paye: 'Non payé',
  acompte: 'Acompte 50 %',
  paye: 'Payé',
}
