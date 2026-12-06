import { useEffect, useRef } from 'react'

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'

// Pile des boîtes ouvertes : seule la fenêtre au premier plan intercepte Échap / Tab,
// et le défilement de fond n'est rétabli qu'à la fermeture de la dernière fenêtre.
const dialogStack: symbol[] = []

export function useDialog<T extends HTMLElement>(onClose: () => void) {
  const ref = useRef<T>(null)
  const close = useRef(onClose)
  close.current = onClose

  useEffect(() => {
    const id = Symbol('dialog')
    const trigger = document.activeElement as HTMLElement | null
    const node = ref.current
    dialogStack.push(id)

    if (dialogStack.length === 1) {
      const root = document.getElementById('root')
      root?.setAttribute('inert', '')
      document.body.style.overflow = 'hidden'
    }

    if (node && !node.contains(document.activeElement)) {
      const auto = node.querySelector<HTMLElement>('[autofocus]') ?? node.querySelector<HTMLElement>(FOCUSABLE)
      auto?.focus()
    }

    const onKey = (e: KeyboardEvent) => {
      if (dialogStack[dialogStack.length - 1] !== id) return
      if (e.key === 'Escape') { e.stopPropagation(); close.current() }
      if (e.key !== 'Tab' || !node) return
      const items = [...node.querySelectorAll<HTMLElement>(FOCUSABLE)].filter(el => el.offsetParent !== null)
      if (!items.length) return
      const first = items[0], last = items[items.length - 1]
      if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus() }
      else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus() }
    }
    document.addEventListener('keydown', onKey)
    return () => {
      document.removeEventListener('keydown', onKey)
      const idx = dialogStack.lastIndexOf(id)
      if (idx !== -1) dialogStack.splice(idx, 1)
      if (dialogStack.length === 0) {
        const root = document.getElementById('root')
        root?.removeAttribute('inert')
        document.body.style.overflow = ''
      }
      trigger?.focus?.()
    }
  }, [])

  return ref
}
