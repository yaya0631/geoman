import { Archive, Inbox } from 'lucide-react'
import { formatError } from '@/lib/errors'
import type { BoxesSummaryData } from '@/lib/supabase'

export default function BoxesView({
  data,
  loading,
  error,
  isAdmin = true,
  onRetry,
  onOpen,
}: {
  data: BoxesSummaryData | undefined
  loading: boolean
  error: unknown
  isAdmin?: boolean
  onRetry: () => void
  onOpen: (boite: number | null) => void
}) {
  if (error) {
    return (
      <div className="empty" role="alert">
        <strong>Impossible de charger les boîtes</strong>
        <span className="muted">{formatError(error, 'Vérifiez votre connexion, puis réessayez.')}</span>
        <button className="btn-secondary" onClick={onRetry}>Réessayer</button>
      </div>
    )
  }

  if (loading && !data) {
    return (
      <ul className="list" aria-busy="true" aria-label="Chargement des boîtes">
        {Array.from({ length: 6 }, (_, i) => <li key={i} className="row skeleton" />)}
      </ul>
    )
  }

  const boxes = data?.boxes ?? []
  const free = data?.free_numbers ?? { total: 0, label: '' }

  if (boxes.length === 0) {
    return (
      <div className="empty">
        <strong>Aucune boîte enregistrée</strong>
        <span className="muted">Les boîtes apparaîtront dès que des clients seront classés</span>
      </div>
    )
  }

  return (
    <div className="boxes-wrap">
      {isAdmin && free.total > 0 && (
        <p className="free-numbers">
          <strong>{free.total} numéro{free.total > 1 ? 's' : ''} libre{free.total > 1 ? 's' : ''}</strong>
          <span className="mono">{free.label}</span>
        </p>
      )}
      <ul className="boxes">
        {boxes.map(b => (
          <li key={b.boite ?? 'none'}>
            <button className={`box ${b.boite == null ? 'none' : ''}`} onClick={() => onOpen(b.boite)}>
              <span className="box-head">
                {b.boite == null ? <Inbox size={16} strokeWidth={1.5} aria-hidden /> : <Archive size={16} strokeWidth={1.5} aria-hidden />}
                <span>{b.boite == null ? 'Non rangés' : <>Boîte <span className="mono">{b.boite}</span></>}</span>
              </span>
              <span className="box-range mono">
                {b.min_numero != null ? (b.min_numero === b.max_numero ? b.min_numero : `${b.min_numero} – ${b.max_numero}`) : '—'}
              </span>
              <span className="box-foot">
                <span>{b.count} dossier{b.count > 1 ? 's' : ''}</span>
                {b.out_count > 0 && <span className="box-out"><span className="dot instance" /> {b.out_count} sorti{b.out_count > 1 ? 's' : ''}</span>}
              </span>
            </button>
          </li>
        ))}
      </ul>
    </div>
  )
}
