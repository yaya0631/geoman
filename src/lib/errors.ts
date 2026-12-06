export class AppError extends Error {
  readonly isTranslated = true

  constructor(message: string) {
    super(message)
    this.name = 'AppError'
  }
}

type ErrorLike = {
  message?: unknown
  code?: unknown
  status?: unknown
  details?: unknown
  hint?: unknown
  isTranslated?: unknown
}

function asErrorLike(err: unknown): ErrorLike {
  if (err && typeof err === 'object') return err as ErrorLike
  if (typeof err === 'string') return { message: err }
  return {}
}

function getRawText(e: ErrorLike): string {
  return [e.message, e.details, e.hint]
    .filter((v): v is string => typeof v === 'string' && v.trim().length > 0)
    .join(' ')
    .toLowerCase()
}

function getCode(e: ErrorLike): string {
  return typeof e.code === 'string' ? e.code : ''
}

function getStatus(e: ErrorLike): number | null {
  return typeof e.status === 'number' ? e.status : null
}

function isNetworkError(raw: string): boolean {
  if (typeof navigator !== 'undefined' && navigator.onLine === false) return true
  return (
    raw.includes('failed to fetch') ||
    raw.includes('networkerror') ||
    raw.includes('network request failed') ||
    raw.includes('load failed') ||
    raw.includes('err_internet_disconnected') ||
    raw.includes('err_network') ||
    raw.includes('internet connection appears to be offline') ||
    raw.includes('aborterror') ||
    raw.includes('timed out')
  )
}

export function formatAuthError(
  err: unknown,
  context: 'login' | 'reset-request' | 'reset-update',
): string {
  const e = asErrorLike(err)
  if (e.isTranslated === true && typeof e.message === 'string' && e.message.trim()) {
    return e.message
  }

  const raw = getRawText(e)
  const code = getCode(e).toLowerCase()
  const status = getStatus(e)

  if (isNetworkError(raw)) {
    return 'Connexion internet indisponible ou trop lente. Vérifiez votre réseau puis réessayez.'
  }

  if (code === 'invalid_credentials' || raw.includes('invalid login credentials')) {
    return 'Adresse e-mail ou mot de passe incorrect.'
  }
  if (code === 'email_not_confirmed' || raw.includes('email not confirmed')) {
    return "Cette adresse e-mail n'est pas encore confirmée."
  }
  if (
    code === 'same_password' ||
    raw.includes('new password should be different') ||
    raw.includes('different from the old password')
  ) {
    return "Le nouveau mot de passe doit être différent de l'ancien."
  }
  if (code === 'weak_password' || raw.includes('password should be at least')) {
    return 'Le mot de passe doit contenir au moins 6 caractères.'
  }
  if (
    status === 429 ||
    code === 'over_email_send_rate_limit' ||
    code === 'over_request_rate_limit' ||
    raw.includes('rate limit') ||
    raw.includes('only request this after') ||
    raw.includes('too many requests')
  ) {
    return 'Trop de tentatives récentes. Patientez une minute puis réessayez.'
  }
  if (
    code === 'session_not_found' ||
    code === 'otp_expired' ||
    raw.includes('auth session missing') ||
    raw.includes('jwt expired') ||
    raw.includes('token has expired') ||
    raw.includes('invalid_grant')
  ) {
    return 'Votre session ou ce lien a expiré. Recommencez depuis la page de connexion.'
  }
  if (code === 'user_banned' || raw.includes('user is banned')) {
    return "Ce compte est désactivé. Contactez l'administrateur."
  }
  if (code === 'signup_disabled' || raw.includes('signups not allowed')) {
    return "La création de compte n'est pas ouverte. Contactez l'administrateur."
  }
  if (
    code === 'validation_failed' ||
    raw.includes('invalid email') ||
    raw.includes('unable to validate email')
  ) {
    return 'Adresse e-mail invalide. Vérifiez la saisie.'
  }
  if (status !== null && status >= 500) {
    return 'Le serveur est momentanément indisponible. Réessayez dans quelques instants.'
  }

  if (context === 'login') {
    return 'Connexion impossible pour le moment. Vérifiez vos identifiants puis réessayez.'
  }
  if (context === 'reset-request') {
    return "Impossible d'envoyer le lien de réinitialisation pour le moment. Réessayez dans quelques instants."
  }
  return 'Impossible de modifier le mot de passe. Demandez un nouveau lien depuis la page de connexion.'
}

