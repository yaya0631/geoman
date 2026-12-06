import { keepPreviousData, useInfiniteQuery, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import {
  supabase,
  CLIENT_COLS,
  type AdminSuggestions,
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
    mutationFn: async ({ id, oldNom, ...patch }: Partial<ClientInput> & { id: string; oldNom?: string }) => {
      const { error } = await supabase.from('clients').update(patch).eq('id', id)
      if (error) throw toAppError(error, "Impossible d'enregistrer les modifications.")
      // Synchronise aussi dossiers.nom pour les dossiers liés par client_id (sans toucher d'éventuels homonymes)
      if (patch.nom && oldNom && patch.nom !== oldNom) {
        const r = await supabase.from('dossiers').update({ nom: patch.nom }).eq('client_id', id)
        if (r.error) throw toAppError(r.error, "Le client a été renommé, mais ses dossiers n'ont pas pu être mis à jour.")
      }
    },
    onSuccess: invalidateClients,
  })

  const remove = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.from('clients').delete().eq('id', id)
      if (error) throw toAppError(error, 'Impossible de supprimer ce client.')
    },
    onSuccess: invalidateClients,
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

  return { create, update }
}
