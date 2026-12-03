import { useState } from 'react'
import { useNavigate } from 'react-router-dom'
import toast from 'react-hot-toast'
import { supabase } from '@/lib/supabase'
import { useAuth } from '@/hooks/useAuth'

/**
 * Page ouverte depuis le lien de réinitialisation reçu par email.
 * Supabase lit le jeton dans l'URL (#access_token=...&type=recovery) et ouvre une
 * session temporaire ; on demande alors un nouveau mot de passe.
 */
export default function ResetPasswordPage() {
  const navigate = useNavigate()
  const { status } = useAuth()
  const [password, setPassword] = useState('')
  const [confirm, setConfirm] = useState('')
  const [loading, setLoading] = useState(false)
  const [error, setError] = useState('')

  const submit = async (e: React.FormEvent) => {
    e.preventDefault()
    setError('')
    if (password.length < 6) return setError('Le mot de passe doit contenir au moins 6 caractères.')
    if (password !== confirm) return setError('Les mots de passe ne correspondent pas.')
    setLoading(true)
    const { error } = await supabase.auth.updateUser({ password })
    setLoading(false)
    if (error) return setError(error.message)
    toast.success('Mot de passe mis à jour.')
    navigate('/', { replace: true })
  }

  if (status === 'loading') return <div className="center-screen"><span className="spinner" /></div>

  const brand = (
    <div className="brand">
      <span className="brand-mark" aria-hidden>
        <svg viewBox="0 0 24 24" width="18" height="18"><path d="M12 2 3 7v10l9 5 9-5V7z M3 7l9 5 9-5 M12 12v10" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round" /></svg>
      </span>
      <span className="brand-name">Geoman</span>
    </div>
  )

  // Pas de session : lien expiré, déjà utilisé, ou page ouverte directement.
  if (status === 'unauthenticated') {
    return (
      <div className="login">
        <div className="login-card">
          {brand}
          <h1>Lien invalide ou expiré</h1>
          <p className="muted">Ce lien de réinitialisation n'est plus valable. Demandez-en un nouveau depuis la page de connexion.</p>
          <button type="button" className="btn-primary block" onClick={() => navigate('/login', { replace: true })}>
            Retour à la connexion
          </button>
        </div>
      </div>
    )
  }

  return (
    <div className="login">
      <form className="login-card" onSubmit={submit}>
        {brand}
        <h1>Nouveau mot de passe</h1>
        <p className="muted">Choisissez un nouveau mot de passe pour votre compte.</p>
        <label className="field"><span>Nouveau mot de passe</span>
          <input type="password" required autoFocus autoComplete="new-password" minLength={6} value={password} onChange={e => setPassword(e.target.value)} /></label>
        <label className="field"><span>Confirmer le mot de passe</span>
          <input type="password" required autoComplete="new-password" minLength={6} value={confirm} onChange={e => setConfirm(e.target.value)} /></label>
        {error && <div className="error">{error}</div>}
        <button className="btn-primary block" disabled={loading}>
          {loading ? 'Patientez…' : 'Enregistrer le mot de passe'}
        </button>
      </form>
    </div>
  )
}
