import { keepPreviousData, useInfiniteQuery, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import {
  supabase,
  CLIENT_COLS,
  type AdminSuggestions,
  type AuditEntry,
  type BoxesSummaryData,
  type Client,
  type ClientDetailData,
  type ClientFormCheck,
  type ClientsSearchPage,
  type ClientsStats,
  type Dossier,
  type Mouvement,
  type NextClientSuggestion,
  type StatutPaiement,
  type TrashData,
} from '@/lib/supabase'
import { toAppError } from '@/lib/errors'
import type { UserRole } from '@/hooks/useRole'

const CLIENTS_SEARCH = ['clients-search']
const CLIENTS_STATS = ['clients-stats']
const CLIENT_DETAIL = ['client-detail']
const BOXES_SUMMARY = ['boxes-summary']
const ADMIN_SUGGESTIONS = ['admin-suggestions']
const NEXT_CLIENT = ['next-client-suggestion']
const CLIENT_FORM_CHECK = ['client-form-check']
const MOUVEMENTS = ['mouvements']
const TRASH = ['trash']
const AUDIT = ['audit']

export const PAGE_SIZE = 60

export type ClientsSearchParams = {
  query: string
  filtre: 'tous' | 'actif' | 'instance' | 'archive'
  lieu: 'tous' | 'in' | 'out'
  impayesOnly: boolean
  boite: number | 'none' | null
  tri: 'numero' | 'boite' | 'nom' | 'adresse' | 'recent'
}

export function useClientsStats(role: UserRole | null) {
  return useQuery<ClientsStats>({
    queryKey: [...CLIENTS_STATS, role],
    enabled: role !== null,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_clients_stats')
      if (error) throw toAppError(error, 'Impossible de charger les compteurs.')
      return data as ClientsStats
    },
  })
}

export function useClientsSearch(role: UserRole | null, params: ClientsSearchParams, enabled = true) {
  return useInfiniteQuery<ClientsSearchPage>({
    queryKey: [...CLIENTS_SEARCH, role, params],
    enabled: role !== null && enabled,
    initialPageParam: 0,
    placeholderData: keepPreviousData,
    queryFn: async ({ pageParam }) => {
      const boiteMode = params.boite === null ? 'all' : params.boite === 'none' ? 'none' : 'box'
      const boiteValue = typeof params.boite === 'number' ? params.boite : null
      const { data, error } = await supabase.rpc('search_clients', {
        p_query: params.query,
        p_filtre: params.filtre,
        p_lieu: params.lieu,
        p_retard_only: false,
        p_boite_mode: boiteMode,
        p_boite: boiteValue,
        p_tri: params.tri,
        p_limit: PAGE_SIZE,
        p_offset: pageParam as number,
        p_impayes_only: params.impayesOnly,
      })
      if (error) throw toAppError(error, 'Impossible de charger les clients.')
      return (data ?? { total: 0, items: [] }) as ClientsSearchPage
    },
    getNextPageParam: (lastPage, allPages) => {
      const loaded = allPages.reduce((sum, page) => sum + page.items.length, 0)
      return loaded < lastPage.total ? loaded : undefined
    },
  })
}

export function useClientDetail(clientId: string | null, role: UserRole | null) {
  return useQuery<ClientDetailData | null>({
    queryKey: [...CLIENT_DETAIL, role, clientId],
    enabled: role !== null && !!clientId,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_client_detail', { p_client_id: clientId })
      if (error) throw toAppError(error, 'Impossible de charger cette fiche client.')
      return (data ?? null) as ClientDetailData | null
    },
  })
}

export function useBoxesSummary(role: UserRole | null, enabled = true) {
  return useQuery<BoxesSummaryData>({
    queryKey: [...BOXES_SUMMARY, role],
    enabled: role !== null && enabled,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_boxes_summary')
      if (error) throw toAppError(error, 'Impossible de charger la vue des boîtes.')
      return (data ?? { boxes: [], free_numbers: { total: 0, label: '' } }) as BoxesSummaryData
    },
  })
}

export function useAdminSuggestions(enabled = false) {
  return useQuery<AdminSuggestions>({
    queryKey: ADMIN_SUGGESTIONS,
    enabled,
    staleTime: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_admin_suggestions')
      if (error) throw toAppError(error, 'Impossible de charger les suggestions.')
      return (data ?? { motifs: [], objets: [], emprunteurs: [] }) as AdminSuggestions
    },
  })
}

