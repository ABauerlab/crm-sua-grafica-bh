import { Input } from '@/components/ui/input'
import { Select } from '@/components/ui/select'
import { describePeriod, PERIOD_PRESETS, toSpDateInput, toSpMonthInput, type Period, type PeriodKey, type PeriodParams } from '@/lib/period'

interface Props {
  period: Period
  raw: PeriodParams
  onChange: (next: { key: PeriodKey; de?: string; ate?: string; mes?: string }) => void
}

/** Seletor de período do Painel: atalhos, mês específico e intervalo personalizado, com o intervalo exato à mostra. */
export function PeriodoFiltro({ period, raw, onChange }: Props) {
  const ateInclusivo = toSpDateInput(new Date(period.to.getTime() - 1))
  return (
    <div className="flex flex-wrap items-center gap-2">
      <Select aria-label="Período" className="w-48" value={period.key} onChange={(e) => onChange({ key: e.target.value as PeriodKey, de: raw.de, ate: raw.ate, mes: raw.mes })}>
        {PERIOD_PRESETS.map((p) => (
          <option key={p.key} value={p.key}>{p.label}</option>
        ))}
      </Select>

      {period.key === 'mes' && (
        <Input
          type="month"
          aria-label="Mês"
          className="w-36"
          value={raw.mes ?? toSpMonthInput(new Date(period.to.getTime() - 1))}
          onChange={(e) => onChange({ key: 'mes', mes: e.target.value })}
        />
      )}

      {period.key === 'personalizado' && (
        <div className="flex items-center gap-1.5">
          <Input
            type="date"
            aria-label="Data inicial"
            className="w-36"
            value={raw.de ?? toSpDateInput(period.from)}
            max={raw.ate ?? ateInclusivo}
            onChange={(e) => onChange({ key: 'personalizado', de: e.target.value, ate: raw.ate ?? ateInclusivo })}
          />
          <span className="text-xs text-muted-foreground">até</span>
          <Input
            type="date"
            aria-label="Data final"
            className="w-36"
            value={raw.ate ?? ateInclusivo}
            min={raw.de ?? toSpDateInput(period.from)}
            onChange={(e) => onChange({ key: 'personalizado', de: raw.de ?? toSpDateInput(period.from), ate: e.target.value })}
          />
        </div>
      )}

      <span className="text-xs font-medium tabular text-muted-foreground">{describePeriod(period)}</span>
    </div>
  )
}
