import { RotateCcw, Trash2, X } from 'lucide-react'
import toast from 'react-hot-toast'
import { useDialog } from '@/hooks/useDialog'
import { useTrash, useTrashMutations } from '@/hooks/useData'
import { formatError } from '@/lib/errors'
import { fmtDate } from '@/lib/search'

export default function TrashDialog({ onClose }: { onClose: () => void }) {
  const ref = useDialog<HTMLDivElement>(onClose)
  const trashQ = useTrash(true)
  const { restore, purge } = useTrashMutations()
  const busy = restore.isPending || purge.isPending

  const restoreItem = (type: 'client' | 'dossier', id: string) => {
    restore.mutate({ type, id }, {
      onSuccess: () => toast.success('Élément restauré'),
      onError: err => toast.error(formatError(err, 'Restauration impossible.')),
    })
  }

  const purgeItem = (type: 'client' | 'dossier', id: string, label: string) => {
    if (!confirm(`Supprimer définitivement « ${label} » ? Cette action est irréversible.`)) return
    purge.mutate({ type, id }, {
      onSuccess: () => toast.success('Élément supprimé définitivement'),
      onError: err => toast.error(formatError(err, 'Suppression définitive impossible.')),
    })
  }

  return (
    <div className="overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <div ref={ref} className="modal trash-modal" role="dialog" aria-modal="true" aria-labelledby="trash-title">
        <div className="modal-head">
          <div>
            <h2 id="trash-title">Corbeille</h2>
            <p className="muted small-text">Restauration possible à tout moment. Suppression définitive après 30 jours.</p>
          </div>
          <button className="btn-ghost icon" onClick={onClose} aria-label="Fermer"><X size={18} /></button>
        </div>
        {trashQ.isLoading ? (
          <p className="muted">Chargement…</p>
        ) : trashQ.error ? (
          <div className="empty"><strong>Corbeille indisponible</strong><button className="btn-secondary" onClick={() => trashQ.refetch()}>Réessayer</button></div>
        ) : !trashQ.data?.items.length ? (
          <div className="empty compact"><Trash2 size={24} aria-hidden /><strong>La corbeille est vide</strong></div>
        ) : (
          <ul className="trash-list">
            {trashQ.data.items.map(item => (
              <li key={`${item.type}-${item.id}`}>
                <div className="trash-copy">
                  <span className="trash-kind">{item.type === 'client' ? 'Client' : 'Dossier'}</span>
                  <strong>{item.label}</strong>
                  {item.detail && <span className="muted small-text">{item.detail}</span>}
                  <span className="muted small-text">
                    Supprimé le {fmtDate(item.deleted_at)}
                    {item.type === 'client' && item.dossiers_count > 0 ? ` · ${item.dossiers_count} dossier${item.dossiers_count > 1 ? 's' : ''}` : ''}
                  </span>
                </div>
                <div className="trash-actions">
                  <button className="btn-secondary small" disabled={busy} onClick={() => restoreItem(item.type, item.id)}>
                    <RotateCcw size={14} /> Restaurer
                  </button>
                  {item.can_purge ? (
                    <button className="btn-danger compact" disabled={busy} onClick={() => purgeItem(item.type, item.id, item.label)}>
                      <Trash2 size={14} /> Supprimer définitivement
                    </button>
                  ) : (
                    <span className="retention-note">Définitif le {fmtDate(item.eligible_at)}</span>
                  )}
                </div>
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  )
}
