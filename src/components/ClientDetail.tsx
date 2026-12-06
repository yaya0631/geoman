import { useEffect, useState, type HTMLAttributes } from 'react'
import { createPortal } from 'react-dom'
import toast from 'react-hot-toast'
import { AlertTriangle, Archive, ArrowDownToLine, ArrowUpFromLine, ChevronDown, Lock, MapPin, Phone, Plus, Trash2, X } from 'lucide-react'
import { initials, fmtDate } from '@/lib/search'
import { formatError } from '@/lib/errors'
import {
  PAIEMENT_LABEL,
  STATUT_LABEL,
  statutOf,
  type ClientListItem,
  type Dossier,
  type Statut,
  type StatutPaiement,
} from '@/lib/supabase'
import { useClientMutations, useDossierMutations, useEntityAudit, useMouvements, type ClientInput } from '@/hooks/useData'
import { useDialog } from '@/hooks/useDialog'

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

function todayLocalISO(): string {
  const d = new Date()
  const y = d.getFullYear()
  const m = String(d.getMonth() + 1).padStart(2, '0')
  const day = String(d.getDate()).padStart(2, '0')
  return `${y}-${m}-${day}`
}

function unpaidNotice(d: Dossier): { days: number; over3m: boolean } | null {
  if (d.statut_paiement !== 'non_paye') return null
  if (statutOf(d) === 'archive') return null
  const raw = d.date_depot || d.created_at.slice(0, 10)
  const parts = raw.split('-').map(Number)
  if (parts.length !== 3 || parts.some(Number.isNaN)) return null
  const depot = new Date(parts[0], parts[1] - 1, parts[2])
  const today = new Date()
  today.setHours(0, 0, 0, 0)
  const cut1m = new Date(today)
  cut1m.setMonth(cut1m.getMonth() - 1)
  if (depot > cut1m) return null
  const cut3m = new Date(today)
  cut3m.setMonth(cut3m.getMonth() - 3)
  const days = Math.max(0, Math.floor((today.getTime() - depot.getTime()) / 86_400_000))
  return { days, over3m: depot <= cut3m }
}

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

