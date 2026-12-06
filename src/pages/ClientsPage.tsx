import { useDeferredValue, useEffect, useMemo, useRef, useState } from 'react'
import { useLocation, useNavigate, useSearchParams } from 'react-router-dom'
import { useQueryClient } from '@tanstack/react-query'
import toast from 'react-hot-toast'
import { AlertTriangle, ArrowDownToLine, ArrowUpFromLine, Check, Download, LayoutGrid, List, LogOut, Plus, Printer, Search, X } from 'lucide-react'
import { exportDatabase } from '@/lib/csv'
import { formatError } from '@/lib/errors'
import { supabase, statutOf, STATUT_LABEL, type Client, type Dossier, type Statut } from '@/lib/supabase'
import { norm, fmtDate } from '@/lib/search'
import { useClients, useDossiers, useMouvementsIndex } from '@/hooks/useData'
import { useAuth } from '@/hooks/useAuth'
import { useRole } from '@/hooks/useRole'
import ClientDetail from '@/components/ClientDetail'
import ClientForm from '@/components/ClientForm'
import BoxesView from '@/components/BoxesView'
import BulkMoveDialog from '@/components/BulkMoveDialog'
import PrintLabels from '@/components/PrintLabels'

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
type OverlayModal = 'create' | 'bulk-sortie' | 'bulk-retour'
type OverlayLocationState = {
  geomanOverlay?: string
  modal?: OverlayModal
} | null

type SavedFilters = {
  query: string
  filtre: Filtre
  lieu: Lieu
  retardOnly: boolean
  boite: number | 'none' | null
  tri: Tri
  vue: Vue
}

const FILTERS_STORAGE_KEY = 'geoman:filters:v1'
const VALID_FILTRES: readonly Filtre[] = ['tous', 'actif', 'instance', 'archive']
const VALID_LIEUX: readonly Lieu[] = ['tous', 'in', 'out']
const VALID_TRIS: readonly Tri[] = ['numero', 'boite', 'nom', 'adresse', 'recent']
const VALID_VUES: readonly Vue[] = ['liste', 'boites']

