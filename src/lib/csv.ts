import { supabase, CLIENT_COLS, PAIEMENT_LABEL, type Client, type Dossier, type Mouvement, type StatutPaiement } from '@/lib/supabase'
import { norm } from '@/lib/search'

// Séparateur « ; » + BOM UTF-8 : Excel en français ouvre le fichier directement avec les accents
const SEP = ';'

function cell(v: unknown): string {
  if (v === null || v === undefined) return ''
  const s = typeof v === 'boolean' ? (v ? 'oui' : 'non') : String(v)
  return /[";\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s
}

function toCsv(headers: string[], rows: unknown[][]): string {
  return '\uFEFF' + [headers, ...rows].map(r => r.map(cell).join(SEP)).join('\r\n')
}

function download(name: string, content: string) {
  const url = URL.createObjectURL(new Blob([content], { type: 'text/csv;charset=utf-8' }))
  const a = Object.assign(document.createElement('a'), { href: url, download: name })
  document.body.appendChild(a); a.click(); a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}

async function all<T>(table: string, cols: string, filter?: (q: any) => any): Promise<T[]> {
  const out: T[] = []
  for (let from = 0; ; from += 1000) {
    let q = supabase.from(table).select(cols).order('id', { ascending: true })
    if (filter) q = filter(q)
    const { data, error } = await q.range(from, from + 999)
    if (error) throw error
    const page = (data ?? []) as unknown as T[]
    out.push(...page)
    if (page.length < 1000) return out
  }
}

// Exporte toute la base active (hors corbeille, indépendamment des filtres affichés) en 3 fichiers CSV
export async function exportDatabase() {
  const [clients, rawDossiers, rawMouvements] = await Promise.all([
    all<Client>('clients', CLIENT_COLS, q => q.eq('in_trash', false)),
    all<Dossier>('dossiers', 'id, client_id, nom, endroit, etat, observations, archived, date_depot, statut_paiement, created_at', q => q.eq('in_trash', false)),
    all<Mouvement>('client_mouvements', 'id, client_id, type, pris_par, motif, par, created_at'),
  ])
  const activeClientIds = new Set(clients.map(c => c.id))
  const dossiers = rawDossiers.filter(d => !d.client_id || activeClientIds.has(d.client_id))
  const mouvements = rawMouvements.filter(m => activeClientIds.has(m.client_id))

  const day = new Date().toISOString().slice(0, 10)
  const nameOf = new Map(clients.map(c => [c.id, c.nom]))
  const countByClientId = new Map<string, number>()
  const unlinkedByName = new Map<string, number>()
  for (const d of dossiers) {
    if (d.client_id) {
      countByClientId.set(d.client_id, (countByClientId.get(d.client_id) ?? 0) + 1)
    } else {
      const k = norm(d.nom)
      unlinkedByName.set(k, (unlinkedByName.get(k) ?? 0) + 1)
    }
  }
  const last = new Map<string, Mouvement>()
  for (const m of mouvements) {
    const prev = last.get(m.client_id)
    if (!prev || m.created_at > prev.created_at) last.set(m.client_id, m)
  }

  const sorted = [...clients].sort((a, b) => (a.numero ?? Infinity) - (b.numero ?? Infinity) || a.nom.localeCompare(b.nom, 'fr'))
  download(`geoman-clients-${day}.csv`, toCsv(
    ['N° classement', 'Boîte', 'Code', 'Nom', 'Téléphone', 'Adresse', 'Coordonnées', 'Note', 'Emplacement', 'Dernier mouvement', 'Pris par', 'Motif', 'Date archivage', 'Nb dossiers', 'Créé le'],
    sorted.map(c => {
      const m = last.get(c.id)
      const nbDossiers = (countByClientId.get(c.id) ?? 0) + (unlinkedByName.get(norm(c.nom)) ?? 0)
      return [c.numero, c.boite, c.code, c.nom, c.telephone, c.adresse, c.coordonnees, c.observation,
        c.en_archive ? "Dans l'archive" : 'Sorti', m?.created_at.slice(0, 16).replace('T', ' '), m?.pris_par, m?.motif,
        c.date_archivage, nbDossiers, c.created_at.slice(0, 10)]
    }),
  ))
  download(`geoman-dossiers-${day}.csv`, toCsv(
    ['N° dossier', 'Client', 'Lieu', 'État', 'Archivé', 'Date dépôt', 'Paiement', 'Observations', 'Créé le'],
    dossiers.map(d => [
      d.id,
      (d.client_id ? nameOf.get(d.client_id) : null) ?? d.nom,
      d.endroit,
      d.etat,
      d.archived,
      d.date_depot ?? '',
      d.statut_paiement ? (PAIEMENT_LABEL[d.statut_paiement as StatutPaiement] ?? d.statut_paiement) : '',
      d.observations,
      d.created_at.slice(0, 10),
    ]),
  ))
  download(`geoman-historique-${day}.csv`, toCsv(
    ['Date', 'Client', 'Mouvement', 'Pris par', 'Motif', 'Enregistré par'],
    mouvements.sort((a, b) => a.created_at.localeCompare(b.created_at)).map(m =>
      [m.created_at.slice(0, 16).replace('T', ' '), nameOf.get(m.client_id) ?? m.client_id,
        m.type === 'sortie' ? 'Sortie' : 'Retour', m.pris_par, m.motif, m.par]),
  ))
  return { clients: clients.length, dossiers: dossiers.length, mouvements: mouvements.length }
}
