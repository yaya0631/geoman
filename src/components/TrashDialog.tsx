import { useState } from 'react'
import { createPortal } from 'react-dom'
import toast from 'react-hot-toast'
import { AlertTriangle, Clock, RotateCcw, Trash2, X } from 'lucide-react'
import { formatError } from '@/lib/errors'
import { fmtDateTimeFr } from '@/lib/audit'
import { fmtDate } from '@/lib/search'
import { PAIEMENT_LABEL, STATUT_LABEL, statutOf, type StatutPaiement } from '@/lib/supabase'
import { useTrashList, useTrashMutations } from '@/hooks/useData'
import { useDialog } from '@/hooks/useDialog'

type Props = {
  onClose: () => void
}

type TrashTab = 'clients' | 'dossiers'

export default function TrashDialog({ onClose }: Props) {
  const ref = useDialog<HTMLDivElement>(onClose)
  const trashQ = useTrashList(true)
  const { restoreClient, restoreDossier, purgeClient, purgeDossier } = useTrashMutations()

  const [tab, setTab] = useState<TrashTab>('clients')
  const [purgeKey, setPurgeKey] = useState<string | null>(null)
  const [purgeChecked, setPurgeChecked] = useState(false)

  const clients = trashQ.data?.clients ?? []
  const dossiers = trashQ.data?.dossiers ?? []
  const retentionDays = trashQ.data?.retention_days ?? 30
  const busy = restoreClient.isPending || restoreDossier.isPending || purgeClient.isPending || purgeDossier.isPending

  const startPurge = (key: string) => {
    setPurgeKey(key)
    setPurgeChecked(false)
  }

  const cancelPurge = () => {
    setPurgeKey(null)
    setPurgeChecked(false)
  }

  const handleRestoreClient = (id: string, nom: string) => {
    restoreClient.mutate(id, {
      onSuccess: res => {
        const extra = res.dossiers_restored > 0
          ? ` (+${res.dossiers_restored} dossier${res.dossiers_restored > 1 ? 's' : ''})`
          : ''
        toast.success(`Client « ${nom} » restauré${extra}`)
        cancelPurge()
      },
      onError: err => toast.error(formatError(err, 'Impossible de restaurer ce client.')),
    })
  }

  const handleRestoreDossier = (id: string) => {
    restoreDossier.mutate(id, {
      onSuccess: () => {
        toast.success(`Dossier « ${id} » restauré`)
        cancelPurge()
      },
      onError: err => toast.error(formatError(err, 'Impossible de restaurer ce dossier.')),
    })
  }

  const handlePurgeClient = (id: string, nom: string) => {
    if (!purgeChecked) return
    purgeClient.mutate(id, {
      onSuccess: () => {
        toast.success(`Client « ${nom} » supprimé définitivement`)
        cancelPurge()
      },
      onError: err => toast.error(formatError(err, 'Impossible de supprimer définitivement ce client.')),
    })
  }

  const handlePurgeDossier = (id: string) => {
    if (!purgeChecked) return
    purgeDossier.mutate(id, {
      onSuccess: () => {
        toast.success(`Dossier « ${id} » supprimé définitivement`)
        cancelPurge()
      },
      onError: err => toast.error(formatError(err, 'Impossible de supprimer définitivement ce dossier.')),
    })
  }

  return createPortal(
    <div className="overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <div ref={ref} className="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="trash-title">
        <div className="modal-head">
          <h2 id="trash-title">Corbeille</h2>
          <button type="button" className="btn-ghost icon" onClick={onClose} aria-label="Fermer la corbeille">
            <X size={16} strokeWidth={1.5} aria-hidden />
          </button>
        </div>

        <p className="info-banner small-text">
          <Clock size={16} strokeWidth={1.5} aria-hidden />
          <span>
            Les éléments placés dans la corbeille sont masqués de l&apos;application et restent récupérables pendant <strong>{retentionDays} jours</strong>.
            Aucune suppression automatique n&apos;a lieu : seule une suppression définitive manuelle est possible après {retentionDays} jours.
          </span>
        </p>

        <div className="segmented" role="tablist" aria-label="Éléments dans la corbeille">
          <button
            type="button"
            role="tab"
            aria-selected={tab === 'clients'}
            aria-pressed={tab === 'clients'}
            onClick={() => { setTab('clients'); cancelPurge() }}
          >
            Clients <span className="chip-n">{clients.length}</span>
          </button>
          <button
            type="button"
            role="tab"
            aria-selected={tab === 'dossiers'}
            aria-pressed={tab === 'dossiers'}
            onClick={() => { setTab('dossiers'); cancelPurge() }}
          >
            Dossiers individuels <span className="chip-n">{dossiers.length}</span>
          </button>
        </div>

        {trashQ.isLoading ? (
          <p className="muted small-text">Chargement de la corbeille…</p>
        ) : trashQ.error ? (
          <div className="empty" role="alert">
            <strong>Impossible de charger la corbeille</strong>
            <span className="muted">{formatError(trashQ.error)}</span>
            <button type="button" className="btn-secondary small" onClick={() => trashQ.refetch()}>Réessayer</button>
          </div>
        ) : tab === 'clients' ? (
          clients.length === 0 ? (
            <div className="empty compact-empty">
              <strong>Aucun client dans la corbeille</strong>
              <span className="muted small-text">Les clients supprimés apparaîtront ici et pourront être restaurés à tout moment</span>
            </div>
          ) : (
            <ul className="trash-list">
              {clients.map(c => {
                const key = `client:${c.id}`
                const confirming = purgeKey === key
                return (
                  <li key={c.id} className="trash-item">
                    <div className="trash-item-main">
                      <div className="trash-item-title">
                        <strong>{c.nom}</strong>
                        {c.numero != null && <span className="mono small-text">N° {c.numero}</span>}
                        {c.boite ? <span className="mono small-text">Boîte {c.boite}</span> : null}
                        {c.code && <span className="mono small-text">{c.code}</span>}
                      </div>
                      <p className="muted small-text">
                        {c.adresse || 'Adresse non renseignée'}
                        {c.dossiers_count > 0 && ` · ${c.dossiers_count} dossier${c.dossiers_count > 1 ? 's' : ''} lié${c.dossiers_count > 1 ? 's' : ''} inclus`}
                      </p>
                      <p className="muted small-text">
                        Mis en corbeille le {fmtDateTimeFr(c.trashed_at)}
                        {c.trashed_by ? ` par ${c.trashed_by}` : ''}
                      </p>
                      <div className="trash-item-badges">
                        <span className={`badge ${c.can_purge ? 'unpaid-3m' : 'archive'}`}>
                          {c.can_purge
                            ? `Supprimable définitivement (${c.days_in_trash} j)`
                            : `Suppression définitive dans ${c.days_remaining} jour${c.days_remaining > 1 ? 's' : ''}`}
                        </span>
                      </div>
                    </div>

                    <div className="trash-item-actions">
                      <button
                        type="button"
                        className="btn-secondary small"
                        disabled={busy}
                        onClick={() => handleRestoreClient(c.id, c.nom)}
                      >
                        <RotateCcw size={16} strokeWidth={1.5} aria-hidden /> Restaurer
                      </button>
                      <button
                        type="button"
                        className="btn-danger-outline small"
                        disabled={!c.can_purge || busy}
                        title={c.can_purge ? 'Supprimer définitivement ce client' : `Disponible dans ${c.days_remaining} jour(s)`}
                        onClick={() => (confirming ? cancelPurge() : startPurge(key))}
                      >
                        <Trash2 size={16} strokeWidth={1.5} aria-hidden /> Supprimer définitivement
                      </button>
                    </div>

                    {confirming && c.can_purge && (
                      <div className="purge-confirm" role="alert">
                        <p className="small-text">
                          <AlertTriangle size={16} strokeWidth={1.5} aria-hidden />{' '}
                          <strong>Action irréversible :</strong> le client « {c.nom} »
                          {c.dossiers_count > 0 ? ` et ses ${c.dossiers_count} dossier${c.dossiers_count > 1 ? 's' : ''} inclus` : ''} seront définitivement effacés de la base de données.
                        </p>
                        <label className="purge-check">
                          <input
                            type="checkbox"
                            checked={purgeChecked}
                            onChange={e => setPurgeChecked(e.target.checked)}
                          />
                          <span>Je confirme la suppression définitive et irréversible</span>
                        </label>
                        <div className="inline-confirm-actions">
                          <button type="button" className="btn-secondary small" onClick={cancelPurge}>
                            Annuler
                          </button>
                          <button
                            type="button"
                            className="btn-danger-solid small"
                            disabled={!purgeChecked || purgeClient.isPending}
                            onClick={() => handlePurgeClient(c.id, c.nom)}
                          >
                            {purgeClient.isPending ? 'Suppression…' : 'Confirmer la suppression définitive'}
                          </button>
                        </div>
                      </div>
                    )}
                  </li>
                )
              })}
            </ul>
          )
        ) : dossiers.length === 0 ? (
          <div className="empty compact-empty">
            <strong>Aucun dossier individuel dans la corbeille</strong>
            <span className="muted small-text">Les dossiers mis en corbeille séparément apparaîtront ici</span>
          </div>
        ) : (
          <ul className="trash-list">
            {dossiers.map(d => {
              const key = `dossier:${d.id}`
              const confirming = purgeKey === key
              const s = statutOf(d)
              const p: StatutPaiement | null = d.statut_paiement
              return (
                <li key={d.id} className="trash-item">
                  <div className="trash-item-main">
                    <div className="trash-item-title">
                      <strong className="mono">{d.id}</strong>
                      {d.client_nom && <span>{d.client_nom}</span>}
                      <span className={`badge ${s}`}>{STATUT_LABEL[s]}</span>
                      {p && <span className={`badge paiement-${p}`}>{PAIEMENT_LABEL[p]}</span>}
                    </div>
                    {d.observations && <p className="dossier-obs">{d.observations}</p>}
                    <p className="muted small-text">
                      {d.date_depot ? `Dépôt : ${fmtDate(d.date_depot)} · ` : ''}
                      Mis en corbeille le {fmtDateTimeFr(d.trashed_at)}
                      {d.trashed_by ? ` par ${d.trashed_by}` : ''}
                    </p>
                    <div className="trash-item-badges">
                      <span className={`badge ${d.can_purge ? 'unpaid-3m' : 'archive'}`}>
                        {d.can_purge
                          ? `Supprimable définitivement (${d.days_in_trash} j)`
                          : `Suppression définitive dans ${d.days_remaining} jour${d.days_remaining > 1 ? 's' : ''}`}
                      </span>
                      {d.parent_in_trash && (
                        <span className="badge instance">Client parent dans la corbeille (restaurez d&apos;abord le client)</span>
                      )}
                    </div>
                  </div>

                  <div className="trash-item-actions">
                    <button
                      type="button"
                      className="btn-secondary small"
                      disabled={busy || d.parent_in_trash}
                      title={d.parent_in_trash ? "Restaurez d'abord le client associé dans l'onglet Clients" : 'Restaurer ce dossier'}
                      onClick={() => handleRestoreDossier(d.id)}
                    >
                      <RotateCcw size={16} strokeWidth={1.5} aria-hidden /> Restaurer
                    </button>
                    <button
                      type="button"
                      className="btn-danger-outline small"
                      disabled={!d.can_purge || busy}
                      title={d.can_purge ? 'Supprimer définitivement ce dossier' : `Disponible dans ${d.days_remaining} jour(s)`}
                      onClick={() => (confirming ? cancelPurge() : startPurge(key))}
                    >
                      <Trash2 size={16} strokeWidth={1.5} aria-hidden /> Supprimer définitivement
                    </button>
                  </div>

                  {confirming && d.can_purge && (
                    <div className="purge-confirm" role="alert">
                      <p className="small-text">
                        <AlertTriangle size={16} strokeWidth={1.5} aria-hidden />{' '}
                        <strong>Action irréversible :</strong> le dossier <strong className="mono">{d.id}</strong> sera définitivement effacé de la base de données.
                      </p>
                      <label className="purge-check">
                        <input
                          type="checkbox"
                          checked={purgeChecked}
                          onChange={e => setPurgeChecked(e.target.checked)}
                        />
                        <span>Je confirme la suppression définitive et irréversible</span>
                      </label>
                      <div className="inline-confirm-actions">
                        <button type="button" className="btn-secondary small" onClick={cancelPurge}>
                          Annuler
                        </button>
                        <button
                          type="button"
                          className="btn-danger-solid small"
                          disabled={!purgeChecked || purgeDossier.isPending}
                          onClick={() => handlePurgeDossier(d.id)}
                        >
                          {purgeDossier.isPending ? 'Suppression…' : 'Confirmer la suppression définitive'}
                        </button>
                      </div>
                    </div>
                  )}
                </li>
              )
            })}
          </ul>
        )}
      </div>
    </div>,
    document.body,
  )
}
