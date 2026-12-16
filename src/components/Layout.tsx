import * as Dialog from '@radix-ui/react-dialog'
import {
  AlertTriangle,
  BarChart3,
  Bot,
  Volume2,
  VolumeX,
  Bell,
  ChevronsLeft,
  ClipboardList,
  ChevronsRight,
  FileCheck2,
  Wallet,
  X,
  KanbanSquare,
  ListChecks,
  LogOut,
  Megaphone,
  Menu as MenuIcon,
  Ellipsis,
  MessageSquare,
  Package,
  PhoneCall,
  PhoneOutgoing,
  Search,
  Settings,
  Store,
  Users,
  type LucideIcon,
} from 'lucide-react'
import { useEffect, useState, type FormEvent } from 'react'
import { Link, NavLink, Outlet, useLocation, useNavigate } from 'react-router-dom'
import { ErrorBoundary } from '@/components/ErrorBoundary'
import { useAuth } from '@/auth/AuthProvider'
import { Logo, LogoMark } from '@/components/brand/Logo'
import { Menu, MenuContent, MenuItem, MenuLabel, MenuSeparator, MenuTrigger } from '@/components/ui/menu'
import { useAlertasPendentes, useMarcarLidos } from '@/hooks/alertas'
import { useConversations, useQualityAlerts, useRealtimeSync } from '@/hooks/queries'
import { atualizarSelo } from '@/lib/push'
import { DEFAULTS, useSaveSetting, useSetting } from '@/hooks/settings'
import { setSoundEnabled, soundEnabled } from '@/lib/notify'
import { useToast } from '@/components/ui/toast'
import { supabase } from '@/lib/supabase'
import { NovaVersao } from '@/components/NovaVersao'
import { ThemeToggle } from '@/components/ThemeToggle'
import { cn } from '@/lib/utils'
import { useQuery } from '@tanstack/react-query'

const NAV: { to: string; label: string; icon: LucideIcon; admin?: boolean }[] = [
  { to: '/painel', label: 'Painel', icon: BarChart3 },
  { to: '/laura', label: 'Laura / IA', icon: Bot },
  { to: '/kanban', label: 'Kanban', icon: KanbanSquare },
  { to: '/ligar-agora', label: 'Ligar agora', icon: PhoneOutgoing },
  { to: '/pedidos', label: 'Pedidos', icon: ClipboardList },
  { to: '/inbox', label: 'Conversas', icon: MessageSquare },
  { to: '/contatos', label: 'Contatos', icon: Users },
  { to: '/catalogo', label: 'Catálogo e Kits', icon: Package },
  { to: '/ecommerce', label: 'E-commerce', icon: Store },
  { to: '/campanhas', label: 'Campanhas', icon: Megaphone },
  { to: '/financeiro', label: 'Financeiro', icon: Wallet },
  { to: '/bling', label: 'Bling e NF', icon: FileCheck2 },
  { to: '/prospeccao', label: 'Prospecção', icon: PhoneCall },
  { to: '/tarefas', label: 'Tarefas', icon: ListChecks },
  { to: '/configuracoes', label: 'Configurações', icon: Settings },
]

function NavList({ collapsed, onNavigate }: { collapsed: boolean; onNavigate?: () => void }) {
  const { profile } = useAuth()
  return (
    <nav aria-label="Principal" className="flex flex-1 flex-col gap-0.5 px-2">
      {NAV.filter((n) => !n.admin || profile?.role === 'admin').map(({ to, label, icon: Icon }) => (
        <NavLink
          key={to}
          to={to}
          title={collapsed ? label : undefined}
          onClick={onNavigate}
          className={({ isActive }) =>
            cn(
              'relative flex min-h-11 items-center gap-3 rounded-md px-3 text-sm font-medium text-sidebar-foreground/75 transition-colors hover:bg-white/10 hover:text-white md:min-h-10',
              collapsed && 'justify-center px-0',
              isActive && 'bg-white/10 text-white before:absolute before:inset-y-2 before:left-0 before:w-[3px] before:rounded-r before:bg-brand-cyan',
            )
          }
        >
          <Icon className="h-[18px] w-[18px] shrink-0" aria-hidden />
          <span className={cn(collapsed && 'sr-only')}>{label}</span>
        </NavLink>
      ))}
    </nav>
  )
}

