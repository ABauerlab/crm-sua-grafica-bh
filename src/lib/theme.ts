import { useCallback, useEffect, useSyncExternalStore } from 'react'

/** Preferência de tema do CRM (Lote 12). Guardada só no navegador; o script em index.html aplica antes da tela aparecer. */
export type ThemePreference = 'claro' | 'escuro' | 'sistema'
export type ResolvedTheme = 'claro' | 'escuro'

export const THEME_STORAGE_KEY = 'sgbh.tema'
/** Cor da barra do navegador/PWA em cada tema (fundo do app). */
export const THEME_COLOR: Record<ResolvedTheme, string> = { claro: '#F5F6F8', escuro: '#0B0D12' }

const listeners = new Set<() => void>()

export function readPreference(): ThemePreference {
  try {
    const v = localStorage.getItem(THEME_STORAGE_KEY)
    return v === 'claro' || v === 'escuro' || v === 'sistema' ? v : 'sistema'
  } catch {
    return 'sistema'
  }
}

function systemPrefersDark(): boolean {
  return typeof window !== 'undefined' && !!window.matchMedia?.('(prefers-color-scheme: dark)').matches
}

export function resolveTheme(pref: ThemePreference): ResolvedTheme {
  if (pref === 'sistema') return systemPrefersDark() ? 'escuro' : 'claro'
  return pref
}

/** Aplica a classe `dark` no <html>, o color-scheme e a cor da barra do navegador. */
export function applyTheme(pref: ThemePreference = readPreference()): ResolvedTheme {
  const resolved = resolveTheme(pref)
  const root = document.documentElement
  root.classList.toggle('dark', resolved === 'escuro')
  root.style.colorScheme = resolved === 'escuro' ? 'dark' : 'light'
  root.dataset.tema = pref
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', THEME_COLOR[resolved])
  return resolved
}

export function setPreference(pref: ThemePreference) {
  try {
    localStorage.setItem(THEME_STORAGE_KEY, pref)
  } catch {
    /* navegador sem armazenamento: aplica só nesta aba */
  }
  applyTheme(pref)
  listeners.forEach((l) => l())
}

function subscribe(cb: () => void) {
  listeners.add(cb)
  const mq = window.matchMedia?.('(prefers-color-scheme: dark)')
  const onSystem = () => {
    if (readPreference() === 'sistema') applyTheme('sistema')
    cb()
  }
  const onStorage = (e: StorageEvent) => {
    if (e.key === THEME_STORAGE_KEY) {
      applyTheme()
      cb()
    }
  }
  mq?.addEventListener?.('change', onSystem)
  window.addEventListener('storage', onStorage)
  return () => {
    listeners.delete(cb)
    mq?.removeEventListener?.('change', onSystem)
    window.removeEventListener('storage', onStorage)
  }
}

/** Tema atual e função para trocar. `resolved` já considera o tema do sistema. */
export function useTheme() {
  const preference = useSyncExternalStore(subscribe, readPreference, () => 'sistema' as ThemePreference)
  const resolved = useSyncExternalStore(
    subscribe,
    () => (document.documentElement.classList.contains('dark') ? 'escuro' : 'claro') as ResolvedTheme,
    () => 'claro' as ResolvedTheme,
  )
  useEffect(() => {
    applyTheme(preference)
  }, [preference])
  const set = useCallback((p: ThemePreference) => setPreference(p), [])
  return { preference, resolved, setPreference: set }
}