const DEFAULT_FILTERS: SavedFilters = {
  query: '',
  filtre: 'tous',
  lieu: 'tous',
  retardOnly: false,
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
      retardOnly: parsed.retardOnly === true,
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

const PAGE = 60
// Un dossier sorti depuis plus de 30 jours est signalé en retard
export const OVERDUE_DAYS = 30
const DAY = 86_400_000
// Les clients sans numéro passent en fin de liste
const byNum = (a: number | null, b: number | null) => (a ?? Infinity) - (b ?? Infinity)

export type ClientRow = Client & {
  dossiers: Dossier[]; statut: Statut | null; haystack: string
  sortiLe: string | null; joursSorti: number | null; enRetard: boolean
}

export default function ClientsPage() {
  const qc = useQueryClient()
  const { session } = useAuth()
  const { role, isAdmin, rolesActive, isLoading: roleLoading } = useRole()
  const clientsQ = useClients(role)
  const dossiersQ = useDossiers(role)
  const mouvQ = useMouvementsIndex(isAdmin)

  const [searchParams, setSearchParams] = useSearchParams()
  const location = useLocation()
  const navigate = useNavigate()
  const locState = location.state as OverlayLocationState

  const [initialFilters] = useState<SavedFilters>(loadSavedFilters)
  const [query, setQuery] = useState(initialFilters.query)
  const q = useDeferredValue(query)
  const [filtre, setFiltre] = useState<Filtre>(initialFilters.filtre)
  const [lieu, setLieu] = useState<Lieu>(initialFilters.lieu)
  const [retardOnly, setRetardOnly] = useState(initialFilters.retardOnly)
  const [boite, setBoite] = useState<number | 'none' | null>(initialFilters.boite)
  const [tri, setTri] = useState<Tri>(initialFilters.tri)
  const [vue, setVue] = useState<Vue>(initialFilters.vue)
  const [exporting, setExporting] = useState(false)
  const [limit, setLimit] = useState(PAGE)
  const [picked, setPicked] = useState<Set<string>>(new Set())
  const [printing, setPrinting] = useState(false)
  const searchRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLUListElement>(null)
  const closingKeyRef = useRef<string | null>(null)
  useEffect(() => {
    closingKeyRef.current = null
  }, [location.key])

  const selectedId = searchParams.get('client')
  const hasSessionOverlay = locState?.geomanOverlay === SESSION_OVERLAY_TOKEN
  const activeModal = hasSessionOverlay ? locState?.modal ?? null : null
  const creating = isAdmin && activeModal === 'create'
  const bulk: 'sortie' | 'retour' | null =
    isAdmin && activeModal === 'bulk-sortie'
      ? 'sortie'
      : isAdmin && activeModal === 'bulk-retour'
        ? 'retour'
        : null

  const openClient = (id: string) => {
    const next = new URLSearchParams(searchParams)
    next.set('client', id)
    navigate(
      { pathname: location.pathname, search: `?${next.toString()}` },
      {
        replace: Boolean(selectedId || activeModal),
        state: { geomanOverlay: SESSION_OVERLAY_TOKEN },
      },
    )
  }

  const openModal = (modal: OverlayModal) => {
    navigate(
      { pathname: location.pathname, search: location.search },
      {
        replace: Boolean(selectedId || activeModal),
        state: { geomanOverlay: SESSION_OVERLAY_TOKEN, modal },
      },
    )
  }

  const closeOverlay = () => {
    if (closingKeyRef.current === location.key) return
    if (hasSessionOverlay) {
      closingKeyRef.current = location.key
      navigate(-1)
    } else if (selectedId) {
      closingKeyRef.current = location.key
      const next = new URLSearchParams(searchParams)
      next.delete('client')
      setSearchParams(next, { replace: true })
    }
  }

  // Persiste les filtres dans la session de l'onglet (utile après un retour d'appel ou de Google Maps)
  useEffect(() => {
    try {
      const payload: SavedFilters = { query, filtre, lieu, retardOnly, boite, tri, vue }
      sessionStorage.setItem(FILTERS_STORAGE_KEY, JSON.stringify(payload))
    } catch {
      // Stockage indisponible (navigation privée stricte)
    }
  }, [query, filtre, lieu, retardOnly, boite, tri, vue])

  // Focus automatique uniquement sur ordinateur (évite d'ouvrir le clavier sur téléphone/tablette)
  useEffect(() => {
    if (typeof window !== 'undefined' && window.matchMedia('(pointer: fine)').matches && !selectedId && !activeModal) {
      searchRef.current?.focus()
    }
  }, [])

  useEffect(() => {
    if (!isAdmin) {
      setPicked(new Set())
      setPrinting(false)
      setRetardOnly(false)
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
      toast.success(`Export terminé : ${n.clients} clients, ${n.dossiers} dossiers, ${n.mouvements} mouvements`)
    } catch (err) {
      toast.error(formatError(err, 'Export impossible. Vérifiez votre connexion puis réessayez.'))
    } finally {
      setExporting(false)
    }
  }

  // Rattache chaque dossier à son client par nom normalisé
  const rows = useMemo<ClientRow[]>(() => {
    const byName = new Map<string, Dossier[]>()
    for (const d of dossiersQ.data ?? []) {
      const k = norm(d.nom)
      const list = byName.get(k)
      list ? list.push(d) : byName.set(k, [d])
    }
    const now = Date.now()
    return (clientsQ.data ?? []).map(c => {
      const dossiers = (byName.get(norm(c.nom)) ?? []).sort((a, b) => b.created_at.localeCompare(a.created_at))
      const statuts = dossiers.map(statutOf)
      const statut: Statut | null = statuts.includes('actif') ? 'actif' : statuts.includes('instance') ? 'instance' : statuts.length ? 'archive' : null
      const haystack = norm([
        c.nom,
        c.code,
        c.numero,
        c.boite && `boite ${c.boite}`,
        c.adresse,
        c.telephone,
        isAdmin ? c.observation : null,
        ...dossiers.map(d => `${d.id} ${isAdmin ? (d.observations ?? '') : ''}`),
      ].join(' '))
      const sortiLe = isAdmin && !c.en_archive ? mouvQ.data?.lastSortie.get(c.id) ?? null : null
      const joursSorti = sortiLe ? Math.floor((now - new Date(sortiLe).getTime()) / DAY) : null
      return { ...c, dossiers, statut, haystack, sortiLe, joursSorti, enRetard: isAdmin && (joursSorti ?? 0) > OVERDUE_DAYS }
    })
  }, [clientsQ.data, dossiersQ.data, mouvQ.data, isAdmin])

  const counts = useMemo(() => {
    const c: Record<Filtre, number> = { tous: rows.length, actif: 0, instance: 0, archive: 0 }
    for (const r of rows) if (r.statut) c[r.statut]++
    return c
  }, [rows])
  const sortis = useMemo(() => rows.filter(r => !r.en_archive).length, [rows])
  const enRetard = useMemo(() => rows.filter(r => r.enRetard).length, [rows])

  const filtered = useMemo(() => {
    const terms = norm(q).split(' ').filter(Boolean)
    const list = rows.filter(r =>
      (filtre === 'tous' || r.statut === filtre)
      && (lieu === 'tous' || (lieu === 'in') === r.en_archive)
      && (!retardOnly || r.enRetard)
      && (boite === null || (boite === 'none' ? !r.boite : r.boite === boite))
      && terms.every(t => r.haystack.includes(t)))
    const byName = (a: ClientRow, b: ClientRow) => a.nom.localeCompare(b.nom, 'fr', { sensitivity: 'base' })
    if (retardOnly) return list.sort((a, b) => (b.joursSorti ?? 0) - (a.joursSorti ?? 0))
    if (tri === 'numero') return list.sort((a, b) => byNum(a.numero, b.numero) || byName(a, b))
    if (tri === 'boite') return list.sort((a, b) => byNum(a.boite || null, b.boite || null) || byNum(a.numero, b.numero) || byName(a, b))
    if (tri === 'nom') return list.sort(byName)
    if (tri === 'adresse') return list.sort((a, b) => {
      const aa = a.adresse?.trim() || ""
      const bb = b.adresse?.trim() || ""
      if (aa && !bb) return -1
      if (!aa && bb) return 1
      return aa.localeCompare(bb, 'fr', { sensitivity: 'base' }) || byName(a, b)
    })
    return list.sort((a, b) => b.created_at.localeCompare(a.created_at))
  }, [rows, q, filtre, lieu, retardOnly, boite, tri])

  useEffect(() => setLimit(PAGE), [q, filtre, lieu, retardOnly, boite, tri])

  const selected = rows.find(r => r.id === selectedId) ?? null
  const loading = roleLoading || clientsQ.isLoading || dossiersQ.isLoading
  const error = clientsQ.error || dossiersQ.error
  const pickedRows = rows.filter(r => picked.has(r.id))
  const showBulk = Boolean(isAdmin && bulk && pickedRows.length > 0)

  // Nettoie un identifiant ?client= obsolète (ex. client supprimé ou lien invalide)
  useEffect(() => {
    if (!loading && !clientsQ.isFetching && !error && selectedId && !selected) {
      const next = new URLSearchParams(searchParams)
      next.delete('client')
      setSearchParams(next, { replace: true })
    }
  }, [loading, clientsQ.isFetching, error, selectedId, selected, searchParams, setSearchParams])

  const overlayOpen = Boolean(selected || creating || showBulk)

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
      else if (e.key === 'Escape') setPicked(new Set())
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [overlayOpen, isAdmin, vue, location.pathname, location.search, selectedId, activeModal])

  const togglePick = (id: string) => setPicked(p => {
    const next = new Set(p)
    next.has(id) ? next.delete(id) : next.add(id)
    return next
  })
  const visible = filtered.slice(0, limit)
  const allPicked = visible.length > 0 && visible.every(r => picked.has(r.id))
  const pickAll = () => setPicked(p => {
    const next = new Set(p)
    visible.forEach(r => (allPicked ? next.delete(r.id) : next.add(r.id)))
    return next
  })

  const hasFilters = filtre !== 'tous' || lieu !== 'tous' || retardOnly || boite !== null
  const resetFilters = () => { setFiltre('tous'); setLieu('tous'); setRetardOnly(false); setBoite(null); setQuery('') }

  return (
    <div className="shell">
      <header className="topbar">
        <div className="brand">
          <span className="brand-mark" aria-hidden>
            <svg viewBox="0 0 24 24" width="18" height="18"><path d="M12 2 3 7v10l9 5 9-5V7z M3 7l9 5 9-5 M12 12v10" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /></svg>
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
            <LogOut size={17} aria-hidden />
          </button>
        </div>
      </header>

      <main className="content">
        <section className="hero">
          <div>
            <h1>Clients</h1>
            <p className="muted">
              {loading ? 'Chargement…' : <><span className="num">{rows.length}</span> clients · <span className="num">{dossiersQ.data?.length ?? 0}</span> dossiers · <span className="num">{sortis}</span> sortis</>}
            </p>
          </div>
          {isAdmin && (
            <div className="hero-actions">
              <button className="btn-secondary" onClick={runExport} disabled={exporting || loading}>
                <Download size={16} aria-hidden /> {exporting ? 'Export en cours…' : 'Exporter en CSV'}
              </button>
              <button className="btn-primary fab" onClick={() => openModal('create')} title="Raccourci : N">
                <Plus size={17} aria-hidden /> Nouveau client
              </button>
            </div>
          )}
        </section>

        {isAdmin && enRetard > 0 && !retardOnly && (
          <div className="alert" role="status">
            <AlertTriangle size={18} aria-hidden />
            <span>
              <strong>{enRetard} dossier{enRetard > 1 ? 's' : ''} sorti{enRetard > 1 ? 's' : ''} depuis plus de {OVERDUE_DAYS} jours.</strong>{' '}
              Pensez à {enRetard > 1 ? 'les' : 'le'} récupérer.
            </span>
            <button className="btn-secondary small" onClick={() => { setRetardOnly(true); setVue('liste') }}>Voir les retards</button>
          </div>
        )}

        <div className="search">
          <Search size={19} className="search-icon" aria-hidden />
          <input
            ref={searchRef}
            type="search"
            value={query}
            onChange={e => { setQuery(e.target.value); if (vue === 'boites') setVue('liste') }}
            placeholder="Nom, code, n° de classement, adresse, téléphone, n° de dossier…"
            aria-label="Rechercher un client"
          />
          {query ? (
            <button className="search-clear" onClick={() => { setQuery(''); searchRef.current?.focus() }} aria-label="Effacer la recherche"><X size={16} aria-hidden /></button>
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
              {([['tous', 'Partout', rows.length], ['in', 'En archive', rows.length - sortis], ['out', 'Sortis', sortis]] as const).map(([k, label, n]) => (
                <button key={k} aria-pressed={lieu === k} onClick={() => setLieu(k)}>
                  {label}<span className="chip-n">{n}</span>
                </button>
              ))}
            </div>
            <div className="segmented" role="group" aria-label="Affichage">
              <button aria-pressed={vue === 'liste'} onClick={() => setVue('liste')} title="Liste (V)"><List size={15} aria-hidden /> Liste</button>
              <button aria-pressed={vue === 'boites'} onClick={() => setVue('boites')} title="Boîtes (V)"><LayoutGrid size={15} aria-hidden /> Boîtes</button>
            </div>
          </div>
        </div>

        {(retardOnly || boite !== null) && (
          <div className="active-filters">
            {retardOnly && (
              <button className="filter-tag warn-tag" onClick={() => setRetardOnly(false)} aria-label="Retirer le filtre En retard">
                En retard (+{OVERDUE_DAYS} j) <X size={13} aria-hidden />
              </button>
            )}
            {boite !== null && (
              <button className="filter-tag" onClick={() => setBoite(null)} aria-label="Retirer le filtre de boîte">
                {boite === 'none' ? 'Non rangés' : `Boîte ${boite}`} <X size={13} aria-hidden />
              </button>
            )}
          </div>
        )}

        {error ? (
          <div className="empty" role="alert">
            <strong>Impossible de charger les données</strong>
            <span className="muted">{formatError(error, 'Vérifiez votre connexion, puis réessayez.')}</span>
            <button className="btn-secondary" onClick={() => { clientsQ.refetch(); dossiersQ.refetch() }}>Réessayer</button>
          </div>
        ) : loading ? (
          <ul className="list" aria-busy="true" aria-label="Chargement">{Array.from({ length: 8 }, (_, i) => <li key={i} className="row skeleton" />)}</ul>
        ) : vue === 'boites' ? (
          <BoxesView rows={rows} isAdmin={isAdmin} onOpen={b => { setBoite(b ?? 'none'); setTri('numero'); setVue('liste') }} />
        ) : filtered.length === 0 ? (
          <div className="empty">
            <strong>Aucun client trouvé</strong>
            <span className="muted">{query ? `Aucun résultat pour « ${query} ».` : 'Aucun client ne correspond à ces filtres.'}</span>
            <div className="empty-actions">
              {hasFilters && <button className="btn-secondary" onClick={resetFilters}>Effacer les filtres</button>}
              {isAdmin && (
                <button className="btn-secondary" onClick={() => openModal('create')}><Plus size={15} aria-hidden /> Créer {query ? `« ${query} »` : 'un client'}</button>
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
              <p className="result-count">{filtered.length} résultat{filtered.length > 1 ? 's' : ''}</p>
              <select className="sort" value={retardOnly ? 'retard' : tri} disabled={retardOnly}
                onChange={e => setTri(e.target.value as Tri)} aria-label="Trier par">
                {retardOnly && <option value="retard">Plus anciennes sorties</option>}
                <option value="numero">N° de classement</option>
                <option value="boite">Boîte</option>
                <option value="nom">Nom (A → Z)</option>
                <option value="adresse">Adresse (A → Z)</option>
                <option value="recent">Plus récents</option>
              </select>
            </div>
            <ul className="list" ref={listRef}>
              {visible.map(r => (
                <li key={r.id} className={`row-wrap ${selectedId === r.id ? 'active' : ''} ${picked.has(r.id) ? 'picked' : ''}`}>
                  {isAdmin && (
                    <label className="check">
                      <input type="checkbox" checked={picked.has(r.id)} onChange={() => togglePick(r.id)} aria-label={`Sélectionner ${r.nom}`} />
                    </label>
                  )}
                  <button className="row" onClick={() => openClient(r.id)}>
                    <span className="file-no">
                      <span className="num">{r.numero ?? '—'}</span>
                      <span className="file-box">{r.boite ? `B${r.boite}` : 'Non rangé'}</span>
                    </span>
                    <span className="row-main">
                      <span className="row-name"><span className="truncate">{r.nom}</span>{r.code && <span className="row-code mono">{r.code}</span>}</span>
                      <span className="row-sub">{r.adresse || 'Adresse non renseignée'}{r.telephone && <> · <span className="num">{r.telephone}</span></>}</span>
                    </span>
                    <span className="row-meta">
                      <span className="row-badges">
                        {!r.en_archive && (
                          <span className={`badge ${r.enRetard ? 'late' : 'out'}`} title={r.sortiLe ? `Sorti le ${fmtDate(r.sortiLe)}` : undefined}>
                            {r.enRetard ? <AlertTriangle size={12} aria-hidden /> : <ArrowUpFromLine size={12} aria-hidden />}
                            {r.enRetard ? `Sorti · ${r.joursSorti} j` : 'Sorti'}
                          </span>
                        )}
                        {r.statut && <span className={`badge ${r.statut}`}>{STATUT_LABEL[r.statut]}</span>}
                      </span>
                      <span className="row-count">{r.dossiers.length} dossier{r.dossiers.length > 1 ? 's' : ''}</span>
                    </span>
                  </button>
                </li>
              ))}
            </ul>
            {filtered.length > limit && (
              <button className="btn-secondary more" onClick={() => setLimit(l => l + PAGE)}>
                Afficher plus ({filtered.length - limit} restants)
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
          <span className="bulk-count"><Check size={15} aria-hidden /> {picked.size} sélectionné{picked.size > 1 ? 's' : ''}</span>
          <div className="bulk-actions">
            <button className="btn-bulk" onClick={() => openModal('bulk-sortie')}><ArrowUpFromLine size={15} aria-hidden /> Sortir</button>
            <button className="btn-bulk" onClick={() => openModal('bulk-retour')}><ArrowDownToLine size={15} aria-hidden /> Remettre en archive</button>
            <button className="btn-bulk" onClick={() => setPrinting(true)}><Printer size={15} aria-hidden /> Imprimer les étiquettes</button>
            <button className="btn-bulk icon" onClick={() => setPicked(new Set())} aria-label="Vider la sélection"><X size={16} aria-hidden /></button>
          </div>
        </div>
      )}

      {selected && <ClientDetail client={selected} motifs={mouvQ.data?.motifs ?? []} isAdmin={isAdmin} onClose={closeOverlay} />}
      {creating && (
        <ClientForm
          initialName={query}
          existing={rows}
          onClose={closeOverlay}
          onCreated={id => { setQuery(''); openClient(id) }}
          onOpenExisting={id => openClient(id)}
        />
      )}
      {showBulk && bulk && (
        <BulkMoveDialog type={bulk} clients={pickedRows} motifs={mouvQ.data?.motifs ?? []}
          onClose={closeOverlay} onDone={() => { setPicked(new Set()); closeOverlay() }} />
      )}
      {isAdmin && printing && <PrintLabels clients={pickedRows} onDone={() => setPrinting(false)} />}
    </div>
  )
}
