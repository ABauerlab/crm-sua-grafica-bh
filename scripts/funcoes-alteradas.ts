// Decide quais Edge Functions publicar a partir da lista de arquivos alterados (job "deploy-funcoes" do CI).
// Regra: muda supabase/functions/<nome>/** -> publica <nome>; muda supabase/functions/_shared/x.ts -> publica toda função
// que importa x.ts, direta ou indiretamente (um _shared que importa outro _shared também conta).
// Uso: git diff --name-only A B | node scripts/funcoes-alteradas.ts   (imprime um nome por linha)
import { existsSync, readdirSync, readFileSync, statSync } from 'node:fs'
import { dirname, join, normalize, relative } from 'node:path'

const RAIZ = 'supabase/functions'

function arquivosTs(dir: string): string[] {
  const out: string[] = []
  for (const nome of readdirSync(dir)) {
    const p = join(dir, nome)
    if (statSync(p).isDirectory()) out.push(...arquivosTs(p))
    else if (/\.(ts|tsx|js|mjs)$/.test(nome)) out.push(p)
  }
  return out
}

/** Imports relativos de um arquivo, já resolvidos para caminhos do repositório. */
export function importsRelativos(arquivo: string, conteudo: string): string[] {
  const out: string[] = []
  const re = /(?:import|export)\s[^'"]*?from\s*['"](\.{1,2}\/[^'"]+)['"]|import\s*\(\s*['"](\.{1,2}\/[^'"]+)['"]\s*\)/g
  for (const m of conteudo.matchAll(re)) out.push(normalize(join(dirname(arquivo), m[1] ?? m[2])))
  return out
}

/** Funções a publicar. `grafo` mapeia arquivo -> imports (injetável nos testes). */
export function funcoesParaPublicar(alterados: string[], funcoes: string[], grafo: Map<string, string[]>): string[] {
  const alvo = new Set(alterados.map((a) => normalize(a.trim())).filter(Boolean))
  const resultado = new Set<string>()
  const memo = new Map<string, boolean>()
  const tocaAlterado = (arquivo: string, visitando: Set<string>): boolean => {
    if (alvo.has(arquivo)) return true
    if (memo.has(arquivo)) return memo.get(arquivo)!
    if (visitando.has(arquivo)) return false
    visitando.add(arquivo)
    const r = (grafo.get(arquivo) ?? []).some((i) => tocaAlterado(i, visitando))
    visitando.delete(arquivo)
    memo.set(arquivo, r)
    return r
  }
  for (const f of funcoes) {
    const prefixo = `${RAIZ}/${f}/`
    if ([...alvo].some((a) => a.startsWith(prefixo))) { resultado.add(f); continue }
    const proprios = [...grafo.keys()].filter((k) => k.startsWith(prefixo))
    if (proprios.some((k) => tocaAlterado(k, new Set()))) resultado.add(f)
  }
  return [...resultado].sort()
}

function grafoDoDisco(): { funcoes: string[]; grafo: Map<string, string[]> } {
  const funcoes = readdirSync(RAIZ).filter((n) => !n.startsWith('_') && existsSync(join(RAIZ, n, 'index.ts')))
  const grafo = new Map<string, string[]>()
  for (const arq of arquivosTs(RAIZ)) grafo.set(normalize(relative('.', arq)), importsRelativos(arq, readFileSync(arq, 'utf8')))
  return { funcoes, grafo }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const entrada = readFileSync(0, 'utf8').split('\n')
  const { funcoes, grafo } = grafoDoDisco()
  for (const f of funcoesParaPublicar(entrada, funcoes, grafo)) console.log(f)
}
