import { fmtDate } from '@/lib/search'
import { PAIEMENT_LABEL, STATUT_LABEL, type AuditAction, type AuditChange, type AuditEntityType, type Statut, type StatutPaiement } from '@/lib/supabase'

const FIELD_LABELS: Record<string, string> = {
  nom: 'Nom',
  telephone: 'Téléphone',
  adresse: 'Adresse',
  coordonnees: 'Coordonnées',
  observation: 'Note',
  code: 'Code client',
  numero: 'N° de classement',
  boite: 'Boîte',
  date_archivage: "Date d'archivage",
  statut: 'Statut',
  statut_paiement: 'Paiement',
  date_depot: 'Date de dépôt',
  observations: 'Objet / note',
  endroit: 'Lieu',
  dossiers_inclus: 'Dossiers liés',
  dossiers_supprimes: 'Dossiers supprimés',
  client_rattache: 'Client rattaché',
}

export function auditFieldLabel(field: string): string {
  return FIELD_LABELS[field] ?? field
}

function truncateText(text: string, max = 72): string {
  return text.length > max ? `${text.slice(0, max - 1)}…` : text
}

export function formatAuditValue(field: string, value: AuditChange['before']): string {
  if (value === null || value === undefined || value === '') return '—'

  if (field === 'statut') {
    const s = String(value) as Statut
    return STATUT_LABEL[s] ?? String(value)
  }

  if (field === 'statut_paiement') {
    const p = String(value) as StatutPaiement
    return PAIEMENT_LABEL[p] ?? String(value)
  }

  if (field === 'boite') {
    const n = Number(value)
    return n > 0 ? `Boîte ${n}` : 'Non rangé'
  }

  if (field === 'numero') {
    return `N° ${value}`
  }

  if (field === 'date_depot' || field === 'date_archivage') {
    return fmtDate(String(value))
  }

  if (field === 'dossiers_inclus' || field === 'dossiers_supprimes') {
    const n = Number(value)
    if (!Number.isNaN(n)) return `${n} dossier${n > 1 ? 's' : ''}`
  }

  if (typeof value === 'boolean') {
    return value ? 'Oui' : 'Non'
  }

  return truncateText(String(value))
}

export function auditActionLabel(action: AuditAction, entityType: AuditEntityType): string {
  const isClient = entityType === 'client'
  switch (action) {
    case 'create':
      return isClient ? 'Client créé' : 'Dossier créé'
    case 'update':
      return isClient ? 'Fiche modifiée' : 'Dossier modifié'
    case 'trash':
      return isClient ? 'Client mis en corbeille' : 'Dossier mis en corbeille'
    case 'restore':
      return isClient ? 'Client restauré' : 'Dossier restauré'
    case 'purge':
      return isClient ? 'Client supprimé définitivement' : 'Dossier supprimé définitivement'
    case 'unlock':
      return 'Dossier déverrouillé'
    case 'relock':
      return 'Dossier reverrouillé'
  }
}

export function auditActionBadgeClass(action: AuditAction): string {
  switch (action) {
    case 'create':
    case 'restore':
      return 'audit-ok'
    case 'unlock':
    case 'trash':
      return 'audit-warn'
    case 'purge':
      return 'audit-danger'
    case 'relock':
    case 'update':
    default:
      return 'audit-info'
  }
}

export function fmtDateTimeFr(iso: string | null | undefined): string {
  if (!iso) return '—'
  const date = new Date(iso)
  if (Number.isNaN(date.getTime())) return '—'
  return date.toLocaleString('fr-FR', {
    day: 'numeric',
    month: 'short',
    year: 'numeric',
    hour: '2-digit',
    minute: '2-digit',
  })
}
