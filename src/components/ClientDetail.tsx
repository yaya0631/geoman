import { useEffect, useState, type HTMLAttributes } from 'react'
import { createPortal } from 'react-dom'
import toast from 'react-hot-toast'
import { AlertTriangle, Archive, ArrowDownToLine, ArrowUpFromLine, ChevronDown, MapPin, Phone, Plus, Trash2, X } from 'lucide-react'
import { initials, fmtDate } from '@/lib/search'
import { formatError } from '@/lib/errors'
import { statutOf, STATUT_LABEL, type ClientListItem, type Dossier, type Statut } from '@/lib/supabase'
import { useClientMutations, useDossierMutations, useMouvements, type ClientInput } from '@/hooks/useData'
import { useDialog } from '@/hooks/useDialog'
import { OVERDUE_DAYS } from '@/pages/ClientsPage'

const MAPS_HOSTS = new Set(["maps.app.goo.gl", "goo.gl", "maps.google.com", "www.google.com", "google.com"])
function mapsUrl(adresse: string): string {
  const trimmed = adresse.trim()
  try {
    const u = new URL(trimmed)
    if (u.protocol === "https:" && MAPS_HOSTS.has(u.hostname.toLowerCase())) {
      if (u.hostname.toLowerCase().endsWith("google.com") && !u.pathname.startsWith("/maps") && u.hostname.toLowerCase() !== "maps.google.com") {
        // Not a Google Maps path; fall through to search query
      } else if (u.hostname.toLowerCase() === "goo.gl" && !u.pathname.startsWith("/maps")) {
        // Not a Google Maps shortlink; fall through to search query
      } else {
        return u.toString()
      }
    }
  } catch {
    // Plain address or GPS coordinates
  }
  return `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(trimmed)}`
}

