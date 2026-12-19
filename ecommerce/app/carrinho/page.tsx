import type { Metadata } from 'next'
import { campanhaLoja } from '@/lib/vitrine'
import { CarrinhoCliente } from './CarrinhoCliente'

export const metadata: Metadata = { title: 'Carrinho', robots: { index: false } }
export const revalidate = 300

export default async function Carrinho() {
  const campanha = await campanhaLoja()
  return <CarrinhoCliente campanha={campanha} />
}
