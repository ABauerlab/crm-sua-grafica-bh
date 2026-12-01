/**
 * Período do Painel (/painel): atalhos, mês específico e intervalo personalizado, todos cortados em
 * America/Sao_Paulo (horário de Brasília), independente do fuso do navegador do atendente.
 *
 * O Brasil não tem mais horário de verão desde 2019: America/Sao_Paulo é UTC-3 o ano inteiro. Isso
 * permite calcular os cortes com aritmética simples (sem Intl.DateTimeFormat nem banco de fuso),
 * olhando só o deslocamento fixo de 3 horas.
 */

const SP_OFFSET_MS = 3 * 60 * 60 * 1000
const DAY_MS = 86_400_000

/** Lê ano/mês/dia/hora/minuto como aparecem no relógio de São Paulo, para um instante UTC qualquer. */
function spParts(instantMs: number) {
  const d = new Date(instantMs - SP_OFFSET_MS)
  return { y: d.getUTCFullYear(), m: d.getUTCMonth(), d: d.getUTCDate(), h: d.getUTCHours(), mi: d.getUTCMinutes() }
}

/** Converte um horário local de São Paulo (ano, mês 0-indexado, dia, hora, minuto) no instante UTC correspondente. */
function spDate(y: number, m: number, d: number, h = 0, mi = 0): Date {
  return new Date(Date.UTC(y, m, d, h, mi, 0, 0) + SP_OFFSET_MS)
}

/** Meia-noite de São Paulo do dia em que cai o instante informado (ou agora). */
export function spStartOfDay(instant: Date | number = Date.now()): Date {
  const p = spParts(instant instanceof Date ? instant.getTime() : instant)
  return spDate(p.y, p.m, p.d)
}

/** dd/mm/aaaa no horário de São Paulo. */
export function formatSpDate(instant: Date | number): string {
  const p = spParts(instant instanceof Date ? instant.getTime() : instant)
  return `${String(p.d).padStart(2, '0')}/${String(p.m + 1).padStart(2, '0')}/${p.y}`
}

/** "aaaa-mm-dd" (para <input type="date">), no horário de São Paulo. */
export function toSpDateInput(instant: Date | number): string {
  const p = spParts(instant instanceof Date ? instant.getTime() : instant)
  return `${p.y}-${String(p.m + 1).padStart(2, '0')}-${String(p.d).padStart(2, '0')}`
}

/** "aaaa-mm" (para <input type="month">), no horário de São Paulo. */
export function toSpMonthInput(instant: Date | number): string {
  const p = spParts(instant instanceof Date ? instant.getTime() : instant)
  return `${p.y}-${String(p.m + 1).padStart(2, '0')}`
}

export type PeriodKey = 'hoje' | 'ontem' | 'mes_atual' | 'mes_passado' | '7d' | '30d' | '90d' | 'mes' | 'personalizado'

export const PERIOD_PRESETS: { key: PeriodKey; label: string }[] = [
  { key: 'mes_atual', label: 'Este mês' },
  { key: 'hoje', label: 'Hoje' },
  { key: 'ontem', label: 'Ontem' },
  { key: 'mes_passado', label: 'Mês passado' },
  { key: '7d', label: 'Últimos 7 dias' },
  { key: '30d', label: 'Últimos 30 dias' },
  { key: '90d', label: 'Últimos 90 dias' },
  { key: 'mes', label: 'Mês específico…' },
  { key: 'personalizado', label: 'Período personalizado…' },
]
export const periodPresetLabel = (key: PeriodKey) => PERIOD_PRESETS.find((p) => p.key === key)?.label ?? key

export interface Period {
  key: PeriodKey
  /** Instante UTC exato, início inclusivo. */
  from: Date
  /** Instante UTC exato, fim exclusivo. */
  to: Date
  label: string
}

/** Parâmetros extra guardados na URL para os atalhos que precisam deles. */
export interface PeriodParams {
  periodo?: string
  de?: string
  ate?: string
  mes?: string
}

/** "N dias atrás" não existe de verdade com datas, mas com deslocamento fixo de 3h e sem DST, dias são sempre 86.400.000 ms. */
function spAddDays(d: Date, n: number): Date {
  return new Date(d.getTime() + n * DAY_MS)
}