export function useNextClientSuggestion(enabled = false) {
  return useQuery<NextClientSuggestion>({
    queryKey: NEXT_CLIENT,
    enabled,
    staleTime: 0,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_next_client_suggestion')
      if (error) throw toAppError(error, 'Impossible de calculer le prochain numéro.')
      return (data ?? { next_numero: 1, suggested_boite: null }) as NextClientSuggestion
    },
  })
}

export function useClientFormCheck(
  params: { nom: string; numero: number | null; code: string },
  enabled = false,
) {
  return useQuery<ClientFormCheck>({
    queryKey: [...CLIENT_FORM_CHECK, params.nom, params.numero, params.code],
    enabled,
    placeholderData: keepPreviousData,
    staleTime: 10_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('check_client_form', {
        p_nom: params.nom,
        p_numero: params.numero,
        p_code: params.code,
      })
      if (error) throw toAppError(error, 'Impossible de vérifier les doublons.')
      return (data ?? {
        boite_suggeree: null,
        numero_pris: null,
        code_pris: null,
        similar: [],
      }) as ClientFormCheck
    },
  })
}

// Historique des sorties / retours d'archive d'un client (réservé aux admins)
export function useMouvements(clientId: string, enabled = true) {
  return useQuery({
    queryKey: [...MOUVEMENTS, clientId],
    enabled: enabled && !!clientId,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('client_mouvements')
        .select('id, client_id, type, pris_par, motif, par, created_at')
        .eq('client_id', clientId)
        .order('created_at', { ascending: false })
      if (error) throw toAppError(error, "Impossible de charger l'historique.")
      return data as Mouvement[]
    },
  })
}

export function useTrash(enabled = false) {
  return useQuery<TrashData>({
    queryKey: TRASH,
    enabled,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('get_trash_items')
      if (error) throw toAppError(error, 'Impossible de charger la corbeille.')
      return (data ?? { retention_days: 30, items: [] }) as TrashData
    },
  })
}

export function useEntityAudit(clientId: string, dossierIds: string[], enabled = false) {
  return useQuery<AuditEntry[]>({
    queryKey: [...AUDIT, clientId, dossierIds],
    enabled,
    queryFn: async () => {
      const entities: { type: 'client' | 'dossier'; id: string }[] = [
        { type: 'client', id: clientId },
        ...dossierIds.map(id => ({ type: 'dossier' as const, id })),
      ]
      const pages = await Promise.all(entities.map(async entity => {
        const { data, error } = await supabase.rpc('get_entity_audit', {
          p_entity_type: entity.type,
          p_entity_id: entity.id,
        })
        if (error) throw toAppError(error, "Impossible de charger le journal d'audit.")
        return ((data ?? []) as AuditEntry[]).map(row => ({ ...row, entity_type: entity.type, entity_id: entity.id }))
      }))
      return pages.flat().sort((a, b) => b.created_at.localeCompare(a.created_at)).slice(0, 20)
    },
  })
}

export function useTrashMutations() {
  const qc = useQueryClient()
  const invalidate = () => {
    qc.invalidateQueries({ queryKey: TRASH })
    qc.invalidateQueries({ queryKey: CLIENTS_SEARCH })
    qc.invalidateQueries({ queryKey: CLIENTS_STATS })
    qc.invalidateQueries({ queryKey: CLIENT_DETAIL })
    qc.invalidateQueries({ queryKey: BOXES_SUMMARY })
    qc.invalidateQueries({ queryKey: AUDIT })
  }
  const restore = useMutation({
    mutationFn: async ({ type, id }: { type: 'client' | 'dossier'; id: string }) => {
      const { error } = await supabase.rpc('restore_trash_item', { p_type: type, p_id: id })
      if (error) throw toAppError(error, 'Impossible de restaurer cet élément.')
    },
    onSuccess: invalidate,
  })
  const purge = useMutation({
    mutationFn: async ({ type, id }: { type: 'client' | 'dossier'; id: string }) => {
      const { error } = await supabase.rpc('purge_trash_item', { p_type: type, p_id: id })
      if (error) throw toAppError(error, 'Impossible de supprimer définitivement cet élément.')
    },
    onSuccess: invalidate,
  })
  return { restore, purge }
}

export type ClientInput = Pick<Client, 'nom' | 'telephone' | 'adresse' | 'coordonnees' | 'observation' | 'code' | 'numero' | 'boite'>

