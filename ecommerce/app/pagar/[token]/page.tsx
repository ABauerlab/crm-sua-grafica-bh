import type { Metadata, Viewport } from 'next'
import { CheckoutCliente } from '@/components/pagar/CheckoutCliente'

// Página do cliente: nunca indexada, sem referrer (o token está na URL)
export const metadata: Metadata = {
  title: 'Pagamento seguro',
  robots: { index: false, follow: false },
  referrer: 'no-referrer',
}
// Lote 12: o checkout do cliente é SEMPRE tema claro (confiança e leitura no celular), mesmo com o aparelho no modo escuro
export const viewport: Viewport = { colorScheme: 'light', themeColor: '#ffffff' }
export const dynamic = 'force-dynamic'

export default async function PaginaPagar({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params
  return <CheckoutCliente token={token} />
}
