import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { supabase, CLIENT_COLS, type Client, type Dossier, type Mouvement } from '@/lib/supabase'
import { toAppError } from '@/lib/errors'
import type { UserRole } from '@/hooks/useRole'

const CLIENTS = ['clients']
const DOSSIERS = ['dossiers']
const MOUVEMENTS = ['mouvements']

export function useClients(role: UserRole | null = 'admin') {
  return useQuery({
    queryKey: [...CLIENTS, role],
    enabled: role !== null,
    queryFn: async () => {
      if (role === 'reader') {
        const { data, error } = await supabase
          .rpc('get_clients_readonly')
          .limit(5000)
        if (error) throw toAppError(error, 'Impossible de charger les clients.')
        return ((data ?? []) as Omit<Client, 'observation'>[]).map(c => ({ ...c, observation: null })) as Client[]
      }
      const { data, error } = await supabase
        .from('clients')
        .select(CLIENT_COLS)
        .order('nom')
        .limit(5000)
      if (error) throw toAppError(error, 'Impossible de charger les clients.')
      return data as Client[]
    },
  })
}

export function useDossiers(role: UserRole | null = 'admin') {
  return useQuery({
    queryKey: [...DOSSIERS, role],
    enabled: role !== null,
    queryFn: async () => {
      if (role === 'reader') {
        const { data, error } = await supabase
          .rpc('get_dossiers_readonly')
          .limit(10000)
        if (error) throw toAppError(error, 'Impossible de charger les dossiers.')
        return ((data ?? []) as Omit<Dossier, 'observations'>[]).map(d => ({ ...d, observations: null })) as Dossier[]
      }
      const { data, error } = await supabase
        .from('dossiers')
        .select('id, nom, endroit, etat, observations, archived, created_at')
        .eq('in_trash', false)
        .limit(10000)
      if (error) throw toAppError(error, 'Impossible de charger les dossiers.')
      return data as Dossier[]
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
        .select('id, client_id, type, motif, par, created_at')
        .eq('client_id', clientId)
        .order('created_at', { ascending: false })
      if (error) throw toAppError(error, "Impossible de charger l'historique.")
      return data as Mouvement[]
    },
  })
}

// Dernière sortie de chaque client + motifs déjà utilisés (réservé aux admins)
export function useMouvementsIndex(enabled = true) {
  return useQuery({
    queryKey: [...MOUVEMENTS, 'index'],
    enabled,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('client_mouvements')
        .select('client_id, type, motif, created_at')
        .order('created_at', { ascending: false })
        .limit(20000)
      if (error) throw toAppError(error, "Impossible de charger l'historique des mouvements.")
      const lastSortie = new Map<string, string>()
      const motifs = new Map<string, number>()
      for (const m of data as Pick<Mouvement, 'client_id' | 'type' | 'motif' | 'created_at'>[]) {
        if (m.type === 'sortie' && !lastSortie.has(m.client_id)) lastSortie.set(m.client_id, m.created_at)
        if (m.motif) motifs.set(m.motif, (motifs.get(m.motif) ?? 0) + 1)
      }
      return { lastSortie, motifs: [...motifs.entries()].sort((a, b) => b[1] - a[1]).slice(0, 30).map(([k]) => k) }
    },
  })
}

export type ClientInput = Pick<Client, 'nom' | 'telephone' | 'adresse' | 'coordonnees' | 'observation' | 'code' | 'numero' | 'boite'>

export function useClientMutations() {
  const qc = useQueryClient()
  const refresh = () => qc.invalidateQueries({ queryKey: CLIENTS })

  const create = useMutation({
    mutationFn: async (input: ClientInput) => {
      const { data, error } = await supabase.from('clients')
        .insert({ ...input, date_archivage: new Date().toISOString().slice(0, 10) })
        .select(CLIENT_COLS).single()
      if (error) throw toAppError(error, "Impossible d'ajouter ce client.")
      return data as Client
    },
    onSuccess: (created) => {
      qc.setQueryData<Client[]>([...CLIENTS, 'admin'], prev =>
        prev ? (prev.some(c => c.id === created.id) ? prev : [...prev, created]) : [created],
      )
      refresh()
    },
  })

  const update = useMutation({
    mutationFn: async ({ id, oldNom, ...patch }: Partial<ClientInput> & { id: string; oldNom?: string }) => {
      const { error } = await supabase.from('clients').update(patch).eq('id', id)
      if (error) throw toAppError(error, "Impossible d'enregistrer les modifications.")
      // Les dossiers sont rattachés par nom : on les renomme aussi
      if (patch.nom && oldNom && patch.nom !== oldNom) {
        const r = await supabase.from('dossiers').update({ nom: patch.nom }).eq('nom', oldNom)
        if (r.error) throw toAppError(r.error, "Le client a été renommé, mais ses dossiers n'ont pas pu être mis à jour.")
      }
    },
    onSuccess: () => { refresh(); qc.invalidateQueries({ queryKey: DOSSIERS }) },
  })

  const remove = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.from('clients').delete().eq('id', id)
      if (error) throw toAppError(error, 'Impossible de supprimer ce client.')
    },
    onSuccess: refresh,
  })

  // Sortie ou retour de un ou plusieurs dossiers physiques, avec trace dans l'historique
  const move = useMutation({
    mutationFn: async ({ ids, type, motif }: { ids: string[]; type: Mouvement['type']; motif: string | null }) => {
      const { data: { user } } = await supabase.auth.getUser()
      const m = await supabase.from('client_mouvements')
        .insert(ids.map(client_id => ({ client_id, type, motif, par: user?.email ?? null })))
      if (m.error) throw toAppError(m.error, "Impossible d'enregistrer ce mouvement.")
      const { error } = await supabase.from('clients').update({ en_archive: type === 'retour' }).in('id', ids)
      if (error) throw toAppError(error, "Impossible de mettre à jour l'emplacement du dossier.")
    },
    onSuccess: () => { refresh(); qc.invalidateQueries({ queryKey: MOUVEMENTS }) },
  })

  return { create, update, remove, move }
}

type DossierInput = Pick<Dossier, 'id' | 'nom' | 'endroit' | 'etat' | 'observations' | 'archived'>

export function useDossierMutations() {
  const qc = useQueryClient()
  const refresh = () => qc.invalidateQueries({ queryKey: DOSSIERS })

  const create = useMutation({
    mutationFn: async (input: DossierInput) => {
      const { error } = await supabase.from('dossiers').insert({
        ...input,
        date_archive: input.archived ? new Date().toISOString().slice(0, 10) : null,
      })
      if (error) throw toAppError(error, "Impossible d'ajouter ce dossier.")
    },
    onSuccess: refresh,
  })

  const update = useMutation({
    mutationFn: async ({ id, ...patch }: Partial<DossierInput> & { id: string }) => {
      const { error } = await supabase.from('dossiers').update(patch).eq('id', id)
      if (error) throw toAppError(error, 'Impossible de modifier le statut du dossier.')
    },
    onSuccess: refresh,
  })

  return { create, update }
}
