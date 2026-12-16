// Lote C: "Calcular frete" na conversa. Funções puras (sem imports) usadas pela tela e pelo teste de contratos.
export interface OpcaoFrete {
  tipo: string
  nome: string
  valor: number | null
  prazo_dias: number | null
  gratis: boolean
  a_combinar?: boolean
  obs?: string
}
export interface ResultadoFrete {
  ok: boolean
  endereco: { cep: string; logradouro: string | null; bairro: string | null; cidade: string | null; uf: string | null }
  frete_gratis: boolean
  regiao_central: boolean
  pedido_minimo: number | null
  valor_considerado: number | null
  falta_para_frete_gratis: number | null
  opcoes: OpcaoFrete[]
  correios: { disponivel: boolean; motivo: string | null; origem_pacote: 'pedido' | 'padrao' | 'manual' }
}

export const cepSoDigitos = (v: string): string => String(v ?? '').replace(/\D/g, '').slice(0, 8)
export const cepValido = (v: string): boolean => cepSoDigitos(v).length === 8
export const cepFormatado = (v: string): string => {
  const d = cepSoDigitos(v)
  return d.length > 5 ? `${d.slice(0, 5)}-${d.slice(5)}` : d
}

const brl = (v: number) => v.toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' })

export function valorOpcao(o: OpcaoFrete): string {
  if (o.gratis) return 'Grátis'
  if (o.a_combinar || o.valor == null) return 'A combinar'
  return brl(o.valor)
}

export function prazoOpcao(o: OpcaoFrete): string | null {
  if (!o.prazo_dias) return null
  return `até ${o.prazo_dias} ${o.prazo_dias === 1 ? 'dia útil' : 'dias úteis'}`
}

export const MOTIVO_CORREIOS: Record<string, string> = {
  a_confirmar: 'Cotação dos Correios indisponível no momento. Confirmamos o valor com você.',
  indisponivel: 'Os Correios não responderam agora. Confirmamos o valor com você.',
  pacote_grande: 'Volume acima do limite dos Correios. Combinamos outra forma de envio.',
}

/** Texto para colar no chat (WhatsApp). Sem custo, margem, fornecedor nem endereço interno. */
export function resumoFrete(r: ResultadoFrete): string {
  const e = r.endereco
  const local = [e.bairro, [e.cidade, e.uf].filter(Boolean).join('/')].filter(Boolean).join(' · ')
  const linhas = [`*Frete para o CEP ${cepFormatado(e.cep)}*`, local]
  for (const o of r.opcoes) {
    const prazo = prazoOpcao(o)
    linhas.push(`• ${o.nome}: ${valorOpcao(o)}${prazo ? ` (${prazo})` : ''}${o.obs ? `, ${o.obs}` : ''}`)
  }
  if (!r.correios.disponivel && r.correios.motivo && MOTIVO_CORREIOS[r.correios.motivo]) linhas.push(MOTIVO_CORREIOS[r.correios.motivo])
  if (!r.frete_gratis && r.falta_para_frete_gratis && r.falta_para_frete_gratis > 0) linhas.push(`Faltam ${brl(r.falta_para_frete_gratis)} para o frete grátis.`)
  linhas.push('Sua Gráfica BH')
  return linhas.filter(Boolean).join('\n')
}
