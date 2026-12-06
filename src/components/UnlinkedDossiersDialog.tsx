import { useEffect, useState } from 'react'
import { createPortal } from 'react-dom'
import { useQuery } from '@tanstack/react-query'
import toast from 'react-hot-toast'
import { CheckCircle2, Link2, Lock, Search, X } from 'lucide-react'
import { formatError, toAppError } from '@/lib/errors'
import { fmtDate } from '@/lib/search'
import {
  PAIEMENT_LABEL,
  STATUT_LABEL,
  statutOf,
  supabase,
  type ClientsSearchPage,
  type StatutPaiement,
  type UnlinkedClientCandidate,
  type UnlinkedDossierItem,
} from '@/lib/supabase'
import { useLinkDossierMutation, useUnlinkedDossiers } from '@/hooks/useData'
import { useDialog } from '@/hooks/useDialog'

type Props = {
  onClose: () => void
  onOpenClient: (clientId: string) => void
}

function UnlinkedDossierCard({
  dossier,
  onOpenClient,
}: {
  dossier: UnlinkedDossierItem
  onOpenClient: (clientId: string) => void
}) {
  const linkM = useLinkDossierMutation()
  const [query, setQuery] = useState('')
  const [debouncedQuery, setDebouncedQuery] = useState('')
  const [selected, setSelected] = useState<UnlinkedClientCandidate | null>(() =>
    dossier.suggestions.length === 1 && dossier.suggestions[0].exact_match ? dossier.suggestions[0] : null,
  )

  useEffect(() => {
    if (query.trim() === '') {
      setDebouncedQuery('')
      return
    }
    const t = setTimeout(() => setDebouncedQuery(query.trim()), 180)
    return () => clearTimeout(t)
  }, [query])

  const searchQ = useQuery<UnlinkedClientCandidate[]>({
    queryKey: ['unlinked-client-picker', dossier.id, debouncedQuery],
    enabled: debouncedQuery.length > 0,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('search_clients', {
        p_query: debouncedQuery,
        p_filtre: 'tous',
        p_lieu: 'tous',
        p_retard_only: false,
        p_boite_mode: 'all',
        p_boite: null,
        p_tri: 'nom',
        p_limit: 8,
        p_offset: 0,
        p_impayes_only: false,
      })
      if (error) throw toAppError(error, 'Impossible de rechercher un client.')
      const page = (data ?? { total: 0, items: [] }) as ClientsSearchPage
      return page.items.map(c => ({
        id: c.id,
        nom: c.nom,
        numero: c.numero,
        boite: c.boite,
        code: c.code,
        adresse: c.adresse,
      }))
    },
  })

  const s = statutOf(dossier)
  const p: StatutPaiement | null = dossier.statut_paiement
  const candidates: UnlinkedClientCandidate[] = debouncedQuery ? (searchQ.data ?? []) : dossier.suggestions

  const handleLink = () => {
    if (!selected) return
    linkM.mutate(
      { dossierId: dossier.id, clientId: selected.id },
      {
        onSuccess: res => {
          toast.success(`Dossier « ${res.dossier_id} » rattaché à « ${res.client_nom} »`)
        },
        onError: err => toast.error(formatError(err, 'Impossible de rattacher ce dossier.')),
      },
    )
  }

  return (
    <li className="unlinked-card">
      <div className="trash-item-main">
        <div className="trash-item-title">
          <strong className="mono">{dossier.id}</strong>
          <span>{dossier.nom}</span>
          <span className={`badge ${s}`}>{STATUT_LABEL[s]}</span>
          {p && <span className={`badge paiement-${p}`}>{PAIEMENT_LABEL[p]}</span>}
          {dossier.is_locked && (
            <span className="badge locked" title="Le verrouillage sera conservé intact après rattachement">
              <Lock size={14} strokeWidth={1.5} aria-hidden /> Verrouillé
            </span>
          )}
        </div>
        {dossier.observations && <p className="dossier-obs">{dossier.observations}</p>}
        <p className="muted small-text">
          {dossier.endroit ? `${dossier.endroit} · ` : ''}
          {dossier.date_depot ? `Dépôt : ${fmtDate(dossier.date_depot)}` : `Créé le ${fmtDate(dossier.created_at)}`}
        </p>
      </div>

      <div className="unlinked-picker">
        <div className="audit-search">
          <Search size={16} strokeWidth={1.5} className="audit-search-icon" aria-hidden />
          <input
            type="search"
            value={query}
            onChange={e => setQuery(e.target.value)}
            placeholder="Rechercher le client par nom, n°, code ou adresse…"
            aria-label={`Rechercher le client pour le dossier ${dossier.id}`}
          />
        </div>

        <p className="muted small-text">
          {debouncedQuery
            ? searchQ.isLoading
              ? 'Recherche…'
              : `Résultats pour « ${debouncedQuery} » :`
            : candidates.length > 0
              ? 'Clients correspondants suggérés :'
              : 'Aucune correspondance automatique. Utilisez la barre de recherche ci-dessus pour choisir le client.'}
        </p>

        {searchQ.error && (
          <p className="field-error" role="alert">{formatError(searchQ.error)}</p>
        )}

        {candidates.length > 0 && (
          <ul className="unlinked-candidates">
            {candidates.map(c => {
              const isSelected = selected?.id === c.id
              return (
                <li key={c.id} className={`unlinked-candidate ${isSelected ? 'selected' : ''}`}>
                  <button
                    type="button"
                    className="unlinked-candidate-btn"
                    aria-pressed={isSelected}
                    onClick={() => setSelected(c)}
                  >
                    <span className="unlinked-candidate-main">
                      <strong>{c.nom}</strong>
                      {c.exact_match && <span className="badge actif">Nom identique</span>}
                    </span>
                    <span className="muted small-text">
                      {c.numero != null ? `N° ${c.numero}` : 'Sans n°'}
                      {c.boite ? ` · Boîte ${c.boite}` : ''}
                      {c.code ? ` · ${c.code}` : ''}
                      {c.adresse ? ` · ${c.adresse}` : ''}
                    </span>
                  </button>
                  <button
                    type="button"
                    className="btn-ghost small"
                    onClick={() => onOpenClient(c.id)}
                    title={`Ouvrir la fiche de ${c.nom}`}
                  >
                    Fiche
                  </button>
                </li>
              )
            })}
          </ul>
        )}

        <div className="modal-foot">
          <button
            type="button"
            className="btn-primary"
            disabled={!selected || linkM.isPending}
            onClick={handleLink}
          >
            <Link2 size={16} strokeWidth={1.5} aria-hidden />
            {linkM.isPending
              ? 'Rattachement…'
              : selected
                ? `Rattacher à « ${selected.nom} »`
                : 'Sélectionnez un client ci-dessus'}
          </button>
        </div>
      </div>
    </li>
  )
}

