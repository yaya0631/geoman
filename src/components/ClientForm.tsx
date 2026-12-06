import { useEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import toast from 'react-hot-toast'
import { X } from 'lucide-react'
import { formatError } from '@/lib/errors'
import { useClientFormCheck, useClientMutations, useNextClientSuggestion } from '@/hooks/useData'
import { useDialog } from '@/hooks/useDialog'

type Props = {
  initialName?: string
  onClose: () => void
  onCreated: (id: string) => void
  onOpenExisting: (id: string) => void
}

const MAX_INT32 = 2_147_483_647

function parseIntInRange(raw: string, min: number): number | null {
  const trimmed = raw.trim()
  if (!trimmed || !/^\d+$/.test(trimmed)) return null
  const n = Number(trimmed)
  return Number.isSafeInteger(n) && n >= min && n <= MAX_INT32 ? n : null
}

export default function ClientForm({ initialName = '', onClose, onCreated, onOpenExisting }: Props) {
  const { create } = useClientMutations()
  const ref = useDialog<HTMLFormElement>(onClose)
  const [nom, setNom] = useState(initialName)
  const [telephone, setTelephone] = useState('')
  const [adresse, setAdresse] = useState('')
  const [coordonnees, setCoordonnees] = useState('')
  const [observation, setObservation] = useState('')
  const [numero, setNumero] = useState('')
  const [boite, setBoite] = useState('')
  const [code, setCode] = useState('')
  const numeroEditedRef = useRef(false)

  // Suggestion côté serveur : prochain numéro libre + boîte précédente sur toute la base
  const nextQ = useNextClientSuggestion(true)
  useEffect(() => {
    if (!numeroEditedRef.current && nextQ.data?.next_numero && numero === '') {
      setNumero(String(nextQ.data.next_numero))
    }
  }, [nextQ.data, numero])

  const parsedNumero = parseIntInRange(numero, 1)
  const [debounced, setDebounced] = useState(() => ({
    nom: initialName,
    numero: null as number | null,
    code: '',
  }))

  useEffect(() => {
    const t = setTimeout(() => {
      setDebounced({ nom, numero: parsedNumero, code })
    }, 180)
    return () => clearTimeout(t)
  }, [nom, parsedNumero, code])

  const shouldCheck = Boolean(debounced.nom.trim() || debounced.numero !== null || debounced.code.trim())
  const checkQ = useClientFormCheck(debounced, shouldCheck)

  const boiteSuggeree =
    checkQ.data?.boite_suggeree ??
    (parsedNumero !== null && parsedNumero === nextQ.data?.next_numero ? nextQ.data?.suggested_boite ?? null : null)
  const checkFresh = !checkQ.isPlaceholderData
  const numeroPris = checkFresh && parsedNumero !== null && debounced.numero === parsedNumero ? checkQ.data?.numero_pris ?? null : null
  const codePris = checkFresh && code.trim() && debounced.code === code ? checkQ.data?.code_pris ?? null : null
  const similar = nom.trim() ? checkQ.data?.similar ?? [] : []

  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!nom.trim() || numeroPris || codePris) return
    const parsedBoite = boite.trim() ? parseIntInRange(boite, 0) : boiteSuggeree
    try {
      const c = await create.mutateAsync({
        nom: nom.trim(),
        telephone: telephone.trim() || null,
        adresse: adresse.trim() || null,
        coordonnees: coordonnees.trim() || null,
        observation: observation.trim() || null,
        code: code.trim() || null,
        numero: parsedNumero,
        boite: parsedBoite || null,
      })
      toast.success('Client ajouté')
      onCreated(c.id)
    } catch (err) {
      toast.error(formatError(err, "Impossible d'ajouter ce client."))
    }
  }

  return createPortal(
    <div className="overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <form ref={ref} className="modal" onSubmit={submit} role="dialog" aria-modal="true" aria-labelledby="form-title">
        <div className="modal-head">
          <h2 id="form-title">Nouveau client</h2>
          <button type="button" className="btn-ghost icon" onClick={onClose} aria-label="Fermer"><X size={16} strokeWidth={1.5} aria-hidden /></button>
        </div>

        <label className="field">
          <span>Nom complet <span className="required" aria-hidden>*</span></span>
          <input autoFocus required name="nom" autoComplete="off" value={nom} onChange={e => setNom(e.target.value)} placeholder="Ex. BENALI Mohamed" />
        </label>

        {similar.length > 0 && (
          <div className="warn" role="status">
            <strong>Un client au nom proche existe déjà. Ouvrir sa fiche :</strong>
            {similar.map(c => (
              <button type="button" key={c.id} className="link" onClick={() => onOpenExisting(c.id)}>
                {c.nom}{c.adresse ? ` — ${c.adresse}` : ''}
              </button>
            ))}
          </div>
        )}

        <div className="field-row">
          <label className="field">
            <span>N° de classement</span>
            <input type="number" inputMode="numeric" min={1} value={numero}
              onChange={e => { numeroEditedRef.current = true; setNumero(e.target.value) }}
              placeholder={nextQ.isLoading ? '…' : undefined}
              aria-invalid={!!numeroPris} aria-describedby={numeroPris ? 'form-error' : undefined} className="mono" />
          </label>
          <label className="field">
            <span>Boîte</span>
            <input type="number" inputMode="numeric" min={0} value={boite} onChange={e => setBoite(e.target.value)}
              placeholder={boiteSuggeree ? `${boiteSuggeree} (suggérée)` : 'Non rangé'} className="mono" />
          </label>
          <label className="field">
            <span>Code client</span>
            <input value={code} onChange={e => setCode(e.target.value)} placeholder="Ex. AET-2024-017"
              aria-invalid={!!codePris} aria-describedby={codePris ? 'form-error' : undefined} className="mono" />
          </label>
        </div>
        {(numeroPris || codePris) && (
          <p className="field-error" id="form-error" role="alert">
            {numeroPris
              ? numeroPris.in_trash
                ? `Le n° ${numero} est réservé par « ${numeroPris.nom} » dans la corbeille (pendant 30 jours). Choisissez un autre numéro.`
                : `Le n° ${numero} est déjà attribué à ${numeroPris.nom}. Choisissez un autre numéro.`
              : codePris!.in_trash
                ? `Le code « ${code} » est réservé par « ${codePris!.nom} » dans la corbeille (pendant 30 jours).`
                : `Le code « ${code} » est déjà utilisé par ${codePris!.nom}.`}
          </p>
        )}

        <div className="field-row">
          <label className="field">
            <span>Téléphone</span>
            <input type="tel" inputMode="tel" value={telephone} onChange={e => setTelephone(e.target.value)} name="tel" autoComplete="off" placeholder="0550 12 34 56" />
          </label>
          <label className="field">
            <span>Adresse / lieu</span>
            <input value={adresse} onChange={e => setAdresse(e.target.value)} placeholder="Ex. Aïn El Turck" />
          </label>
        </div>

        <label className="field">
          <span>Coordonnées GPS / lien Maps <span className="optional">pour le bouton Carte</span></span>
          <input value={coordonnees} onChange={e => setCoordonnees(e.target.value)} className="mono"
            placeholder="Ex. 35.6971, -0.6308 ou lien Google Maps" />
        </label>

        <label className="field">
          <span>Note</span>
          <textarea rows={3} value={observation} onChange={e => setObservation(e.target.value)} placeholder="Informations utiles…" />
        </label>

        <div className="modal-foot">
          <button type="button" className="btn-secondary" onClick={onClose}>Annuler</button>
          <button type="submit" className="btn-primary" disabled={create.isPending || !nom.trim() || !!numeroPris || !!codePris}>
            {create.isPending ? 'Enregistrement…' : 'Ajouter le client'}
          </button>
        </div>
      </form>
    </div>,
    document.body,
  )
}
