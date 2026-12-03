import { Monitor, Moon, Sun, type LucideIcon } from 'lucide-react'
import { cn } from '@/lib/utils'
import { useTheme, type ThemePreference } from '@/lib/theme'

const OPCOES: { value: ThemePreference; label: string; icon: LucideIcon }[] = [
  { value: 'claro', label: 'Claro', icon: Sun },
  { value: 'escuro', label: 'Escuro', icon: Moon },
  { value: 'sistema', label: 'Sistema', icon: Monitor },
]

/**
 * Alternador de tema Claro / Escuro / Sistema (Lote 12).
 * `variant="sidebar"` para o menu lateral escuro; `compact` mostra só os ícones (menu recolhido).
 */
export function ThemeToggle({ variant = 'default', compact = false, className }: { variant?: 'default' | 'sidebar'; compact?: boolean; className?: string }) {
  const { preference, setPreference } = useTheme()
  const naSidebar = variant === 'sidebar'
  return (
    <div
      role="radiogroup"
      aria-label="Tema da tela"
      className={cn(
        'flex gap-1 rounded-md p-1',
        naSidebar ? 'bg-white/5' : 'border bg-secondary/60',
        compact && 'flex-col',
        className,
      )}
    >
      {OPCOES.map(({ value, label, icon: Icon }) => {
        const ativo = preference === value
        return (
          <button
            key={value}
            type="button"
            role="radio"
            aria-checked={ativo}
            aria-label={`Tema ${label.toLowerCase()}`}
            title={`Tema ${label.toLowerCase()}`}
            onClick={() => setPreference(value)}
            className={cn(
              'flex min-h-11 min-w-0 flex-1 items-center justify-center gap-1.5 rounded-sm px-1.5 text-xs font-semibold transition-colors md:min-h-9',
              naSidebar && !compact && 'md:min-h-12 md:flex-col md:gap-0.5 md:text-[11px]',
              naSidebar
                ? ativo
                  ? 'bg-white/15 text-white'
                  : 'text-sidebar-foreground/70 hover:bg-white/10 hover:text-white'
                : ativo
                  ? 'bg-card text-foreground shadow-sm'
                  : 'text-muted-foreground hover:text-foreground',
            )}
          >
            <Icon className="h-4 w-4 shrink-0" aria-hidden />
            {!compact && <span>{label}</span>}
          </button>
        )
      })}
    </div>
  )
}
