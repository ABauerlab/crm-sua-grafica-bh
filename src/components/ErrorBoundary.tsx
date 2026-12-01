import { Component, type ErrorInfo, type ReactNode } from 'react'
import { Button } from '@/components/ui/button'
import { supabase } from '@/lib/supabase'

const CHAVE = 'sgbh.recarregou'

/** Erro de arquivo de tela que sumiu depois de uma publicação nova (aba antiga). */
export const erroDeVersaoAntiga = (e: unknown) =>
  /dynamically imported module|Importing a module script failed|Loading chunk|ChunkLoadError|error loading dynamically imported|Failed to fetch dynamically|error loading dynamically|Failed to load module script|MIME type|Unable to preload CSS/i.test(String((e as Error)?.message ?? e))

/** Recarrega uma única vez (por minuto) para pegar a versão nova; devolve se recarregou. */
export function recarregarUmaVez(): boolean {
  try {
    const ultima = Number(sessionStorage.getItem(CHAVE) ?? 0)
    if (Date.now() - ultima < 60_000) return false
    sessionStorage.setItem(CHAVE, String(Date.now()))
  } catch {
    return false
  }
  window.location.reload()
  return true
}

const versaoEmUso = () => [...document.scripts].map((s) => /\/assets\/index-[A-Za-z0-9_-]+\.js/.exec(s.src)?.[0]).find(Boolean) ?? 'dev'

/** Manda o erro para `front_erros` (só texto técnico). Nunca pode quebrar a tela de erro. */
function registrarErro(erro: unknown, componente?: string) {
  try {
    const e = erro as Error
    void supabase
      .rpc('registrar_erro_front', {
        p_rota: window.location.pathname,
        p_mensagem: String(e?.message ?? erro),
        p_pilha: e?.stack ?? null,
        p_componente: componente ?? null,
        p_versao: versaoEmUso(),
        p_agente: navigator.userAgent,
      })
      .then(() => undefined, () => undefined)
  } catch {
    /* sem registro, a tela segue funcionando */
  }
}

type Props = {
  children: ReactNode
  /** Quando muda (ex.: a rota), o erro é limpo e a tela tenta de novo. */
  resetKey?: string
  /** true: mostra só dentro da área da página, mantendo o menu lateral. */
  emLinha?: boolean
}

/** Evita a tela branca: qualquer erro de tela vira um aviso com botão, e versão antiga recarrega sozinha.
 * O erro é registrado em `front_erros` e a mensagem técnica aparece em "Detalhes" para quem for avisar o suporte. */
export class ErrorBoundary extends Component<Props, { erro: unknown }> {
  state = { erro: null as unknown }
  static getDerivedStateFromError(erro: unknown) {
    return { erro }
  }
  componentDidCatch(erro: unknown, info: ErrorInfo) {
    console.error('Erro de tela', erro, info.componentStack)
    if (erroDeVersaoAntiga(erro)) {
      if (recarregarUmaVez()) return
    }
    registrarErro(erro, info.componentStack ?? undefined)
  }
  componentDidUpdate(prev: Props) {
    if (this.state.erro && prev.resetKey !== this.props.resetKey) this.setState({ erro: null })
  }
  render() {
    if (!this.state.erro) return this.props.children
    const e = this.state.erro as Error
    const versaoAntiga = erroDeVersaoAntiga(e)
    return (
      <div
        role="alert"
        className={`flex flex-col items-center justify-center gap-3 bg-background p-6 text-center ${this.props.emLinha ? 'min-h-[60vh]' : 'min-h-screen'}`}
      >
        <p className="text-lg font-semibold">{versaoAntiga ? 'Tem uma versão nova do CRM.' : 'Algo deu errado nesta tela.'}</p>
        <p className="max-w-sm text-sm text-muted-foreground">
          {versaoAntiga
            ? 'Esta aba ficou com a versão antiga. Atualize para continuar.'
            : 'Seus dados estão salvos. Recarregue para continuar; se repetir, avise o suporte (o erro já foi registrado).'}
        </p>
        <div className="flex gap-2">
          <Button onClick={() => window.location.reload()}>Recarregar</Button>
          {!versaoAntiga && <Button variant="outline" onClick={() => this.setState({ erro: null })}>Tentar de novo</Button>}
        </div>
        <details className="max-w-md text-xs text-muted-foreground">
          <summary className="cursor-pointer">Detalhes para o suporte</summary>
          <p className="mt-1 break-words font-mono">{String(e?.message ?? e)}</p>
        </details>
      </div>
    )
  }
}