function useWhatsAppStatus() {
  return useQuery({
    queryKey: ['wa-status'],
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.from('messages').select('created_at').order('created_at', { ascending: false }).limit(1)
      if (error) throw error
      return (data?.[0]?.created_at as string | undefined) ?? null
    },
  })
}

function timeAgo(iso: string): string {
  const mins = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000))
  if (mins < 1) return 'agora'
  if (mins < 60) return `${mins} min`
  if (mins < 48 * 60) return `${Math.round(mins / 60)} h`
  return `${Math.round(mins / 1440)} d`
}

/** Estado global do agente de IA com botão para pausar todo o atendimento automático. */
function AgentSwitch() {
  const toast = useToast()
  const { data } = useSetting('agent')
  const save = useSaveSetting('agent')
  const agent = data ?? DEFAULTS.agent
  const on = agent.enabled

  function toggle() {
    if (on && !window.confirm('Pausar a IA em todas as conversas? Ninguém será respondido automaticamente até você ligar de novo.')) return
    save.mutate(
      { ...agent, enabled: !on },
      {
        onSuccess: () => {
          void supabase.from('agent_logs').insert({ actor: 'humano', action: on ? 'pausou_ia' : 'ligou_ia', detail: {}, result: 'ok' })
          toast('ok', on ? 'IA pausada em todas as conversas.' : 'IA ligada.')
        },
        onError: (e) => toast('error', e.message),
      },
    )
  }

  return (
    <button
      onClick={toggle}
      disabled={save.isPending}
      aria-pressed={on}
      title={on ? 'A IA está atendendo. Clique para pausar tudo.' : 'A IA está pausada. Clique para ligar.'}
      className={cn(
        'flex min-h-11 items-center gap-2 rounded-md border px-2.5 text-xs font-bold md:min-h-9',
        on ? 'border-brand-blue bg-brand-blue text-white' : 'border-brand-yellow bg-brand-yellow/30 text-ink',
      )}
    >
      <Bot className="h-4 w-4" aria-hidden />
      <span className="hidden sm:inline">{on ? 'IA ligada · Pausar IA' : 'IA pausada · Ligar IA'}</span>
      <span className="sm:hidden">{on ? 'IA' : 'Pausada'}</span>
    </button>
  )
}

