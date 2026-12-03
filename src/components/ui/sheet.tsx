import * as Dialog from '@radix-ui/react-dialog'
import { X } from 'lucide-react'
import type { ReactNode } from 'react'
import { cn } from '@/lib/utils'

/**
 * Gaveta lateral (pedido). No celular ocupa a tela toda (100dvh, área segura do iPhone),
 * com cabeçalho fixo, botão de fechar sempre visível e rolagem interna nos filhos.
 */
export function Sheet({
  open,
  onOpenChange,
  title,
  description,
  children,
  className,
}: {
  open: boolean
  onOpenChange: (o: boolean) => void
  title: ReactNode
  description?: string
  children: ReactNode
  className?: string
}) {
  return (
    <Dialog.Root open={open} onOpenChange={onOpenChange}>
      <Dialog.Portal>
        <Dialog.Overlay className="fixed inset-0 z-40 bg-overlay/60 backdrop-blur-[2px]" />
        <Dialog.Content
          data-sheet
          className={cn(
            'h-dvh-full pt-safe pb-safe fixed inset-y-0 right-0 z-50 flex w-full flex-col overflow-hidden bg-background shadow-2xl outline-none sm:max-w-2xl sm:border-l',
            className,
          )}
          aria-describedby={description ? undefined : undefined}
        >
          <header className="flex shrink-0 items-start justify-between gap-3 border-b bg-card px-4 py-3">
            <div className="min-w-0">
              <Dialog.Title className="truncate text-lg font-black">{title}</Dialog.Title>
              {description && <Dialog.Description className="text-xs text-muted-foreground">{description}</Dialog.Description>}
            </div>
            <Dialog.Close className="-mr-1 flex h-11 w-11 shrink-0 items-center justify-center rounded-md hover:bg-secondary md:h-9 md:w-9" aria-label="Fechar">
              <X className="h-5 w-5" />
            </Dialog.Close>
          </header>
          {children}
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  )
}

/**
 * Diálogo de confirmação. No desktop fica centralizado; no celular abre como folha que sobe do rodapé,
 * com altura máxima de 100dvh, cabeçalho fixo, botão de fechar, rolagem interna e a fileira final
 * de botões (`.flex.justify-end` no fim) presa ao rodapé, para o teclado virtual nunca esconder a ação.
 */
export function Modal({
  open,
  onOpenChange,
  title,
  description,
  children,
}: {
  open: boolean
  onOpenChange: (o: boolean) => void
  title: string
  description?: string
  children: ReactNode
}) {
  return (
    <Dialog.Root open={open} onOpenChange={onOpenChange}>
      <Dialog.Portal>
        <Dialog.Overlay className="fixed inset-0 z-[60] bg-overlay/60 backdrop-blur-[2px]" />
        <Dialog.Content
          data-modal
          className={cn(
            'fixed z-[70] flex flex-col overflow-hidden border bg-elevated shadow-2xl outline-none',
            // celular: folha inferior
            'inset-x-0 bottom-0 max-h-[calc(100dvh-env(safe-area-inset-top)-0.75rem)] rounded-t-2xl',
            // tablet/desktop: centralizado
            'sm:inset-x-auto sm:bottom-auto sm:left-1/2 sm:top-1/2 sm:max-h-[min(90dvh,48rem)] sm:w-[calc(100%-2rem)] sm:max-w-md sm:-translate-x-1/2 sm:-translate-y-1/2 sm:rounded-lg',
          )}
        >
          <div className="mx-auto mt-2 h-1.5 w-10 shrink-0 rounded-full bg-border sm:hidden" aria-hidden />
          <header className="flex shrink-0 items-start justify-between gap-3 px-5 pb-1 pt-3 sm:pt-5">
            <div className="min-w-0">
              <Dialog.Title className="text-lg font-black leading-snug">{title}</Dialog.Title>
              {description && <Dialog.Description className="mt-1 text-sm text-muted-foreground">{description}</Dialog.Description>}
            </div>
            <Dialog.Close className="-mr-2 -mt-1 flex h-11 w-11 shrink-0 items-center justify-center rounded-md text-muted-foreground hover:bg-secondary hover:text-foreground md:h-9 md:w-9" aria-label="Fechar">
              <X className="h-5 w-5" />
            </Dialog.Close>
          </header>
          <div data-modal-corpo className="min-h-0 flex-1 overflow-y-auto overscroll-contain px-5 pb-[calc(1.25rem+env(safe-area-inset-bottom))] pt-3">
            {children}
          </div>
        </Dialog.Content>
      </Dialog.Portal>
    </Dialog.Root>
  )
}