const PAIEMENT_OPTIONS: StatutPaiement[] = ['non_paye', 'acompte', 'paye']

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
  emprunteurs,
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
  emprunteurs: string[]
  motifs: string[]
  objets: string[]
  isAdmin: boolean
  onClose: () => void
}) {
  const ref = useDialog<HTMLElement>(onClose)
  const { update, remove, move } = useClientMutations()
  const dossierM = useDossierMutations()
  const mouvementsQ = useMouvements(client.id, isAdmin)
  const auditQ = useEntityAudit(client.id, dossiers.map(d => d.id), isAdmin)
  const [prisPar, setPrisPar] = useState('')
  const [motif, setMotif] = useState('')
  const [askMove, setAskMove] = useState(false)
  const lastOut = isAdmin ? mouvementsQ.data?.find(m => m.type === 'sortie') : undefined
  const lastPrisPar = lastOut?.pris_par ?? client.sorti_pris_par

  const toggleArchive = (e?: React.FormEvent) => {
    e?.preventDefault()
    if (!isAdmin) return
    const type = client.en_archive ? 'sortie' : 'retour'
    move.mutate(
      {
        ids: [client.id],
        type,
        prisPar: type === 'sortie' ? (prisPar.trim() || null) : null,
        motif: motif.trim() || null,
      },
      {
        onSuccess: () => {
          toast.success(type === 'sortie' ? "Dossier sorti de l'archive" : 'Dossier remis en archive')
          setPrisPar(''); setMotif(''); setAskMove(false)
        },
        onError: err => toast.error(formatError(err, "Impossible d'enregistrer ce mouvement.")),
      },
    )
  }

  const [adding, setAdding] = useState(false)
  const [numero, setNumero] = useState('')
  const [objet, setObjet] = useState('')
  const [statut, setStatut] = useState<Statut>('actif')
  const [dateDepot, setDateDepot] = useState(todayLocalISO)
  const [statutPaiement, setStatutPaiement] = useState<StatutPaiement>('non_paye')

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
        date_depot: dateDepot || null,
        statut_paiement: statutPaiement,
        ...ETAT[statut],
      })
      toast.success('Dossier ajouté')
      setAdding(false)
      setNumero('')
      setObjet('')
      setStatut('actif')
      setDateDepot(todayLocalISO())
      setStatutPaiement('non_paye')
    } catch (err) {
      toast.error(formatError(err, "Impossible d'ajouter ce dossier."))
    }
  }

  const changeStatut = (id: string, s: Statut) =>
    dossierM.update.mutate({ id, ...ETAT[s] }, {
      onError: err => toast.error(formatError(err, 'Impossible de modifier le statut du dossier.')),
    })

  const changePaiement = (id: string, p: StatutPaiement) =>
    dossierM.update.mutate({ id, statut_paiement: p }, {
      onSuccess: () => toast.success(`Paiement : ${PAIEMENT_LABEL[p]}`),
      onError: err => toast.error(formatError(err, 'Impossible de modifier le paiement du dossier.')),
    })

  const changeDateDepot = (id: string, nextDate: string) =>
    dossierM.update.mutate({ id, date_depot: nextDate || null }, {
      onSuccess: () => toast.success('Date de dépôt enregistrée'),
      onError: err => toast.error(formatError(err, 'Impossible de modifier la date de dépôt.')),
    })

  const deleteDossier = (d: Dossier) => {
    if (!isAdmin || d.locked) return
    if (!confirm(`Placer le dossier « ${d.id} » dans la corbeille ?`)) return
    dossierM.remove.mutate(d.id, {
      onSuccess: () => toast.success('Dossier placé dans la corbeille'),
      onError: err => toast.error(formatError(err, 'Impossible de supprimer ce dossier.')),
    })
  }

  const del = () => {
    if (!isAdmin) return
    if (!confirm(`Placer le client « ${client.nom} » et ses dossiers dans la corbeille ? Ils resteront restaurables pendant 30 jours.`)) return
    remove.mutate(client.id, {
      onSuccess: () => { toast.success('Client placé dans la corbeille'); onClose() },
      onError: err => toast.error(formatError(err, 'Impossible de placer ce client dans la corbeille.')),
    })
  }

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

        <section className={`location ${client.en_archive ? 'in' : 'out'}`} aria-live="polite">
          <div className="location-top">
            <span className="location-icon" aria-hidden>
              {client.en_archive ? <Archive size={18} /> : <ArrowUpFromLine size={18} />}
            </span>
            <div className="location-text">
              <strong>{client.en_archive ? "Dans l'archive" : "Sorti de l'archive"}</strong>
              <span>
                {client.en_archive
                  ? <>{client.boite ? `Boîte ${client.boite}` : 'Non rangé'}{client.numero != null && <> · N° <span className="mono">{client.numero}</span></>}</>
                  : isAdmin
                    ? (
                      <>
                        {lastPrisPar && <>Pris par <strong>{lastPrisPar}</strong> · </>}
                        {lastOut
                          ? <>Sorti le {fmtDateTime(lastOut.created_at)}{lastOut.motif && ` — ${lastOut.motif}`}</>
                          : client.sorti_le
                            ? <>Sorti le {fmtDateTime(client.sorti_le)}</>
                            : 'Date de sortie inconnue'}
                      </>
                    )
                    : <>{client.boite ? `Boîte ${client.boite}` : 'Non rangé'}{client.numero != null && <> · N° <span className="mono">{client.numero}</span></>}</>}
              </span>
            </div>
          </div>
          {isAdmin && (askMove ? (
            <form className="location-form" onSubmit={toggleArchive}>
              {client.en_archive && (
                <label className="field">
                  <span>Pris par</span>
                  <input autoFocus value={prisPar} onChange={e => setPrisPar(e.target.value)} list="emprunteurs"
                    placeholder="Ex. Karim, M. Benali, brigade terrain…" />
                  <datalist id="emprunteurs">{emprunteurs.map(p => <option key={p} value={p} />)}</datalist>
                </label>
              )}
              <label className="field">
                <span>{client.en_archive ? 'Note / motif' : 'Remarque au retour'} <span className="optional">facultatif</span></span>
                <input autoFocus={!client.en_archive} value={motif} onChange={e => setMotif(e.target.value)} list="motifs"
                  placeholder={client.en_archive ? 'Ex. Dépôt cadastre, remis au client…' : 'Ex. Complet, pièces ajoutées…'} />
                <datalist id="motifs">{motifs.map(m => <option key={m} value={m} />)}</datalist>
              </label>
              <div className="modal-foot">
                <button type="button" className="btn-secondary" onClick={() => { setAskMove(false); setPrisPar(''); setMotif('') }}>Annuler</button>
                <button type="submit" className="btn-primary" disabled={move.isPending}>
                  {move.isPending ? 'Enregistrement…' : client.en_archive ? 'Confirmer la sortie' : 'Confirmer le retour'}
                </button>
              </div>
            </form>
          ) : (
            <button className={client.en_archive ? 'btn-secondary' : 'btn-primary'} onClick={() => setAskMove(true)}>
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
              <div className="field-row">
                <label className="field"><span>Date de dépôt</span>
                  <input type="date" value={dateDepot} onChange={e => setDateDepot(e.target.value)} /></label>
                <label className="field"><span>Paiement</span>
                  <select value={statutPaiement} onChange={e => setStatutPaiement(e.target.value as StatutPaiement)}>
                    {PAIEMENT_OPTIONS.map(p => <option key={p} value={p}>{PAIEMENT_LABEL[p]}</option>)}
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
                const p: StatutPaiement = d.statut_paiement ?? 'paye'
                const locked = d.locked === true
                const unpaid = isAdmin ? unpaidNotice(d) : null
                return (
                  <li key={d.id} className="dossier">
                    <div className="dossier-top">
                      <span className="mono dossier-id">{d.id}</span>
                      {isAdmin ? (
                        <div className="dossier-pills">
                          <span className={`badge-select-wrap ${s}`}>
                            <select className={`badge-select ${s}`} value={s} disabled={locked} onChange={e => changeStatut(d.id, e.target.value as Statut)} aria-label={`Statut du dossier ${d.id}`}>
                              {(Object.keys(STATUT_LABEL) as Statut[]).map(k => <option key={k} value={k}>{STATUT_LABEL[k]}</option>)}
                            </select>
                            <ChevronDown size={14} className="badge-select-arrow" aria-hidden />
                          </span>
                          <span className={`badge-select-wrap ${p}`}>
                            <select className={`badge-select ${p}`} value={p} disabled={locked} onChange={e => changePaiement(d.id, e.target.value as StatutPaiement)} aria-label={`Paiement du dossier ${d.id}`}>
                              {PAIEMENT_OPTIONS.map(k => <option key={k} value={k}>{PAIEMENT_LABEL[k]}</option>)}
                            </select>
                            <ChevronDown size={14} className="badge-select-arrow" aria-hidden />
                          </span>
                          {locked && <span className="badge locked" title="Dossier terminé et payé : modifications verrouillées"><Lock size={12} /> Verrouillé</span>}
                        </div>
                      ) : (
                        <span className={`badge ${s}`}>{STATUT_LABEL[s]}</span>
                      )}
                    </div>
                    {isAdmin && d.observations && <p className="dossier-obs">{d.observations}</p>}
                    {isAdmin && unpaid && (
                      <p className={`dossier-unpaid ${unpaid.over3m ? 'over3m' : ''}`}>
                        <AlertTriangle size={13} aria-hidden />
                        En attente d&apos;acompte depuis {unpaid.days} jour{unpaid.days > 1 ? 's' : ''}
                        {unpaid.over3m ? ' (+3 mois)' : ''}
                      </p>
                    )}
                    {isAdmin ? (
                      <div className="dossier-meta">
                        <label className="depot-inline">
                          <span className="muted small-text">Dépôt :</span>
                          <input
                            type="date"
                            className="date-inline"
                            value={d.date_depot ?? ''}
                            disabled={locked}
                            onChange={e => changeDateDepot(d.id, e.target.value)}
                            aria-label={`Date de dépôt du dossier ${d.id}`}
                          />
                        </label>
                        {d.endroit && <span className="muted small-text">{d.endroit}</span>}
                        {!locked && (
                          <button className="dossier-trash" onClick={() => deleteDossier(d)} disabled={dossierM.remove.isPending} aria-label={`Placer le dossier ${d.id} dans la corbeille`} title="Placer dans la corbeille">
                            <Trash2 size={14} />
                          </button>
                        )}
                      </div>
                    ) : (
                      <span className="muted small-text">{d.endroit ? `${d.endroit} · ` : ''}{fmtDate(d.created_at)}</span>
                    )}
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
                      {m.pris_par && <span className="timeline-borrower">Pris par : {m.pris_par}</span>}
                      {m.motif && <span>{m.motif}</span>}
                      <span className="muted small-text">{fmtDateTime(m.created_at)}{m.par && ` · saisi par ${m.par}`}</span>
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
          <section className="drawer-section">
            <h3>Journal des modifications <span className="muted">{auditQ.data?.length ?? ''}</span></h3>
            {auditQ.isLoading ? <p className="muted small-text">Chargement…</p>
              : auditQ.error ? <p className="muted small-text">Journal indisponible pour le moment.</p>
              : !auditQ.data?.length ? <p className="muted small-text">Aucune modification enregistrée depuis l’étape 6.</p>
              : (
                <ol className="audit-list">
                  {auditQ.data.map(a => (
                    <li key={a.id}>
                      <span className="audit-dot" aria-hidden />
                      <div>
                        <strong>
                          {a.action === 'corbeille' ? 'Placé dans la corbeille'
                            : a.action === 'restauration' ? 'Restauré'
                              : a.action === 'suppression_definitive' ? 'Supprimé définitivement'
                                : 'Modification enregistrée'}
                        </strong>
                        <span className="muted small-text">
                          {a.entity_type === 'dossier' ? `Dossier ${a.entity_id} · ` : 'Client · '}
                          {fmtDateTime(a.created_at)}{a.actor_email ? ` · ${a.actor_email}` : ''}
                        </span>
                      </div>
                    </li>
                  ))}
                </ol>
              )}
          </section>
        )}

        {isAdmin && (
          <button className="btn-danger" onClick={del}><Trash2 size={15} aria-hidden /> Placer ce client dans la corbeille</button>
        )}
      </aside>
    </div>,
    document.body,
  )
}