/**
 * Resolve os parâmetros da URL no período efetivo (instantes UTC exatos). `now` é injetável nos testes.
 * Em caso de parâmetro inválido ou ausente, cai no padrão: "Este mês".
 */
export function resolvePeriod(params: PeriodParams, now: Date = new Date()): Period {
  const key = (PERIOD_PRESETS.some((p) => p.key === params.periodo) ? params.periodo : 'mes_atual') as PeriodKey
  const today0 = spStartOfDay(now)
  const todayP = spParts(now.getTime())

  switch (key) {
    case 'hoje':
      return { key, from: today0, to: spAddDays(today0, 1), label: periodPresetLabel(key) }
    case 'ontem':
      return { key, from: spAddDays(today0, -1), to: today0, label: periodPresetLabel(key) }
    case 'mes_passado': {
      const from = spDate(todayP.y, todayP.m - 1, 1)
      const to = spDate(todayP.y, todayP.m, 1)
      return { key, from, to, label: periodPresetLabel(key) }
    }
    case '7d':
      return { key, from: spAddDays(today0, -6), to: spAddDays(today0, 1), label: periodPresetLabel(key) }
    case '30d':
      return { key, from: spAddDays(today0, -29), to: spAddDays(today0, 1), label: periodPresetLabel(key) }
    case '90d':
      return { key, from: spAddDays(today0, -89), to: spAddDays(today0, 1), label: periodPresetLabel(key) }
    case 'mes': {
      const [yStr, mStr] = (params.mes ?? '').split('-')
      const y = Number(yStr)
      const m = Number(mStr) - 1
      if (Number.isFinite(y) && Number.isFinite(m) && m >= 0 && m <= 11) {
        return { key, from: spDate(y, m, 1), to: spDate(y, m + 1, 1), label: `${MESES[m]}/${y}` }
      }
      return resolvePeriod({ periodo: 'mes_atual' }, now)
    }
    case 'personalizado': {
      const de = parseSpDateInput(params.de)
      const ate = parseSpDateInput(params.ate)
      if (de && ate) {
        const from = spDateFromParts(de)
        const to = spAddDays(spDateFromParts(ate), 1)
        if (to > from) return { key, from, to, label: periodPresetLabel(key) }
      }
      return resolvePeriod({ periodo: 'mes_atual' }, now)
    }
    case 'mes_atual':
    default:
      return { key: 'mes_atual', from: spDate(todayP.y, todayP.m, 1), to: now, label: periodPresetLabel('mes_atual') }
  }
}

const MESES = ['janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro']

function parseSpDateInput(s: string | undefined): { y: number; m: number; d: number } | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s ?? '')
  if (!match) return null
  return { y: Number(match[1]), m: Number(match[2]) - 1, d: Number(match[3]) }
}
function spDateFromParts(p: { y: number; m: number; d: number }): Date {
  return spDate(p.y, p.m, p.d)
}

/** Período anterior de mesmo tamanho, imediatamente antes (usado no modo demonstração, que não passa pela RPC). */
export function previousPeriod(p: Pick<Period, 'from' | 'to'>): { from: Date; to: Date } {
  const dur = p.to.getTime() - p.from.getTime()
  return { from: new Date(p.from.getTime() - dur), to: p.from }
}

/** "01/12/2026 a 01/12/2026 — Este mês": intervalo exato (fim exclusivo mostrado como o último dia incluso) + nome do atalho. */
export function describePeriod(p: Period): string {
  const ateInclusivo = new Date(p.to.getTime() - 1)
  return `${formatSpDate(p.from)} a ${formatSpDate(ateInclusivo)} — ${p.label}`
}

/** Serializa o período nos query params da URL (useSearchParams). */
export function periodToSearchParams(p: Period): Record<string, string> {
  if (p.key === 'personalizado') return { periodo: p.key, de: toSpDateInput(p.from), ate: toSpDateInput(new Date(p.to.getTime() - 1)) }
  if (p.key === 'mes') return { periodo: p.key, mes: toSpMonthInput(new Date(p.to.getTime() - 1)) }
  return { periodo: p.key }
}

/** Quantos dias o período cobre (para decidir série diária x semanal no gráfico). */
export function periodDays(p: Pick<Period, 'from' | 'to'>): number {
  return Math.max(1, Math.round((p.to.getTime() - p.from.getTime()) / DAY_MS))
}