export function formatError(
  err: unknown,
  fallback = 'Une erreur est survenue. Réessayez dans quelques instants.',
): string {
  const e = asErrorLike(err)
  if (e.isTranslated === true && typeof e.message === 'string' && e.message.trim()) {
    return e.message
  }

  const raw = getRawText(e)
  const code = getCode(e)
  const status = getStatus(e)

  if (isNetworkError(raw)) {
    return 'Connexion internet indisponible ou trop lente. Vérifiez votre réseau puis réessayez.'
  }

  // Règles métier Geoman (Étape 6 : Corbeille & verrouillage)
  if (raw.includes('geoman_dossier_locked')) {
    return 'Ce dossier est archivé et payé (verrouillé). Déverrouillez-le avec un motif pour le modifier.'
  }
  if (raw.includes('geoman_client_has_locked_dossier')) {
    return "Impossible de mettre ce client à la corbeille : au moins un dossier est verrouillé (archivé et payé). Déverrouillez-le d'abord."
  }
  if (raw.includes('geoman_unlock_reason_required')) {
    return "Indiquez un motif d'au moins 3 caractères pour déverrouiller ce dossier."
  }
  if (raw.includes('geoman_retention_not_elapsed')) {
    return 'Suppression définitive impossible avant 30 jours dans la corbeille.'
  }
  if (raw.includes('geoman_parent_client_in_trash')) {
    return "Le client associé est dans la corbeille. Restaurez d'abord le client."
  }
  if (raw.includes('geoman_in_trash_readonly')) {
    return 'Restaurez cet élément depuis la corbeille avant de le modifier.'
  }
  if (raw.includes('geoman_direct_delete_blocked')) {
    return 'La suppression directe est bloquée. Utilisez la corbeille.'
  }
  if (raw.includes('geoman_purge_confirm_required')) {
    return 'Confirmation explicite requise pour la suppression définitive.'
  }
  if (raw.includes('geoman_client_has_active_dossier')) {
    return 'Ce client possède encore un dossier actif.'
  }
  if (raw.includes('geoman_dossier_already_linked')) {
    return 'Ce dossier est déjà rattaché à un client.'
  }
  if (raw.includes('geoman_lock_rpc_required') || raw.includes('geoman_trash_rpc_required')) {
    return "Utilisez les actions prévues dans l'interface pour cette opération."
  }

  if (code === '23505' || raw.includes('duplicate key value')) {
    if (raw.includes('numero')) {
      return 'Ce n° de classement est déjà attribué à un autre client (ou réservé dans la corbeille).'
    }
    if (raw.includes('code')) {
      return 'Ce code client est déjà utilisé par un autre client (ou réservé dans la corbeille).'
    }
    if (raw.includes('dossiers')) {
      return 'Ce n° de dossier existe déjà. Choisissez un autre numéro.'
    }
    return 'Cette valeur est déjà utilisée par un autre enregistrement.'
  }

  if (code === '23502' || raw.includes('null value in column')) {
    return 'Un champ obligatoire est manquant.'
  }

  if (code === '23503' || raw.includes('violates foreign key')) {
    return "Opération impossible : cet élément est lié à d'autres données."
  }

  if (code === '22P02' || code === '22003') {
    return 'Valeur saisie invalide. Vérifiez les nombres indiqués.'
  }

  if (
    code === '42501' ||
    code === 'PGRST301' ||
    status === 403 ||
    raw.includes('row-level security') ||
    raw.includes('permission denied')
  ) {
    return 'Action non autorisée pour ce compte (accès administrateur requis).'
  }

  if (code === 'PGRST202' || code === '42883') {
    return "Mise à jour de la base de données requise. Contactez l'administrateur."
  }

  if (code === 'PGRST116' || code === 'P0002') {
    return 'Élément introuvable ou déjà supprimé.'
  }

  if (code === '57014' || raw.includes('statement timeout')) {
    return 'Le serveur met trop de temps à répondre. Réessayez dans quelques instants.'
  }

  if (status === 401 || raw.includes('jwt expired') || raw.includes('invalid jwt')) {
    return 'Votre session a expiré. Veuillez vous reconnecter.'
  }

  if (status === 429 || raw.includes('too many requests')) {
    return 'Trop de demandes en peu de temps. Patientez quelques secondes puis réessayez.'
  }

  if (
    (status !== null && status >= 500) ||
    raw.includes('service unavailable') ||
    raw.includes('bad gateway')
  ) {
    return 'Le serveur est momentanément indisponible. Réessayez dans quelques instants.'
  }

  return fallback
}

export function toAppError(err: unknown, fallback?: string): AppError {
  return new AppError(formatError(err, fallback))
}
