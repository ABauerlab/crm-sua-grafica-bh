'use client'
import { useState } from 'react'
import { Check, FileText } from 'lucide-react'
import { apenasDigitos, chamar, documentoValido, emailValido, mascaraDocumento, type Checkout } from '@/lib/pagar'

/**
 * Dados da nota fiscal (Lote 10): OPCIONAIS e nunca travam o Pix. Aparecem recolhidos antes do pagamento e
 * na tela de sucesso depois dele. Só valida o que o cliente preencher; nada é apagado depois de um erro.
 */
export function DadosNota({ token, c, onSalvo, posPagamento = false }: { token: string; c: Checkout; onSalvo: () => void; posPagamento?: boolean }) {
  const [nome, setNome] = useState(c.cliente.nome ?? '')
  const [email, setEmail] = useState(c.cliente.email ?? '')
  const [doc, setDoc] = useState('')
  const [erro, setErro] = useState<string | null>(null)
  const [salvando, setSalvando] = useState(false)
  const [salvo, setSalvo] = useState(false)

  async function salvar(e: React.FormEvent) {
    e.preventDefault()
    setErro(null)
    const n = nome.trim(), m = email.trim(), d = apenasDigitos(doc)
    if (!n && !m && !d) return setErro('Preencha pelo menos um campo.')
    if (n && n.length < 3) return setErro('Informe seu nome completo.')
    if (m && !emailValido(m)) return setErro('Confira o e-mail.')
    if (d && !documentoValido(d)) return setErro('CPF ou CNPJ inválido. Confira os números.')
    setSalvando(true)
    const r = await chamar('dados', { acao: 'nota', token, nome: n, email: m, documento: d })
    setSalvando(false)
    if (r.dados.ok) { setSalvo(true); onSalvo() } else setErro(String(r.dados.mensagem ?? 'Não foi possível salvar. Tente de novo.'))
  }

  if (salvo) {
    return (
      <p className="flex items-center gap-2 rounded-lg bg-[#0E8A3E]/10 p-3 text-sm font-bold text-[#0E8A3E]">
        <Check className="h-5 w-5 shrink-0" aria-hidden />Dados da nota fiscal salvos. Obrigado!
      </p>
    )
  }
  const campo = 'mt-1 h-12 w-full rounded-lg border border-black/20 bg-white px-3 text-base outline-none focus:border-magenta focus:ring-2 focus:ring-magenta/25'
  return (
    <form onSubmit={salvar} className="text-left" aria-label="Dados para a nota fiscal" noValidate>
      {posPagamento && (
        <p className="mb-1 flex items-center gap-2 font-black"><FileText className="h-5 w-5 text-magenta" aria-hidden />Dados para a nota fiscal</p>
      )}
      <p className="mb-3 text-sm text-black/60">
        {posPagamento ? 'Para emitir a sua nota fiscal, complete o que faltar. Leva 30 segundos.' : 'Opcional. Se preferir, você completa depois do pagamento.'}
      </p>
      <div className="grid gap-3 sm:grid-cols-2">
        <label className="text-sm font-semibold sm:col-span-2">Nome completo ou razão social<input className={campo} value={nome} onChange={(e) => setNome(e.target.value)} autoComplete="name" /></label>
        <label className="text-sm font-semibold">E-mail<input className={campo} type="email" inputMode="email" value={email} onChange={(e) => setEmail(e.target.value)} autoComplete="email" /></label>
        <label className="text-sm font-semibold">CPF ou CNPJ<input className={campo} inputMode="numeric" value={doc} onChange={(e) => setDoc(mascaraDocumento(e.target.value))} placeholder={c.cliente.tem_documento ? `salvo, termina em ${c.cliente.documento_final}` : '000.000.000-00'} autoComplete="off" /></label>
      </div>
      {erro && <p role="alert" className="mt-3 rounded-lg bg-red-50 p-3 text-sm font-semibold text-red-700">{erro}</p>}
      <button type="submit" disabled={salvando} className="mt-3 inline-flex h-12 w-full items-center justify-center rounded-lg bg-tinta px-5 font-bold text-white hover:bg-magenta disabled:opacity-60 sm:w-auto">{salvando ? 'Salvando...' : 'Salvar dados da nota'}</button>
    </form>
  )
}
