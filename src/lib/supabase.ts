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
  is_locked?: boolean
  verrou_leve?: boolean
  unlocked_at?: string | null
  unlocked_by?: string | null
  unlock_reason?: string | null
  created_at: string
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
  trash_clients_count?: number
  trash_dossiers_count?: number
  trash_total_count?: number
  unlinked_dossiers_count?: number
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
  numero_pris: { id: string; nom: string; in_trash?: boolean } | null
  code_pris: { id: string; nom: string; in_trash?: boolean } | null
  similar: { id: string; nom: string; adresse: string | null }[]
}

export type TrashedClient = {
  id: string
  nom: string
  numero: number | null
  boite: number | null
  code: string | null
  adresse: string | null
  trashed_at: string | null
  trashed_by: string | null
  dossiers_count: number
  can_purge: boolean
  days_in_trash: number
  days_remaining: number
}

export type TrashedDossier = {
  id: string
  client_id: string | null
  client_nom: string | null
  parent_in_trash: boolean
  etat: string
  archived: boolean
  statut_paiement: StatutPaiement | null
  date_depot: string | null
  observations: string | null
  trashed_at: string | null
  trashed_by: string | null
  can_purge: boolean
  days_in_trash: number
  days_remaining: number
}

export type TrashListData = {
  retention_days: number
  clients: TrashedClient[]
  dossiers: TrashedDossier[]
}

export type AuditAction = 'create' | 'update' | 'trash' | 'restore' | 'purge' | 'unlock' | 'relock'
export type AuditEntityType = 'client' | 'dossier'

export type AuditChange = {
  field: string
  before: string | number | boolean | null
  after: string | number | boolean | null
}

export type AuditLogItem = {
  id: string
  entity_type: AuditEntityType
  entity_id: string
  client_id: string | null
  entity_label: string | null
  action: AuditAction
  changes: AuditChange[]
  reason: string | null
  actor_email: string | null
  created_at: string
  client_active?: boolean
  client_in_trash?: boolean
}

export type AuditLogPage = {
  total: number
  items: AuditLogItem[]
}


export type UnlinkedClientCandidate = {
  id: string
  nom: string
  numero: number | null
  boite: number | null
  code: string | null
  adresse: string | null
  exact_match?: boolean
}

export type UnlinkedDossierItem = {
  id: string
  nom: string
  endroit: string | null
  etat: string
  archived: boolean
  statut_paiement: StatutPaiement | null
  date_depot: string | null
  observations: string | null
  is_locked: boolean
  created_at: string
  suggestions: UnlinkedClientCandidate[]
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
  acompte: 'Acompte 50 %',
  paye: 'Payé',
}