function Topbar({ onMenu }: { onMenu: () => void }) {
  const { session, signOut } = useAuth()
  const navigate = useNavigate()
  const { data: convs } = useConversations()
  const { data: lastMsg, isError } = useWhatsAppStatus()
  const [q, setQ] = useState('')
  const [sound, setSound] = useState(soundEnabled)
  const unread = (convs ?? []).reduce((n, c) => n + c.unread_count, 0)
  const recent = lastMsg && Date.now() - new Date(lastMsg).getTime() < 24 * 3_600_000

  function onSearch(e: FormEvent) {
    e.preventDefault()
    const t = q.trim()
    if (t) navigate(`/kanban?q=${encodeURIComponent(t)}`)
  }

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault()
        document.querySelector<HTMLInputElement>('input[aria-label="Busca global"]')?.focus()
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [])

  useEffect(() => {
    document.title = unread > 0 ? `(${unread}) Sua Gráfica BH | CRM` : 'Sua Gráfica BH | CRM'
  }, [unread])

  return (
    <header className="pt-safe flex min-h-14 shrink-0 items-center gap-2 border-b bg-card/90 px-3 backdrop-blur supports-[backdrop-filter]:bg-card/75">
      <button onClick={onMenu} aria-label="Abrir menu" className="flex h-11 w-11 items-center justify-center rounded-md hover:bg-secondary md:hidden">
        <MenuIcon className="h-5 w-5" />
      </button>
      <form onSubmit={onSearch} role="search" className="relative min-w-0 flex-1 md:max-w-md">
        <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted-foreground" aria-hidden />
        <input
          type="search"
          value={q}
          onChange={(e) => setQ(e.target.value)}
          placeholder="Buscar pedido, cliente ou produto (Ctrl+K)"
          aria-label="Busca global"
          className="h-11 w-full rounded-md border border-input bg-secondary/60 pl-9 pr-3 text-base placeholder:text-muted-foreground md:h-10 md:text-sm"
        />
      </form>
      <div className="ml-auto flex items-center gap-1">
        <AgentSwitch />
        <span
          className="hidden items-center gap-2 rounded-md border px-2.5 py-1.5 text-xs font-medium sm:flex"
          title={lastMsg ? `Última mensagem há ${timeAgo(lastMsg)}` : 'Nenhuma mensagem ainda'}
        >
          <span className={cn('h-2 w-2 rounded-full', isError ? 'bg-brand-red' : recent ? 'bg-brand-green' : 'bg-brand-yellow')} aria-hidden />
          WhatsApp {isError ? 'sem conexão' : recent ? 'ativo' : lastMsg ? `parado há ${timeAgo(lastMsg)}` : 'sem mensagens'}
        </span>
        <Link to="/inbox" aria-label={unread ? `${unread} mensagens não lidas` : 'Notificações'} className="relative flex h-11 w-11 items-center justify-center rounded-md hover:bg-secondary md:h-10 md:w-10">
          <Bell className="h-5 w-5" />
          {unread > 0 && (
            <span className="absolute right-1 top-1 flex h-4 min-w-4 items-center justify-center rounded-full bg-brand-magenta px-1 text-[10px] font-bold text-white tabular">
              {unread > 99 ? '99+' : unread}
            </span>
          )}
        </Link>
        <Menu>
          <MenuTrigger aria-label="Menu da conta" className="flex h-11 w-11 items-center justify-center rounded-full bg-ink text-sm font-black text-white md:h-10 md:w-10">
            {(session?.user.email ?? 'U').slice(0, 1).toUpperCase()}
          </MenuTrigger>
          <MenuContent align="end">
            <MenuLabel className="px-2.5 py-1.5 text-xs text-muted-foreground">{session?.user.email}</MenuLabel>
            <MenuSeparator />
            <MenuItem onSelect={() => navigate('/configuracoes')}>
              <Settings className="h-4 w-4" /> Configurações
            </MenuItem>
            <MenuItem
              onSelect={(e) => {
                e.preventDefault()
                setSound((v) => {
                  setSoundEnabled(!v)
                  return !v
                })
              }}
            >
              {sound ? <Volume2 className="h-4 w-4" /> : <VolumeX className="h-4 w-4" />} Som de mensagem: {sound ? 'ligado' : 'desligado'}
            </MenuItem>
            <div className="px-1 py-1">
              <p className="px-1.5 pb-1 text-xs font-medium text-muted-foreground">Tema</p>
              <ThemeToggle />
            </div>
            <MenuSeparator />
            <MenuItem onSelect={signOut}>
              <LogOut className="h-4 w-4" /> Sair
            </MenuItem>
          </MenuContent>
        </Menu>
      </div>
    </header>
  )
}

/**
 * Navegação inferior do celular (Lote 12): 4 destinos + "Mais", na zona do polegar, alvo de 56 px,
 * respeitando a área segura do iPhone. Some quando uma conversa está aberta, como no WhatsApp.
 */
export const BOTTOM_NAV: { to: string; label: string; icon: LucideIcon }[] = [
  { to: '/inbox', label: 'Conversas', icon: MessageSquare },
  { to: '/kanban', label: 'Kanban', icon: KanbanSquare },
  { to: '/pedidos', label: 'Pedidos', icon: ClipboardList },
  { to: '/financeiro', label: 'Financeiro', icon: Wallet },
]