const fmtDateTime = (d: string) =>
  new Date(d).toLocaleString('fr-FR', { day: 'numeric', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' })
const toInt = (v: string | null) => {
  if (!v || !/^\d+$/.test(v)) return null
  const n = Number(v)
  return Number.isSafeInteger(n) && n <= 2_147_483_647 ? n : null
}

const ETAT: Record<Statut, { etat: string; archived: boolean }> = {
  actif: { etat: 'actif', archived: false },
  instance: { etat: 'En attente', archived: false },
  archive: { etat: 'Termine', archived: true },
}

function EditableField({ label, value, onSave, multiline, type, inputMode, placeholder = "—", mono }: {
  label: string
  value: string | null
  onSave: (v: string | null) => void
  multiline?: boolean
  type?: string
  inputMode?: HTMLAttributes<HTMLInputElement>['inputMode']
  placeholder?: string
  mono?: boolean
}) {
  const [v, setV] = useState(value ?? '')
  useEffect(() => setV(value ?? ''), [value])
  const commit = () => { const next = v.trim() || null; if (next !== (value ?? null)) onSave(next) }
  return (
    <label className="field">
      <span>{label}</span>
      {multiline
        ? <textarea rows={3} value={v} onChange={e => setV(e.target.value)} onBlur={commit} placeholder={placeholder} />
        : <input type={type} inputMode={inputMode} className={mono ? "mono" : undefined} value={v} onChange={e => setV(e.target.value)} onBlur={commit}
            onKeyDown={e => e.key === 'Enter' && (e.target as HTMLInputElement).blur()} placeholder={placeholder} />}
    </label>
  )
}

function ReadOnlyField({ label, value, mono }: { label: string; value: string | number | null | undefined; mono?: boolean }) {
  const text = value !== null && value !== undefined && String(value).trim() !== '' ? String(value) : '—'
  return (
    <div className="readonly-field">
      <span className="readonly-label">{label}</span>
      <span className={`readonly-value ${mono ? 'mono' : ''}`}>{text}</span>
    </div>
  )
}

export default function ClientDetail({
  client,
  dossiers,
  dossiersLoading = false,
  dossiersError = null,
  onRetryDossiers,
  motifs,
  objets,
  isAdmin,
  onClose,
}: {
  client: ClientListItem
  dossiers: Dossier[]
  dossiersLoading?: boolean
  dossiersError?: unknown
  onRetryDossiers?: () => void
  motifs: string[]
  objets: string[]
  isAdmin: boolean
  onClose: () => void
}) {
  const ref = useDialog<HTMLElement>(onClose)
  const { update, remove, move } = useClientMutations()
  const dossierM = useDossierMutations()
  const mouvementsQ = useMouvements(client.id, isAdmin)
  const [motif, setMotif] = useState('')
  const [askMotif, setAskMotif] = useState(false)
  const lastOut = isAdmin ? mouvementsQ.data?.find(m => m.type === 'sortie') : undefined

  const toggleArchive = (e?: React.FormEvent) => {
    e?.preventDefault()
    if (!isAdmin) return
    const type = client.en_archive ? 'sortie' : 'retour'
    move.mutate({ ids: [client.id], type, motif: motif.trim() || null }, {
      onSuccess: () => {
        toast.success(type === 'sortie' ? "Dossier sorti de l'archive" : 'Dossier remis en archive')
        setMotif(''); setAskMotif(false)
      },
      onError: err => toast.error(formatError(err, "Impossible d'enregistrer ce mouvement.")),
    })
  }
  const [adding, setAdding] = useState(false)
  const [numero, setNumero] = useState('')
  const [objet, setObjet] = useState('')
  const [statut, setStatut] = useState<Statut>('actif')

  const save = (patch: Partial<ClientInput> & { oldNom?: string }) =>
    update.mutate({ id: client.id, ...patch }, {
      onSuccess: () => toast.success('Enregistré'),
      onError: err => toast.error(formatError(err, "Impossible d'enregistrer les modifications.")),
    })

  const addDossier = async (e: React.FormEvent) => {
    e.preventDefault()
    if (!isAdmin) return
    const id = numero.trim() || `D-${new Date().getFullYear()}-${Date.now().toString(36).slice(-5).toUpperCase()}`
    try {
      await dossierM.create.mutateAsync({
        id,
        client_id: client.id,
        nom: client.nom,
        endroit: client.adresse,
        observations: objet.trim() || null,
        ...ETAT[statut],
      })
      toast.success('Dossier ajouté')
      setAdding(false); setNumero(''); setObjet(''); setStatut('actif')
    } catch (err) {
      toast.error(formatError(err, "Impossible d'ajouter ce dossier."))
    }
  }

  const changeStatut = (id: string, s: Statut) =>
    dossierM.update.mutate({ id, ...ETAT[s] }, {
      onError: err => toast.error(formatError(err, 'Impossible de modifier le statut du dossier.')),
    })

  const del = () => {
    if (!isAdmin) return
    if (!confirm(`Supprimer définitivement le client « ${client.nom} » ? Ses dossiers sont conservés.`)) return
    remove.mutate(client.id, {
      onSuccess: () => { toast.success('Client supprimé'); onClose() },
      onError: err => toast.error(formatError(err, 'Impossible de supprimer ce client.')),
    })
  }

  const showLate = isAdmin && client.en_retard

  return createPortal(
    <div className="overlay drawer-overlay" onMouseDown={e => e.target === e.currentTarget && onClose()}>
      <aside ref={ref} className="drawer" role="dialog" aria-modal="true" aria-labelledby="drawer-title">
        <div className="drawer-head">
          <span className="avatar lg" aria-hidden>{initials(client.nom)}</span>
          <div className="drawer-title">
            <h2 id="drawer-title">{client.nom}</h2>
            <span className="muted">
              {client.numero != null && <>N° <span className="num">{client.numero}</span> · </>}
              {client.code && <><span className="mono">{client.code}</span> · </>}
              Client depuis le {fmtDate(client.created_at)}
            </span>
          </div>
          <button className="btn-ghost icon" onClick={onClose} aria-label="Fermer la fiche"><X size={19} aria-hidden /></button>
        </div>

        <div className="quick">
          {client.telephone
            ? <a className="btn-secondary" href={`tel:${client.telephone.replace(/\s/g, '')}`}><Phone size={15} /> Appeler</a>
            : <span className="btn-secondary disabled" aria-disabled="true"><Phone size={15} aria-hidden /> Pas de numéro</span>}
          {client.coordonnees?.trim()
            ? <a className="btn-secondary" target="_blank" rel="noreferrer" href={mapsUrl(client.coordonnees)}><MapPin size={15} /> Carte</a>
            : <span className="btn-secondary disabled" aria-disabled="true"><MapPin size={15} aria-hidden /> Pas de coordonnées</span>}
        </div>

        <section className={`location ${client.en_archive ? 'in' : showLate ? 'late' : 'out'}`} aria-live="polite">
          <div className="location-top">
            <span className="location-icon" aria-hidden>
              {client.en_archive ? <Archive size={18} /> : showLate ? <AlertTriangle size={18} /> : <ArrowUpFromLine size={18} />}
            </span>
            <div className="location-text">
              <strong>{client.en_archive ? "Dans l'archive" : showLate ? `Sorti depuis ${client.jours_sorti} jours` : "Sorti de l'archive"}</strong>
              <span>
                {client.en_archive
                  ? <>{client.boite ? `Boîte ${client.boite}` : 'Non rangé'}{client.numero != null && <> · N° <span className="mono">{client.numero}</span></>}</>
                  : isAdmin
                    ? (lastOut ? <>{client.en_retard ? `Plus de ${OVERDUE_DAYS} jours. ` : ''}Sorti le {fmtDateTime(lastOut.created_at)}{lastOut.motif && ` — ${lastOut.motif}`}</> : 'Date de sortie inconnue')
                    : <>{client.boite ? `Boîte ${client.boite}` : 'Non rangé'}{client.numero != null && <> · N° <span className="mono">{client.numero}</span></>}</>}
              </span>
            </div>
          </div>
          {isAdmin && (askMotif ? (
            <form className="location-form" onSubmit={toggleArchive}>
              <label className="field">
                <span>{client.en_archive ? 'Motif de sortie' : 'Remarque au retour'} <span className="optional">facultatif</span></span>
                <input autoFocus value={motif} onChange={e => setMotif(e.target.value)} list="motifs"
                  placeholder={client.en_archive ? 'Ex. Remis au client, dépôt cadastre…' : 'Ex. Complet, pièces ajoutées…'} />
                <datalist id="motifs">{motifs.map(m => <option key={m} value={m} />)}</datalist>
              </label>
              <div className="modal-foot">
                <button type="button" className="btn-secondary" onClick={() => { setAskMotif(false); setMotif('') }}>Annuler</button>
                <button type="submit" className="btn-primary" disabled={move.isPending}>
                  {client.en_archive ? 'Confirmer la sortie' : 'Confirmer le retour'}
                </button>
              </div>
            </form>
          ) : (
            <button className={client.en_archive ? 'btn-secondary' : 'btn-primary'} onClick={() => setAskMotif(true)}>
              {client.en_archive
                ? <><ArrowUpFromLine size={16} /> Sortir le dossier</>
                : <><ArrowDownToLine size={16} /> Remettre en archive</>}
            </button>
          ))}
        </section>

        <section className="drawer-section">
          <h3>Classement</h3>
          {isAdmin ? (
            <>
              <div className="field-row">
                <EditableField label="N° de classement" type="number" inputMode="numeric" mono value={client.numero?.toString() ?? null}
                  onSave={v => save({ numero: toInt(v) })} />
                <EditableField label="Boîte" type="number" inputMode="numeric" mono value={client.boite?.toString() ?? null}
                  onSave={v => save({ boite: toInt(v) })} />
              </div>
              <EditableField label="Code client" mono value={client.code} onSave={v => save({ code: v })} />
            </>
          ) : (
            <>
              <div className="field-row">
                <ReadOnlyField label="N° de classement" value={client.numero} mono />
                <ReadOnlyField label="Boîte" value={client.boite ? `Boîte ${client.boite}` : 'Non rangé'} />
              </div>
              {client.code && <ReadOnlyField label="Code client" value={client.code} mono />}
            </>
          )}
        </section>

        <section className="drawer-section">
          <h3>Coordonnées</h3>
          {isAdmin ? (
            <>
              <EditableField label="Nom complet" value={client.nom} onSave={v => v && save({ nom: v, oldNom: client.nom })} />
              <div className="field-row">
                <EditableField label="Téléphone" type="tel" inputMode="tel" value={client.telephone} onSave={v => save({ telephone: v })} />
                <EditableField label="Adresse / lieu" value={client.adresse} onSave={v => save({ adresse: v })} />
              </div>
              <EditableField label="Coordonnées GPS / lien Maps" mono value={client.coordonnees}
                placeholder="Ex. 35.6971, -0.6308 ou lien Google Maps"
                onSave={v => save({ coordonnees: v })} />
              <EditableField label="Note" multiline value={client.observation} onSave={v => save({ observation: v })} />
            </>
          ) : (
            <>
              <ReadOnlyField label="Nom complet" value={client.nom} />
              <div className="field-row">
                <ReadOnlyField label="Téléphone" value={client.telephone} mono />
                <ReadOnlyField label="Adresse / lieu" value={client.adresse} />
              </div>
            </>
          )}
        </section>

        <section className="drawer-section">
          <div className="section-head">
            <h3>Dossiers <span className="muted">{dossiersLoading ? client.dossiers_count : dossiers.length}</span></h3>
            {isAdmin && !adding && <button className="btn-ghost small" onClick={() => setAdding(true)}><Plus size={15} aria-hidden /> Ajouter un dossier</button>}
          </div>

          {isAdmin && adding && (
            <form className="dossier-form" onSubmit={addDossier}>
              <div className="field-row">
                <label className="field"><span>N° de dossier</span>
                  <input value={numero} onChange={e => setNumero(e.target.value)} placeholder="Auto si vide" autoFocus /></label>
                <label className="field"><span>Statut</span>
                  <select value={statut} onChange={e => setStatut(e.target.value as Statut)}>
                    {(Object.keys(STATUT_LABEL) as Statut[]).map(s => <option key={s} value={s}>{STATUT_LABEL[s]}</option>)}
                  </select></label>
              </div>
              <label className="field"><span>Objet / note</span>
                <input value={objet} onChange={e => setObjet(e.target.value)} placeholder="Ex. Établissement EDD" list="objets" />
                <datalist id="objets">{objets.map(o => <option key={o} value={o} />)}</datalist></label>
              <div className="modal-foot">
                <button type="button" className="btn-secondary" onClick={() => setAdding(false)}>Annuler</button>
                <button type="submit" className="btn-primary" disabled={dossierM.create.isPending}>Créer le dossier</button>
              </div>
            </form>
          )}

          {dossiersLoading ? (
            <p className="muted small-text">Chargement des dossiers…</p>
          ) : dossiersError ? (
            <div className="field">
              <p className="muted small-text">{formatError(dossiersError, "Impossible de charger les dossiers.")}</p>
              {onRetryDossiers && <button type="button" className="btn-secondary small" onClick={onRetryDossiers}>Réessayer</button>}
            </div>
          ) : dossiers.length === 0 && !adding ? (
            <p className="muted small-text">
              {isAdmin ? "Aucun dossier pour l'instant. Ajoutez-en un pour suivre son avancement." : 'Aucun dossier enregistré.'}
            </p>
          ) : (
            <ul className="dossiers">
              {dossiers.map(d => {
                const s = statutOf(d)
                return (
                  <li key={d.id} className="dossier">
                    <div className="dossier-top">
                      <span className="mono dossier-id">{d.id}</span>
                      {isAdmin ? (
                        <span className={`badge-select-wrap ${s}`}>
                          <select className={`badge-select ${s}`} value={s} onChange={e => changeStatut(d.id, e.target.value as Statut)} aria-label={`Statut du dossier ${d.id}`}>
                            {(Object.keys(STATUT_LABEL) as Statut[]).map(k => <option key={k} value={k}>{STATUT_LABEL[k]}</option>)}
                          </select>
                          <ChevronDown size={14} className="badge-select-arrow" aria-hidden />
                        </span>
                      ) : (
                        <span className={`badge ${s}`}>{STATUT_LABEL[s]}</span>
                      )}
                    </div>
                    {isAdmin && d.observations && <p className="dossier-obs">{d.observations}</p>}
                    <span className="muted small-text">{d.endroit ? `${d.endroit} · ` : ''}{fmtDate(d.created_at)}</span>
                  </li>
                )
              })}
            </ul>
          )}
        </section>

        {isAdmin && (
          <section className="drawer-section">
            <h3>Historique <span className="muted">{mouvementsQ.data?.length ?? ''}</span></h3>
            {mouvementsQ.isLoading ? <p className="muted small-text">Chargement…</p>
              : mouvementsQ.error ? <p className="muted small-text">Historique indisponible pour le moment. Réessayez plus tard.</p>
              : (
                <ol className="timeline">
                  {mouvementsQ.data!.map(m => (
                    <li key={m.id} className={m.type}>
                      <strong>{m.type === 'sortie' ? "Sorti de l'archive" : 'Remis en archive'}</strong>
                      {m.motif && <span>{m.motif}</span>}
                      <span className="muted small-text">{fmtDateTime(m.created_at)}{m.par && ` · ${m.par}`}</span>
                    </li>
                  ))}
                  <li className="origin">
                    <strong>Classé dans l&apos;archive</strong>
                    <span className="muted small-text">{fmtDate(client.date_archivage ?? client.created_at)}</span>
                  </li>
                </ol>
              )}
          </section>
        )}

        {isAdmin && (
          <button className="btn-danger" onClick={del}><Trash2 size={15} aria-hidden /> Supprimer ce client</button>
        )}
      </aside>
    </div>,
    document.body,
  )
}
