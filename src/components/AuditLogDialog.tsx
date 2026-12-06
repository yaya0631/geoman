import { useEffect, useMemo, useState } from 'react'
import { createPortal } from 'react-dom'
import { Search, X } from 'lucide-react'
import { formatError } from '@/lib/errors'
import {
  auditActionBadgeClass,
  auditActionLabel,
  auditFieldLabel,
  fmtDateTimeFr,
  formatAuditValue,
} from '@/lib/audit'
import type { AuditAction, AuditEntityType, AuditLogItem } from '@/lib/supabase'
import { useAuditLog } from '@/hooks/useData'
import { useDialog } from '@/hooks/useDialog'

type Props = {
  onClose: () => void
  onOpenClient: (clientId: string) => void
}

const ACTION_OPTIONS: { value: 'all' | AuditAction; label: string }[] = [
  { value: 'all', label: 'Toutes les actions' },
  { value: 'create', label: 'Créations' },
  { value: 'update', label: 'Modifications' },
  { value: 'unlock', label: 'Déverrouillages' },
  { value: 'relock', label: 'Reverrouillages' },
  { value: 'trash', label: 'Mises en corbeille' },
  { value: 'restore', label: 'Restaurations' },
  { value: 'purge', label: 'Suppressions définitives' },
]

export default function AuditLogDialog({ onClose, onOpenClient }: Props) {
  const ref = useDialog<HTMLDivElement>(onClose)
  const [action, setAction] = useState<'all' | AuditAction>('all')
  const [entityType, setEntityType] = useState<'all' | AuditEntityType>('all')
  const [query, setQuery] = useState('')
  const [debouncedQuery, setDebouncedQuery] = useState('')

  useEffect(() => {
    if (query === '') {
      setDebouncedQuery('')
      return
    }
    const t = setTimeout(() => setDebouncedQuery(query), 180)
    return () => clearTimeout(t)
  }, [query])

  const logQ = useAuditLog({ action, entityType, query: debouncedQuery }, true)

  const items = useMemo<AuditLogItem[]>(() => {
    const pages = logQ.data?.pages ?? []
    const seen = new Set<string>()
    const out: AuditLogItem[] = []
    for (const page of pages) {
      for (const item of page.items) {
        if (!seen.has(item.id)) {
          seen.add(item.id)
          out.push(item)
        }
      }
    }
    return out
  }, [logQ.data])

  const total = logQ.data?.pages[0]?.total ?? 0
  const remaining = Math.max(0, total - items.length)

  return createPortal(
    <div className="overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <div ref={ref} className="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="audit-title">
        <div className="modal-head">
          <h2 id="audit-title">Journal des modifications</h2>
          <button type="button" className="btn-ghost icon" onClick={onClose} aria-label="Fermer le journal">
            <X size={16} strokeWidth={1.5} aria-hidden />
          </button>
        </div>

        <div className="audit-filters">
          <div className="audit-search">
            <Search size={16} strokeWidth={1.5} className="audit-search-icon" aria-hidden />
            <input
              type="search"
              value={query}
              onChange={e => setQuery(e.target.value)}
              placeholder="Client, n° de dossier, admin, motif…"
              aria-label="Filtrer le journal des modifications"
            />
          </div>
          <select
            className="sort"
            value={action}
            onChange={e => setAction(e.target.value as 'all' | AuditAction)}
            aria-label="Filtrer par action"
          >
            {ACTION_OPTIONS.map(o => (
              <option key={o.value} value={o.value}>{o.label}</option>
            ))}
          </select>
          <div className="segmented" role="group" aria-label="Type d'élément">
            {([['all', 'Tout'], ['client', 'Clients'], ['dossier', 'Dossiers']] as const).map(([val, label]) => (
              <button
                key={val}
                type="button"
                aria-pressed={entityType === val}
                onClick={() => setEntityType(val)}
              >
                {label}
              </button>
            ))}
          </div>
        </div>

        {logQ.isLoading && !logQ.data ? (
          <p className="muted small-text">Chargement du journal…</p>
        ) : logQ.error ? (
          <div className="empty" role="alert">
            <strong>Impossible de charger le journal</strong>
            <span className="muted">{formatError(logQ.error)}</span>
            <button type="button" className="btn-secondary small" onClick={() => logQ.refetch()}>Réessayer</button>
          </div>
        ) : items.length === 0 ? (
          <div className="empty compact-empty">
            <strong>Aucune entrée dans le journal</strong>
            <span className="muted small-text">
              {query || action !== 'all' || entityType !== 'all'
                ? 'Aucun événement ne correspond à ces filtres'
                : 'Les créations, modifications, déverrouillages et suppressions apparaîtront ici'}
            </span>
          </div>
        ) : (
          <>
            <p className="result-count">
              {total} événement{total > 1 ? 's' : ''}
              {logQ.isFetching && !logQ.isFetchingNextPage ? ' · Mise à jour…' : ''}
            </p>
            <ul className="audit-list">
              {items.map(entry => (
                <li key={entry.id} className="audit-item">
                  <div className="audit-item-head">
                    <span className={`badge ${auditActionBadgeClass(entry.action)}`}>
                      {auditActionLabel(entry.action, entry.entity_type)}
                    </span>
                    {entry.client_id && entry.client_active ? (
                      <button
                        type="button"
                        className="link audit-entity-link"
                        onClick={() => onOpenClient(entry.client_id!)}
                      >
                        {entry.entity_label || entry.entity_id}
                      </button>
                    ) : (
                      <span className="audit-entity-label">
                        {entry.entity_label || entry.entity_id}
                        {entry.client_in_trash && <span className="muted small-text"> (en corbeille)</span>}
                      </span>
                    )}
                  </div>

                  {entry.reason && (
                    <p className="audit-reason">Motif : {entry.reason}</p>
                  )}

                  {entry.changes.length > 0 && (
                    <ul className="audit-changes">
                      {entry.changes.map((c, idx) => (
                        <li key={`${c.field}-${idx}`}>
                          <span className="audit-field">{auditFieldLabel(c.field)} :</span>{' '}
                          {entry.action === 'update' ? (
                            <>
                              <span className="audit-before">{formatAuditValue(c.field, c.before)}</span>
                              <span className="audit-arrow" aria-hidden> → </span>
                              <span className="audit-after">{formatAuditValue(c.field, c.after)}</span>
                            </>
                          ) : (
                            <span className="audit-after">
                              {formatAuditValue(c.field, c.after !== null ? c.after : c.before)}
                            </span>
                          )}
                        </li>
                      ))}
                    </ul>
                  )}

                  <span className="muted small-text">
                    {fmtDateTimeFr(entry.created_at)}
                    {entry.actor_email ? ` · ${entry.actor_email}` : ''}
                  </span>
                </li>
              ))}
            </ul>
            {logQ.hasNextPage && remaining > 0 && (
              <button
                type="button"
                className="btn-secondary more"
                disabled={logQ.isFetchingNextPage}
                onClick={() => logQ.fetchNextPage()}
              >
                {logQ.isFetchingNextPage ? 'Chargement…' : `Afficher plus (${remaining} restants)`}
              </button>
            )}
          </>
        )}
      </div>
    </div>,
    document.body,
  )
}