function BottomNav({ onMore, moreOpen }: { onMore: () => void; moreOpen: boolean }) {
  const { data: convs } = useConversations()
  const location = useLocation()
  const unread = (convs ?? []).reduce((n, c) => n + c.unread_count, 0)
  const emAlgumDestino = BOTTOM_NAV.some((i) => location.pathname.startsWith(i.to))
  return (
    <nav aria-label="Navegação rápida" className="pb-safe fixed inset-x-0 bottom-0 z-30 border-t bg-card/95 backdrop-blur supports-[backdrop-filter]:bg-card/85 md:hidden">
      <div className="mx-auto flex h-16 max-w-lg items-stretch px-1">
        {BOTTOM_NAV.map(({ to, label, icon: Icon }) => {
          const badge = to === '/inbox' ? unread : 0
          return (
            <NavLink
              key={to}
              to={to}
              className={({ isActive }) =>
                cn('group relative flex min-w-0 flex-1 flex-col items-center justify-center gap-1 text-[11px] font-semibold', isActive ? 'text-foreground' : 'text-muted-foreground')
              }
            >
              {({ isActive }) => (
                <>
                  <span className={cn('flex h-8 w-14 items-center justify-center rounded-full transition-colors', isActive ? 'bg-brand-cyan/20 text-foreground' : 'group-active:bg-secondary')}>
                    <Icon className="h-5 w-5" aria-hidden strokeWidth={isActive ? 2.4 : 2} />
                  </span>
                  <span className="truncate">{label}</span>
                  {!!badge && (
                    <span className="absolute left-1/2 top-1 ml-2 flex h-[18px] min-w-[18px] items-center justify-center rounded-full bg-brand-magenta px-1 text-[10px] font-bold text-white tabular ring-2 ring-card">
                      {badge > 99 ? '99+' : badge}
                    </span>
                  )}
                </>
              )}
            </NavLink>
          )
        })}
        <button
          onClick={onMore}
          aria-expanded={moreOpen}
          aria-haspopup="dialog"
          className={cn('group flex min-w-0 flex-1 flex-col items-center justify-center gap-1 text-[11px] font-semibold', moreOpen || !emAlgumDestino ? 'text-foreground' : 'text-muted-foreground')}
        >
          <span className={cn('flex h-8 w-14 items-center justify-center rounded-full', moreOpen || !emAlgumDestino ? 'bg-brand-cyan/20' : 'group-active:bg-secondary')}>
            <Ellipsis className="h-5 w-5" aria-hidden />
          </span>
          Mais
        </button>
      </div>
    </nav>
  )
}

