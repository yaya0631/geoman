import { Component, type ErrorInfo, type ReactNode } from 'react'

type Props = {
  children: ReactNode
}

type State = {
  error: Error | null
}

export default class ErrorBoundary extends Component<Props, State> {
  state: State = { error: null }

  static getDerivedStateFromError(error: Error): State {
    return { error }
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.error('Geoman unexpected error:', error, info.componentStack)
  }

  private reload = () => {
    window.location.reload()
  }

  private goHome = () => {
    this.setState({ error: null })
    window.location.assign(import.meta.env.BASE_URL || '/')
  }

  render() {
    const { error } = this.state
    if (!error) return this.props.children

    return (
      <div className="login" role="alert">
        <div className="login-card">
          <div className="brand">
            <span className="brand-mark" aria-hidden>
              <svg viewBox="0 0 24 24" width="18" height="18">
                <path
                  d="M12 2 3 7v10l9 5 9-5V7z M3 7l9 5 9-5 M12 12v10"
                  fill="none"
                  stroke="currentColor"
                  strokeWidth="1.5"
                  strokeLinejoin="round"
                />
              </svg>
            </span>
            <span className="brand-name">Geoman</span>
          </div>
          <h1>Une erreur inattendue est survenue</h1>
          <p className="muted">
            L&apos;affichage a rencontré un problème temporaire. Vos données enregistrées sont en sécurité.
          </p>
          <div className="error-actions">
            <button type="button" className="btn-primary block" onClick={this.reload}>
              Recharger la page
            </button>
            <button type="button" className="btn-secondary block" onClick={this.goHome}>
              Retour à l&apos;accueil
            </button>
          </div>
          {error.message && (
            <details className="error-details">
              <summary>Détails techniques</summary>
              <p className="mono">{error.name} : {error.message}</p>
            </details>
          )}
        </div>
      </div>
    )
  }
}
