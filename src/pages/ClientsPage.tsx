import { useEffect, useMemo, useRef, useState } from 'react'
import { useLocation, useNavigate, useSearchParams } from 'react-router-dom'
import { useQueryClient } from '@tanstack/react-query'
import toast from 'react-hot-toast'
import {
  AlertTriangle,
  ArrowDownToLine,
  ArrowUpFromLine,
  Check,
  Download,
  History,
  LayoutGrid,
  Link2,
  List,
  LogOut,
  Plus,
  Printer,
  Search,
  Trash2,
  X,
} from 'lucide-react'
import { exportDatabase } from '@/lib/csv'
import { formatError } from '@/lib/errors'
import { supabase, STATUT_LABEL, type ClientListItem, type Statut } from '@/lib/supabase'
import { fmtDate } from '@/lib/search'
import {
  useAdminSuggestions,
  useBoxesSummary,
  useClientDetail,
  useClientsSearch,
  useClientsStats,
} from '@/hooks/useData'
import { useAuth } from '@/hooks/useAuth'
import { useRole } from '@/hooks/useRole'
import ClientDetail from '@/components/ClientDetail'
import ClientForm from '@/components/ClientForm'
import BoxesView from '@/components/BoxesView'
import BulkMoveDialog from '@/components/BulkMoveDialog'
import PrintLabels from '@/components/PrintLabels'
import TrashDialog from '@/components/TrashDialog'
import AuditLogDialog from '@/components/AuditLogDialog'
import UnlinkedDossiersDialog from '@/components/UnlinkedDossiersDialog'

type Filtre = 'tous' | Statut
const FILTRES: { key: Filtre; label: string }[] = [
  { key: 'tous', label: 'Tous' },
  { key: 'actif', label: 'En cours' },
  { key: 'instance', label: 'En instance' },
  { key: 'archive', label: 'Archivés' },
]
type Lieu = 'tous' | 'in' | 'out'
type Tri = 'numero' | 'boite' | 'nom' | 'adresse' | 'recent'
type Vue = 'liste' | 'boites'
type OverlayModal = 'create' | 'bulk-sortie' | 'bulk-retour' | 'trash' | 'audit' | 'unlinked'
type OverlayLocationState = {
  geomanOverlay?: string
  modal?: OverlayModal
} | null

type SavedFilters = {
  query: string
  filtre: Filtre
  lieu: Lieu
  impayesOnly: boolean
  boite: number | 'none' | null
  tri: Tri
  vue: Vue
}

const FILTERS_STORAGE_KEY = 'geoman:filters:v2'
const VALID_FILTRES: readonly Filtre[] = ['tous', 'actif', 'instance', 'archive']
const VALID_LIEUX: readonly Lieu[] = ['tous', 'in', 'out']
const VALID_TRIS: readonly Tri[] = ['numero', 'boite', 'nom', 'adresse', 'recent']
const VALID_VUES: readonly Vue[] = ['liste', 'boites']
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

const DEFAULT_FILTERS: SavedFilters = {
  query: '',
  filtre: 'tous',
  lieu: 'tous',
  impayesOnly: false,
  boite: null,
  tri: 'numero',
  vue: 'liste',
}

function loadSavedFilters(): SavedFilters {
  try {
    const raw = sessionStorage.getItem(FILTERS_STORAGE_KEY)
    if (!raw) return DEFAULT_FILTERS
    const parsed = JSON.parse(raw) as Partial<SavedFilters>
    const boite =
      parsed.boite === 'none'
        ? 'none'
        : typeof parsed.boite === 'number' && Number.isInteger(parsed.boite) && parsed.boite > 0
          ? parsed.boite
          : null
    return {
      query: typeof parsed.query === 'string' ? parsed.query : '',
      filtre: VALID_FILTRES.includes(parsed.filtre as Filtre) ? (parsed.filtre as Filtre) : 'tous',
      lieu: VALID_LIEUX.includes(parsed.lieu as Lieu) ? (parsed.lieu as Lieu) : 'tous',
      impayesOnly: parsed.impayesOnly === true,
      boite,
      tri: VALID_TRIS.includes(parsed.tri as Tri) ? (parsed.tri as Tri) : 'numero',
      vue: VALID_VUES.includes(parsed.vue as Vue) ? (parsed.vue as Vue) : 'liste',
    }
  } catch {
    return DEFAULT_FILTERS
  }
}

