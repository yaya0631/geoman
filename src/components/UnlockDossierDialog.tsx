import { useState } from 'react'
import { createPortal } from 'react-dom'
import { Unlock, X } from 'lucide-react'
import { useDialog } from '@/hooks/useDialog'

type Props = {
  dossierId: string
  pending: boolean
  onConfirm: (reason: string) => void
  onClose: () => void
}

export default function UnlockDossierDialog({ dossierId, pending, onConfirm, onClose }: Props) {
  const ref = useDialog<HTMLFormElement>(onClose)
  const [reason, setReason] = useState('')
  const trimmed = reason.trim()
  const valid = trimmed.length >= 3

  const submit = (e: React.FormEvent) => {
    e.preventDefault()
    if (!valid || pending) return
    onConfirm(trimmed)
  }

  return createPortal(
    <div className="overlay top-overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <form ref={ref} className="modal" onSubmit={submit} role="dialog" aria-modal="true" aria-labelledby="unlock-title">
        <div className="modal-head">
          <h2 id="unlock-title">Déverrouiller le dossier</h2>
          <button type="button" className="btn-ghost icon" onClick={onClose} aria-label="Fermer">
            <X size={16} strokeWidth={1.5} aria-hidden />
          </button>
        </div>

        <p className="muted">
          Le dossier <strong className="mono">{dossierId}</strong> est <strong>Archivé</strong> et <strong>Payé</strong>.
          Indiquez le motif du déverrouillage pour autoriser sa modification. Cette action et votre motif seront enregistrés dans le journal des modifications.
        </p>

        <label className="field">
          <span>Motif du déverrouillage <span className="required" aria-hidden>*</span></span>
          <textarea
            autoFocus
            required
            rows={3}
            minLength={3}
            value={reason}
            onChange={e => setReason(e.target.value)}
            placeholder="Ex. Correction de la date de dépôt, erreur sur le statut de paiement…"
          />
        </label>

        <div className="modal-foot">
          <button type="button" className="btn-secondary" onClick={onClose} disabled={pending}>
            Annuler
          </button>
          <button type="submit" className="btn-primary" disabled={!valid || pending}>
            <Unlock size={16} strokeWidth={1.5} aria-hidden />
            {pending ? 'Déverrouillage…' : 'Confirmer le déverrouillage'}
          </button>
        </div>
      </form>
    </div>,
    document.body,
  )
}