export function useClientMutations() {
  const qc = useQueryClient()
  const invalidateClients = () => {
    qc.invalidateQueries({ queryKey: CLIENTS_SEARCH })
    qc.invalidateQueries({ queryKey: CLIENTS_STATS })
    qc.invalidateQueries({ queryKey: CLIENT_DETAIL })
    qc.invalidateQueries({ queryKey: BOXES_SUMMARY })
    qc.invalidateQueries({ queryKey: NEXT_CLIENT })
    qc.invalidateQueries({ queryKey: CLIENT_FORM_CHECK })
    qc.invalidateQueries({ queryKey: AUDIT })
  }

  const create = useMutation({
    mutationFn: async (input: ClientInput) => {
      const { data, error } = await supabase.from('clients')
        .insert({ ...input, date_archivage: new Date().toISOString().slice(0, 10) })
        .select(CLIENT_COLS).single()
      if (error) throw toAppError(error, "Impossible d'ajouter ce client.")
      return data as Client
    },
    onSuccess: (created) => {
      const initialDetail: ClientDetailData = {
        ...created,
        statut: null,
        dossiers_count: 0,
        sorti_le: null,
        sorti_pris_par: null,
        impayes_1m_count: 0,
        impayes_3m_count: 0,
        oldest_unpaid_depot: null,
        oldest_unpaid_days: null,
        dossiers: [],
      }
      qc.setQueryData([...CLIENT_DETAIL, 'admin', created.id], initialDetail)
      invalidateClients()
    },
  })

  const update = useMutation({
    mutationFn: async ({ id, oldNom: _oldNom, ...patch }: Partial<ClientInput> & { id: string; oldNom?: string }) => {
      const { error } = await supabase.from('clients').update(patch).eq('id', id)
      if (error) throw toAppError(error, "Impossible d'enregistrer les modifications.")
    },
    onSuccess: invalidateClients,
  })

  const remove = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.rpc('trash_client', { p_client_id: id })
      if (error) throw toAppError(error, 'Impossible de placer ce client dans la corbeille.')
    },
    onSuccess: () => {
      invalidateClients()
      qc.invalidateQueries({ queryKey: TRASH })
      qc.invalidateQueries({ queryKey: AUDIT })
    },
  })

  // Sortie ou retour atomique côté base de données (une seule requête transactionnelle)
  const move = useMutation({
    mutationFn: async ({
      ids,
      type,
      prisPar,
      motif,
    }: {
      ids: string[]
      type: Mouvement['type']
      prisPar?: string | null
      motif: string | null
    }) => {
      const { data, error } = await supabase.rpc('move_clients_archive', {
        p_client_ids: ids,
        p_type: type,
        p_pris_par: type === 'sortie' ? (prisPar ?? null) : null,
        p_motif: motif,
      })
      if (error) throw toAppError(error, "Impossible d'enregistrer ce mouvement.")
      return data as { updated_count: number; updated_ids: string[] }
    },
    onSuccess: () => {
      invalidateClients()
      qc.invalidateQueries({ queryKey: MOUVEMENTS })
      qc.invalidateQueries({ queryKey: ADMIN_SUGGESTIONS })
    },
  })

  return { create, update, remove, move }
}

type DossierInput = Pick<Dossier, 'id' | 'nom' | 'endroit' | 'etat' | 'observations' | 'archived'> & {
  client_id: string
  date_depot?: string | null
  statut_paiement?: StatutPaiement
}

export function useDossierMutations() {
  const qc = useQueryClient()
  const invalidateDossiers = () => {
    qc.invalidateQueries({ queryKey: CLIENT_DETAIL })
    qc.invalidateQueries({ queryKey: CLIENTS_SEARCH })
    qc.invalidateQueries({ queryKey: CLIENTS_STATS })
    qc.invalidateQueries({ queryKey: ADMIN_SUGGESTIONS })
    qc.invalidateQueries({ queryKey: AUDIT })
  }

  const create = useMutation({
    mutationFn: async (input: DossierInput) => {
      const { error } = await supabase.from('dossiers').insert({
        ...input,
        date_archive: input.archived ? new Date().toISOString().slice(0, 10) : null,
      })
      if (error) throw toAppError(error, "Impossible d'ajouter ce dossier.")
    },
    onSuccess: invalidateDossiers,
  })

  const update = useMutation({
    mutationFn: async ({ id, ...patch }: Partial<DossierInput> & { id: string }) => {
      const { error } = await supabase.from('dossiers').update(patch).eq('id', id)
      if (error) throw toAppError(error, 'Impossible de modifier ce dossier.')
    },
    onSuccess: invalidateDossiers,
  })

  const remove = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.rpc('trash_dossier', { p_dossier_id: id })
      if (error) throw toAppError(error, 'Impossible de placer ce dossier dans la corbeille.')
    },
    onSuccess: () => {
      invalidateDossiers()
      qc.invalidateQueries({ queryKey: TRASH })
      qc.invalidateQueries({ queryKey: AUDIT })
    },
  })

  return { create, update, remove }
}