// Jeton propre à cet onglet pour savoir si la fiche/fenêtre a été ouverte depuis Geoman
// (afin que fermer via X/Échap dépile l'historique sans jamais quitter l'application).
const SESSION_OVERLAY_TOKEN = Math.random().toString(36).slice(2)

export default function ClientsPage() {
  const qc = useQueryClient()
  const { session } = useAuth()
  const { role, isAdmin, rolesActive, isLoading: roleLoading } = useRole()

  const [searchParams, setSearchParams] = useSearchParams()
  const location = useLocation()
  const navigate = useNavigate()
  const locState = location.state as OverlayLocationState

  const [initialFilters] = useState<SavedFilters>(loadSavedFilters)
  const [query, setQuery] = useState(initialFilters.query)
  const [debouncedQuery, setDebouncedQuery] = useState(initialFilters.query)
  const [filtre, setFiltre] = useState<Filtre>(initialFilters.filtre)
  const [lieu, setLieu] = useState<Lieu>(initialFilters.lieu)
  const [impayesOnly, setImpayesOnly] = useState(initialFilters.impayesOnly)
  const [boite, setBoite] = useState<number | 'none' | null>(initialFilters.boite)
  const [tri, setTri] = useState<Tri>(initialFilters.tri)
  const [vue, setVue] = useState<Vue>(initialFilters.vue)
  const [exporting, setExporting] = useState(false)
  const [picked, setPicked] = useState<Map<string, ClientListItem>>(() => new Map())
  const [printing, setPrinting] = useState(false)
  const searchRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLUListElement>(null)
  const closingKeyRef = useRef<string | null>(null)
  useEffect(() => {
    closingKeyRef.current = null
  }, [location.key])

  // Léger délai pendant la frappe pour économiser le réseau mobile ; effacement instantané
  useEffect(() => {
    if (query === '') {
      setDebouncedQuery('')
      return
    }
    const t = setTimeout(() => setDebouncedQuery(query), 180)
    return () => clearTimeout(t)
  }, [query])

  const rawSelectedId = searchParams.get('client')
  const selectedId = rawSelectedId && UUID_RE.test(rawSelectedId) ? rawSelectedId : null
  const hasSessionOverlay = locState?.geomanOverlay === SESSION_OVERLAY_TOKEN
  const activeModal = hasSessionOverlay ? locState?.modal ?? null : null
  const creating = isAdmin && activeModal === 'create'
  const showTrash = isAdmin && activeModal === 'trash'
  const showAudit = isAdmin && activeModal === 'audit'
  const showUnlinked = isAdmin && activeModal === 'unlinked'
  const bulk: 'sortie' | 'retour' | null =
    isAdmin && activeModal === 'bulk-sortie'
      ? 'sortie'
      : isAdmin && activeModal === 'bulk-retour'
        ? 'retour'
        : null

  const effectiveImpayesOnly = isAdmin && impayesOnly
  const statsQ = useClientsStats(role)
  const searchQ = useClientsSearch(
    role,
    {
      query: debouncedQuery,
      filtre,
      lieu,
      impayesOnly: effectiveImpayesOnly,
      boite,
      tri,
    },
    vue === 'liste',
  )
  const boxesQ = useBoxesSummary(role, vue === 'boites')
  const detailQ = useClientDetail(selectedId, role)
  const suggestionsQ = useAdminSuggestions(isAdmin)

  const openClient = (id: string) => {
    const next = new URLSearchParams(searchParams)
    next.set('client', id)
    navigate(
      { pathname: location.pathname, search: `?${next.toString()}` },
      {
        replace: Boolean(rawSelectedId || activeModal),
        state: { geomanOverlay: SESSION_OVERLAY_TOKEN },
      },
    )
  }

  const openModal = (modal: OverlayModal) => {
    navigate(
      { pathname: location.pathname, search: location.search },
      {
        replace: Boolean(rawSelectedId || activeModal),
        state: { geomanOverlay: SESSION_OVERLAY_TOKEN, modal },
      },
    )
  }

  const closeOverlay = () => {
    if (closingKeyRef.current === location.key) return
    if (hasSessionOverlay) {
      closingKeyRef.current = location.key
      navigate(-1)
    } else if (rawSelectedId) {
      closingKeyRef.current = location.key
      const next = new URLSearchParams(searchParams)
      next.delete('client')
      setSearchParams(next, { replace: true })
    }
  }

  // Persiste les filtres dans la session de l'onglet (utile après un retour d'appel ou de Google Maps)
  useEffect(() => {
    try {
      const payload: SavedFilters = { query, filtre, lieu, impayesOnly, boite, tri, vue }
      sessionStorage.setItem(FILTERS_STORAGE_KEY, JSON.stringify(payload))
    } catch {
      // Stockage indisponible (navigation privée stricte)
    }
  }, [query, filtre, lieu, impayesOnly, boite, tri, vue])

  // Focus automatique uniquement sur ordinateur (évite d'ouvrir le clavier sur téléphone/tablette)
  useEffect(() => {
    if (typeof window !== 'undefined' && window.matchMedia('(pointer: fine)').matches && !rawSelectedId && !activeModal) {
      searchRef.current?.focus()
    }
  }, [])

  useEffect(() => {
    if (!isAdmin) {
      setPicked(new Map())
      setPrinting(false)
      setImpayesOnly(false)
    }
  }, [isAdmin])

  const signOut = async () => {
    try {
      sessionStorage.removeItem(FILTERS_STORAGE_KEY)
    } catch {
      // Ignoré
    }
    qc.clear()
    const { error } = await supabase.auth.signOut()
    if (error) {
      toast.error(formatError(error, 'Déconnexion impossible pour le moment.'))
    }
  }

  const runExport = async () => {
    if (!isAdmin) return
    setExporting(true)
    try {
      const n = await exportDatabase()
      toast.success(`Export terminé : ${n.clients} clients, ${n.dossiers} dossiers, ${n.mouvements} mouvements`)
    } catch (err) {
      toast.error(formatError(err, 'Export impossible. Vérifiez votre connexion puis réessayez.'))
    } finally {
      setExporting(false)
    }
  }

  // Aplatit les pages chargées (en évitant tout doublon si une ligne bouge entre deux pages)
  const visible = useMemo<ClientListItem[]>(() => {
    const pages = searchQ.data?.pages ?? []
    const seen = new Set<string>()
    const out: ClientListItem[] = []
    for (const page of pages) {
      for (const item of page.items) {
        if (!seen.has(item.id)) {
          seen.add(item.id)
          out.push(item)
        }
      }
    }
    return out
  }, [searchQ.data])

  const visibleById = useMemo(() => new Map(visible.map(r => [r.id, r])), [visible])
  const totalFiltered = searchQ.data?.pages[0]?.total ?? 0
  const remaining = Math.max(0, totalFiltered - visible.length)

  const stats = statsQ.data
  const counts: Record<Filtre, number> = {
    tous: stats?.total_clients ?? 0,
    actif: stats?.count_actif ?? 0,
    instance: stats?.count_instance ?? 0,
    archive: stats?.count_archive ?? 0,
  }
  const sortis = stats?.count_sortis ?? 0
  const impayesClients = isAdmin ? (stats?.count_impayes_1m ?? 0) : 0
  const impayesDossiers = isAdmin ? (stats?.count_impayes_dossiers_1m ?? 0) : 0
  const impayes3m = isAdmin ? (stats?.count_impayes_3m ?? 0) : 0
  const trashTotal = isAdmin ? (stats?.trash_total_count ?? 0) : 0
  const unlinkedCount = isAdmin ? (stats?.unlinked_dossiers_count ?? 0) : 0

  const pickedRows = useMemo(
    () => [...picked.values()].map(item => visibleById.get(item.id) ?? item),
    [picked, visibleById],
  )
  const showBulk = Boolean(isAdmin && bulk && pickedRows.length > 0)

  // Affiche immédiatement les données connues de la liste pendant que les dossiers de la fiche chargent
  const selectedClient: ClientListItem | null = detailQ.data ?? (selectedId ? visibleById.get(selectedId) ?? null : null)
  const selectedDossiers = detailQ.data?.dossiers ?? []
  const dossiersLoading = Boolean(selectedId && !detailQ.data && (detailQ.isLoading || detailQ.isFetching))

  // Nettoie un paramètre ?client= invalide ou déplacé en corbeille
  useEffect(() => {
    if (rawSelectedId && !selectedId) {
      const next = new URLSearchParams(searchParams)
      next.delete('client')
      setSearchParams(next, { replace: true })
      return
    }
    if (!roleLoading && selectedId && !detailQ.isLoading && !detailQ.isFetching && !detailQ.error && detailQ.data === null) {
      const next = new URLSearchParams(searchParams)
      next.delete('client')
      setSearchParams(next, { replace: true })
    }
  }, [rawSelectedId, selectedId, roleLoading, detailQ.isLoading, detailQ.isFetching, detailQ.error, detailQ.data, searchParams, setSearchParams])

  const overlayOpen = Boolean(selectedClient || creating || showBulk || showTrash || showAudit || showUnlinked)

  // Raccourcis : « / » rechercher, ↑/↓ naviguer dans la liste, « N » nouveau client (admin), « V » liste / boîtes, Échap vide la sélection
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const t = e.target as HTMLElement
      const typing = t instanceof HTMLInputElement || t instanceof HTMLTextAreaElement || t instanceof HTMLSelectElement
      if (overlayOpen || e.metaKey || e.ctrlKey || e.altKey) return
      if (e.key === 'Escape' && typing && t === searchRef.current) { setQuery(''); t.blur(); return }
      if (vue === 'liste' && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
        const rowsEls = [...(listRef.current?.querySelectorAll<HTMLButtonElement>('button.row') ?? [])]
        if (!rowsEls.length) return
        if (e.key === 'ArrowDown' && t === searchRef.current) {
          e.preventDefault()
          rowsEls[0].focus()
          rowsEls[0].scrollIntoView({ block: 'nearest' })
          return
        }
        if (typing) return
        const idx = rowsEls.indexOf(document.activeElement as HTMLButtonElement)
        if (e.key === 'ArrowDown') {
          const next = idx === -1 ? rowsEls[0] : rowsEls[Math.min(idx + 1, rowsEls.length - 1)]
          e.preventDefault()
          next.focus()
          next.scrollIntoView({ block: 'nearest' })
          return
        }
        if (e.key === 'ArrowUp') {
          if (idx > 0) {
            e.preventDefault()
            rowsEls[idx - 1].focus()
            rowsEls[idx - 1].scrollIntoView({ block: 'nearest' })
          } else if (idx === 0) {
            e.preventDefault()
            searchRef.current?.focus()
          }
          return
        }
      }
      if (typing) return
      if (e.key === '/') { e.preventDefault(); setVue('liste'); requestAnimationFrame(() => searchRef.current?.focus()) }
      else if ((e.key === 'n' || e.key === 'N') && isAdmin) { e.preventDefault(); openModal('create') }
      else if (e.key === 'v' || e.key === 'V') setVue(v => (v === 'liste' ? 'boites' : 'liste'))
      else if (e.key === 'Escape') setPicked(new Map())
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [overlayOpen, isAdmin, vue, location.pathname, location.search, rawSelectedId, activeModal])

  const togglePick = (row: ClientListItem) => setPicked(p => {
    const next = new Map(p)
    next.has(row.id) ? next.delete(row.id) : next.set(row.id, row)
    return next
  })
  const allPicked = visible.length > 0 && visible.every(r => picked.has(r.id))
  const pickAll = () => setPicked(p => {
    const next = new Map(p)
    visible.forEach(r => (allPicked ? next.delete(r.id) : next.set(r.id, r)))
    return next
  })

  const statsLoading = roleLoading || (statsQ.isLoading && !stats)
  const listLoading = roleLoading || (searchQ.isLoading && !searchQ.data)
  const listError = searchQ.error || statsQ.error
  const hasFilters = filtre !== 'tous' || lieu !== 'tous' || effectiveImpayesOnly || boite !== null
  const resetFilters = () => { setFiltre('tous'); setLieu('tous'); setImpayesOnly(false); setBoite(null); setQuery('') }

  return (
    <div className="shell">
      <header className="topbar">
        <div className="brand">
          <span className="brand-mark" aria-hidden>
            <svg viewBox="0 0 24 24" width="18" height="18"><path d="M12 2 3 7v10l9 5 9-5V7z M3 7l9 5 9-5 M12 12v10" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinejoin="round" /></svg>
          </span>
          <span className="brand-name">Geoman</span>
        </div>
        <div className="topbar-end">
          {rolesActive && (
            <span className={`role-badge ${isAdmin ? 'admin' : 'reader'}`}>
              {isAdmin ? 'Admin' : 'Lecture seule'}
            </span>
          )}
          {session?.user.email && <span className="user-email">{session.user.email}</span>}
          <button className="btn-ghost icon" aria-label="Se déconnecter" title="Se déconnecter" onClick={signOut}>
            <LogOut size={16} strokeWidth={1.5} aria-hidden />
          </button>
        </div>
      </header>

      <main className="content">
        <section className="hero">
          <div>
            <h1>Clients</h1>
            <p className="muted">
              {statsLoading ? 'Chargement…' : <><span className="num">{stats?.total_clients ?? 0}</span> clients · <span className="num">{stats?.total_dossiers ?? 0}</span> dossiers · <span className="num">{sortis}</span> sortis</>}
            </p>
          </div>
          {isAdmin && (
            <div className="hero-actions">
              <div className="hero-utilities">
                <button className="btn-utility" onClick={() => openModal('audit')} title="Journal des modifications du bureau">
                  <History size={16} strokeWidth={1.5} aria-hidden /> Journal
                </button>
                <button className="btn-utility" onClick={() => openModal('trash')} title="Éléments supprimés (récupérables 30 jours)">
                  <Trash2 size={16} strokeWidth={1.5} aria-hidden /> Corbeille
                  {trashTotal > 0 && <span className="btn-count">{trashTotal}</span>}
                </button>
                <button className="btn-utility" onClick={runExport} disabled={exporting || statsLoading}>
                  <Download size={16} strokeWidth={1.5} aria-hidden /> {exporting ? 'Export en cours…' : 'Exporter en CSV'}
                </button>
              </div>
              <button className="btn-primary fab" onClick={() => openModal('create')} title="Raccourci : N">
                <Plus size={16} strokeWidth={1.5} aria-hidden /> Nouveau client
              </button>
            </div>
          )}
        </section>

        {isAdmin && unlinkedCount > 0 && (
          <div className="notice-banner" role="status">
            <Link2 size={16} strokeWidth={1.5} aria-hidden />
            <span>
              <strong>
                {unlinkedCount} dossier{unlinkedCount > 1 ? 's' : ''} actif{unlinkedCount > 1 ? 's' : ''} non rattaché{unlinkedCount > 1 ? 's' : ''} à une fiche client.
              </strong>{' '}
              Associez-{unlinkedCount > 1 ? 'les' : 'le'} pour garantir un lien permanent.
            </span>
            <button className="btn-secondary small" onClick={() => openModal('unlinked')}>
              Rattacher
            </button>
          </div>
        )}

        {isAdmin && impayesClients > 0 && !effectiveImpayesOnly && (
          <div className={`alert ${impayes3m > 0 ? '' : 'warn-alert'}`} role="status">
            <AlertTriangle size={16} strokeWidth={1.5} aria-hidden />
            <span>
              <strong>
                {impayesDossiers} dossier{impayesDossiers > 1 ? 's' : ''} en attente d&apos;acompte depuis plus d&apos;1 mois
                {impayes3m > 0 ? ` (dont ${impayes3m} client${impayes3m > 1 ? 's' : ''} au-delà de 3 mois)` : ''}.
              </strong>{' '}
              Contactez le client ou retirez le dossier.
            </span>
            <button className="btn-secondary small" onClick={() => { setImpayesOnly(true); setVue('liste') }}>
              Voir les impayés
            </button>
          </div>
        )}

        <div className="search">
          <Search size={18} strokeWidth={1.5} className="search-icon" aria-hidden />
          <input
            ref={searchRef}
            type="search"
            value={query}
            onChange={e => { setQuery(e.target.value); if (vue === 'boites') setVue('liste') }}
            placeholder="Rechercher par nom, n° de classement, code, adresse…"
            aria-label="Rechercher un client"
          />
          {query ? (
            <button className="search-clear" onClick={() => { setQuery(''); searchRef.current?.focus() }} aria-label="Effacer la recherche"><X size={16} strokeWidth={1.5} aria-hidden /></button>
          ) : <kbd aria-hidden>/</kbd>}
        </div>

        <div className="toolbar">
          <div className="chips" role="group" aria-label="Statut des dossiers">
            {FILTRES.map(f => (
              <button key={f.key} aria-pressed={filtre === f.key}
                className="chip" onClick={() => setFiltre(f.key)}>
                {f.key !== 'tous' && <span className={`dot ${f.key}`} aria-hidden />}
                {f.label}<span className="chip-n">{counts[f.key]}</span>
              </button>
            ))}
          </div>
          <div className="toolbar-end">
            <div className="segmented" role="group" aria-label="Emplacement du dossier">
              {([['tous', 'Partout', counts.tous], ['in', 'En archive', Math.max(0, counts.tous - sortis)], ['out', 'Sortis', sortis]] as const).map(([k, label, n]) => (
                <button key={k} aria-pressed={lieu === k} onClick={() => setLieu(k)}>
                  {label}<span className="chip-n">{n}</span>
                </button>
              ))}
            </div>
            <div className="segmented" role="group" aria-label="Affichage">
              <button aria-pressed={vue === 'liste'} onClick={() => setVue('liste')} title="Liste (V)"><List size={16} strokeWidth={1.5} aria-hidden /> Liste</button>
              <button aria-pressed={vue === 'boites'} onClick={() => setVue('boites')} title="Boîtes (V)"><LayoutGrid size={16} strokeWidth={1.5} aria-hidden /> Boîtes</button>
            </div>
          </div>
        </div>

        {(effectiveImpayesOnly || boite !== null) && (
          <div className="active-filters">
            {effectiveImpayesOnly && (
              <button
                className={`filter-tag ${impayes3m > 0 ? 'warn-tag' : 'amber-tag'}`}
                onClick={() => setImpayesOnly(false)}
                aria-label="Retirer le filtre En attente d'acompte"
              >
                En attente d&apos;acompte (+1 mois) <X size={14} strokeWidth={1.5} aria-hidden />
              </button>
            )}
            {boite !== null && (
              <button className="filter-tag" onClick={() => setBoite(null)} aria-label="Retirer le filtre de boîte">
                {boite === 'none' ? 'Non rangés' : `Boîte ${boite}`} <X size={14} strokeWidth={1.5} aria-hidden />
              </button>
            )}
          </div>
        )}

        {vue === 'boites' ? (
          <BoxesView
            data={boxesQ.data}
            loading={roleLoading || boxesQ.isLoading}
            error={boxesQ.error}
            isAdmin={isAdmin}
            onRetry={() => { boxesQ.refetch(); statsQ.refetch() }}
            onOpen={b => { setBoite(b ?? 'none'); setTri('numero'); setVue('liste') }}
          />
        ) : listError ? (
          <div className="empty" role="alert">
            <strong>Impossible de charger les données</strong>
            <span className="muted">{formatError(listError, 'Vérifiez votre connexion, puis réessayez.')}</span>
            <button className="btn-secondary" onClick={() => { searchQ.refetch(); statsQ.refetch() }}>Réessayer</button>
          </div>
        ) : listLoading ? (
          <ul className="list" aria-busy="true" aria-label="Chargement">{Array.from({ length: 8 }, (_, i) => <li key={i} className="row skeleton" />)}</ul>
        ) : totalFiltered === 0 ? (
          <div className="empty">
            <strong>Aucun client trouvé</strong>
            <span className="muted">{query ? `Aucun résultat pour « ${query} »` : 'Aucun client ne correspond à ces filtres'}</span>
            <div className="empty-actions">
              {hasFilters && <button className="btn-secondary" onClick={resetFilters}>Effacer les filtres</button>}
              {isAdmin && (
                <button className="btn-secondary" onClick={() => openModal('create')}><Plus size={16} strokeWidth={1.5} aria-hidden /> Créer {query ? `« ${query} »` : 'un client'}</button>
              )}
            </div>
          </div>
        ) : (
          <>
            <div className="list-head">
              {isAdmin && (
                <label className="check">
                  <input type="checkbox" checked={allPicked} onChange={pickAll} aria-label="Sélectionner tous les clients affichés" />
                </label>
              )}
              <p className="result-count">
                {totalFiltered} résultat{totalFiltered > 1 ? 's' : ''}
                {searchQ.isFetching && !searchQ.isFetchingNextPage ? ' · Mise à jour…' : ''}
              </p>
              <select className="sort" value={effectiveImpayesOnly ? 'impayes' : tri} disabled={effectiveImpayesOnly}
                onChange={e => setTri(e.target.value as Tri)} aria-label="Trier par">
                {effectiveImpayesOnly && <option value="impayes">Plus anciens dépôts impayés</option>}
                <option value="numero">N° de classement</option>
                <option value="boite">Boîte</option>
                <option value="nom">Nom (A → Z)</option>
                <option value="adresse">Adresse (A → Z)</option>
                <option value="recent">Plus récents</option>
              </select>
            </div>
            <ul className="list" ref={listRef}>
              {visible.map(r => {
                const sortieTitle = [
                  r.sorti_pris_par ? `Pris par ${r.sorti_pris_par}` : null,
                  r.sorti_le ? `Sorti le ${fmtDate(r.sorti_le)}` : null,
                ].filter(Boolean).join(' · ') || undefined
                return (
                  <li key={r.id} className={`row-wrap ${selectedId === r.id ? 'active' : ''} ${picked.has(r.id) ? 'picked' : ''}`}>
                    {isAdmin && (
                      <label className="check">
                        <input type="checkbox" checked={picked.has(r.id)} onChange={() => togglePick(r)} aria-label={`Sélectionner ${r.nom}`} />
                      </label>
                    )}
                    <button className="row" onClick={() => openClient(r.id)}>
                      <span className="spine-tag" title={r.boite ? `N° ${r.numero ?? '—'} · Boîte ${r.boite}` : `N° ${r.numero ?? '—'} · Non rangé`}>
                        <span className="spine-no">{r.numero ?? '—'}</span>
                        <span className="spine-box">{r.boite ? `B${r.boite}` : '—'}</span>
                      </span>
                      <span className="row-main">
                        <span className="row-name"><span className="truncate">{r.nom}</span>{r.code && <span className="row-code mono">{r.code}</span>}</span>
                        <span className="row-sub">{r.adresse || 'Adresse non renseignée'}{r.telephone && <> · <span className="num">{r.telephone}</span></>}</span>
                      </span>
                      <span className="row-meta">
                        <span className="row-badges">
                          {isAdmin && r.impayes_1m_count > 0 && (
                            <span
                              className={`badge ${r.impayes_3m_count > 0 ? 'unpaid-3m' : 'unpaid'}`}
                              title={r.oldest_unpaid_depot ? `Déposé le ${fmtDate(r.oldest_unpaid_depot)} (${r.oldest_unpaid_days ?? 0} j)` : undefined}
                            >
                              <AlertTriangle size={14} strokeWidth={1.5} aria-hidden />
                              {r.impayes_3m_count > 0 ? 'Non payé · +3 mois' : `Non payé · ${r.oldest_unpaid_days ?? 30} j`}
                            </span>
                          )}
                          {!r.en_archive && (
                            <span className="badge out" title={isAdmin ? sortieTitle : undefined}>
                              <ArrowUpFromLine size={14} strokeWidth={1.5} aria-hidden />
                              Sorti
                            </span>
                          )}
                          {r.statut && <span className={`badge ${r.statut}`}>{STATUT_LABEL[r.statut]}</span>}
                        </span>
                        <span className="row-count">{r.dossiers_count} dossier{r.dossiers_count > 1 ? 's' : ''}</span>
                      </span>
                    </button>
                  </li>
                )
              })}
            </ul>
            {searchQ.hasNextPage && remaining > 0 && (
              <button className="btn-secondary more" disabled={searchQ.isFetchingNextPage} onClick={() => searchQ.fetchNextPage()}>
                {searchQ.isFetchingNextPage ? 'Chargement…' : `Afficher plus (${remaining} restants)`}
              </button>
            )}
            <p className="shortcuts" aria-hidden>
              <kbd>/</kbd> rechercher
              <kbd>↑</kbd><kbd>↓</kbd> naviguer
              {isAdmin && <><kbd>N</kbd> nouveau client</>}
              <kbd>V</kbd> liste ou boîtes <kbd>Échap</kbd> fermer
            </p>
          </>
        )}
      </main>

      {isAdmin && picked.size > 0 && (
        <div className="bulkbar" role="region" aria-label="Actions groupées">
          <span className="bulk-count"><Check size={16} strokeWidth={1.5} aria-hidden /> {picked.size} sélectionné{picked.size > 1 ? 's' : ''}</span>
          <div className="bulk-actions">
            <button className="btn-bulk" onClick={() => openModal('bulk-sortie')}><ArrowUpFromLine size={16} strokeWidth={1.5} aria-hidden /> Sortir</button>
            <button className="btn-bulk" onClick={() => openModal('bulk-retour')}><ArrowDownToLine size={16} strokeWidth={1.5} aria-hidden /> Remettre en archive</button>
            <button className="btn-bulk" onClick={() => setPrinting(true)}><Printer size={16} strokeWidth={1.5} aria-hidden /> Imprimer les étiquettes</button>
            <button className="btn-bulk icon" onClick={() => setPicked(new Map())} aria-label="Vider la sélection"><X size={16} strokeWidth={1.5} aria-hidden /></button>
          </div>
        </div>
      )}

      {selectedClient && (
        <ClientDetail
          client={selectedClient}
          dossiers={selectedDossiers}
          dossiersLoading={dossiersLoading}
          dossiersError={detailQ.error}
          onRetryDossiers={() => detailQ.refetch()}
          emprunteurs={suggestionsQ.data?.emprunteurs ?? []}
          motifs={suggestionsQ.data?.motifs ?? []}
          objets={suggestionsQ.data?.objets ?? []}
          isAdmin={isAdmin}
          onTrashed={id => setPicked(p => { if (!p.has(id)) return p; const next = new Map(p); next.delete(id); return next })}
          onClose={closeOverlay}
        />
      )}
      {creating && (
        <ClientForm
          initialName={query}
          onClose={closeOverlay}
          onCreated={id => { setQuery(''); openClient(id) }}
          onOpenExisting={id => openClient(id)}
        />
      )}
      {showBulk && bulk && (
        <BulkMoveDialog
          type={bulk}
          clients={pickedRows}
          emprunteurs={suggestionsQ.data?.emprunteurs ?? []}
          motifs={suggestionsQ.data?.motifs ?? []}
          onClose={closeOverlay}
          onDone={() => { setPicked(new Map()); closeOverlay() }}
        />
      )}
      {showTrash && <TrashDialog onClose={closeOverlay} />}
      {showAudit && (
        <AuditLogDialog
          onClose={closeOverlay}
          onOpenClient={id => openClient(id)}
        />
      )}
      {showUnlinked && (
        <UnlinkedDossiersDialog
          onClose={closeOverlay}
          onOpenClient={id => openClient(id)}
        />
      )}
      {isAdmin && printing && <PrintLabels clients={pickedRows} onDone={() => setPrinting(false)} />}
    </div>
  )
}