export default function Layout() {
  useRealtimeSync()
  const { data: alerts } = useQualityAlerts()
  const location = useLocation()
  const navigate = useNavigate()
  const { data: pendentes } = useAlertasPendentes()
  const marcarLidos = useMarcarLidos()

  // selo com o número de pendências no ícone do app (iPhone 16.4 ou superior, app instalado)
  useEffect(() => { atualizarSelo(pendentes ?? 0) }, [pendentes])

  // toque na notificação com o app já aberto: o service worker pede para abrir o pedido ou a conversa (sem recarregar)
  useEffect(() => {
    if (!('serviceWorker' in navigator)) return
    const ouvir = (e: MessageEvent) => {
      const d = e.data as { tipo?: string; url?: string } | undefined
      if (d?.tipo === 'abrir' && typeof d.url === 'string' && d.url.startsWith('/')) navigate(d.url)
    }
    navigator.serviceWorker.addEventListener('message', ouvir)
    return () => navigator.serviceWorker.removeEventListener('message', ouvir)
  }, [navigate])

  // abrir o pedido ou a conversa de um aviso marca o aviso como lido
  useEffect(() => {
    const alvo = location.pathname + location.search
    if (/^\/kanban\?pedido=|^\/inbox\/[0-9a-f-]{36}/.test(alvo)) {
      void supabase.from('alertas').update({ lido_em: new Date().toISOString() }).is('lido_em', null).like('dados->>url', `%${alvo}`).then(() => marcarLidos.reset())
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [location.pathname, location.search])
  const [collapsed, setCollapsed] = useState(() => {
    try {
      const guardado = localStorage.getItem('sgbh.nav.collapsed')
      // sem preferência salva: em tablet e notebook pequeno o menu começa recolhido para dar espaço ao conteúdo
      return guardado === null ? window.innerWidth < 1280 : guardado === '1'
    } catch {
      return false
    }
  })
  const [mobileOpen, setMobileOpen] = useState(false)
  // conversa aberta no celular ocupa a tela toda (o compositor fica no rodapé), então a barra inferior some
  const mostrarBarra = !/^\/inbox\/[^/]+/.test(location.pathname)

  useEffect(() => {
    try {
      localStorage.setItem('sgbh.nav.collapsed', collapsed ? '1' : '0')
    } catch {
      /* ignora */
    }
  }, [collapsed])

  return (
    <div className="h-dvh-full flex">
      <aside className={cn('hidden shrink-0 flex-col bg-sidebar py-4 text-sidebar-foreground transition-[width] duration-200 md:flex', collapsed ? 'w-16' : 'w-60')}>
        <div className={cn('mb-5 flex h-8 items-center px-4', collapsed && 'justify-center px-0')}>
          {collapsed ? <LogoMark className="h-7" /> : <Logo onDark />}
        </div>
        <div className="min-h-0 flex-1 overflow-y-auto">
          <NavList collapsed={collapsed} />
        </div>
        <ThemeToggle variant="sidebar" compact={collapsed} className="mx-2 mt-2" />
        <button
          onClick={() => setCollapsed((c) => !c)}
          aria-label={collapsed ? 'Expandir menu' : 'Recolher menu'}
          className="mx-2 mt-2 flex h-10 items-center justify-center gap-2 rounded-md text-xs font-medium text-sidebar-foreground/70 hover:bg-white/10 hover:text-white"
        >
          {collapsed ? <ChevronsRight className="h-4 w-4" /> : <><ChevronsLeft className="h-4 w-4" /> Recolher</>}
        </button>
      </aside>

      <Dialog.Root open={mobileOpen} onOpenChange={setMobileOpen}>
        <Dialog.Portal>
          <Dialog.Overlay className="fixed inset-0 z-40 bg-overlay/60 md:hidden" />
          <Dialog.Content className="h-dvh-full pt-safe pb-safe fixed inset-y-0 left-0 z-50 flex w-[min(20rem,86vw)] flex-col bg-sidebar py-4 text-sidebar-foreground outline-none md:hidden" aria-describedby={undefined}>
            <Dialog.Title className="sr-only">Menu</Dialog.Title>
            <div className="mb-4 flex items-center justify-between gap-2 px-4">
              <Logo onDark />
              <Dialog.Close aria-label="Fechar menu" className="flex h-11 w-11 items-center justify-center rounded-md text-sidebar-foreground/80 hover:bg-white/10 hover:text-white">
                <X className="h-5 w-5" />
              </Dialog.Close>
            </div>
            <div className="min-h-0 flex-1 overflow-y-auto">
              <NavList collapsed={false} onNavigate={() => setMobileOpen(false)} />
            </div>
            <div className="mt-3 border-t border-white/10 px-3 pt-3">
              <p className="mb-1.5 px-1 text-xs font-medium text-sidebar-foreground/60">Tema</p>
              <ThemeToggle variant="sidebar" />
            </div>
          </Dialog.Content>
        </Dialog.Portal>
      </Dialog.Root>

      <div className="flex min-w-0 flex-1 flex-col">
        <Topbar onMenu={() => setMobileOpen(true)} />
        {alerts?.map((a) => (
          <div
            key={a.title}
            role="alert"
            className={cn('flex items-start gap-2 border-b px-4 py-2 text-sm', a.level === 'danger' ? 'bg-brand-red/10' : 'bg-brand-yellow/25')}
          >
            <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
            <p>
              <strong>{a.title}.</strong> {a.detail}
            </p>
          </div>
        ))}
        <main key={location.pathname.split('/')[1]} className={cn('min-h-0 flex-1', mostrarBarra && 'pb-[calc(4rem+env(safe-area-inset-bottom))] md:pb-0')}>
          <ErrorBoundary emLinha resetKey={location.pathname}>
            <Outlet />
          </ErrorBoundary>
        </main>
        {mostrarBarra && <BottomNav onMore={() => setMobileOpen(true)} moreOpen={mobileOpen} />}
        <NovaVersao />
      </div>
    </div>
  )
}