export default function UnlinkedDossiersDialog({ onClose, onOpenClient }: Props) {
  const ref = useDialog<HTMLDivElement>(onClose)
  const unlinkedQ = useUnlinkedDossiers(true)
  const items = unlinkedQ.data ?? []

  return createPortal(
    <div className="overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <div ref={ref} className="modal modal-wide" role="dialog" aria-modal="true" aria-labelledby="unlinked-title">
        <div className="modal-head">
          <h2 id="unlinked-title">Dossiers non rattachés</h2>
          <button type="button" className="btn-ghost icon" onClick={onClose} aria-label="Fermer">
            <X size={16} strokeWidth={1.5} aria-hidden />
          </button>
        </div>

        <p className="info-banner small-text">
          <Link2 size={16} strokeWidth={1.5} aria-hidden />
          <span>
            Choisissez la fiche client correspondant à chaque dossier ci-dessous. Une fois rattaché,
            le lien reste permanent et l&apos;opération est enregistrée dans le journal des modifications.
          </span>
        </p>

        {unlinkedQ.isLoading ? (
          <p className="muted small-text">Chargement…</p>
        ) : unlinkedQ.error ? (
          <div className="empty compact-empty" role="alert">
            <strong>Impossible de charger les dossiers non rattachés</strong>
            <span className="muted">{formatError(unlinkedQ.error)}</span>
            <button type="button" className="btn-secondary small" onClick={() => unlinkedQ.refetch()}>Réessayer</button>
          </div>
        ) : items.length === 0 ? (
          <div className="empty compact-empty">
            <CheckCircle2 size={20} strokeWidth={1.5} color="var(--green)" aria-hidden />
            <strong>Tous les dossiers actifs sont rattachés</strong>
            <span className="muted small-text">Il ne reste aucun dossier actif sans fiche client associée</span>
            <button type="button" className="btn-secondary small" onClick={onClose}>Fermer</button>
          </div>
        ) : (
          <ul className="unlinked-list">
            {items.map(d => (
              <UnlinkedDossierCard key={d.id} dossier={d} onOpenClient={onOpenClient} />
            ))}
          </ul>
        )}
      </div>
    </div>,
    document.body,
  )
}
