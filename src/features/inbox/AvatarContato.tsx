import { useAvatarUrl } from '@/hooks/inbox'
import { corAvatar, iniciais } from '@/lib/inbox'
import type { Contact } from '@/lib/types'
import { cn } from '@/lib/utils'

/** Lote 11: foto/logo enviada pela equipe ou, sem ela, as iniciais numa cor fixa por contato. */
export function AvatarContato({ contact, className }: { contact: Pick<Contact, 'id' | 'name' | 'wa_id' | 'avatar_path'>; className?: string }) {
  const { data: url } = useAvatarUrl(contact.avatar_path)
  return (
    <span
      aria-hidden
      className={cn('flex h-10 w-10 shrink-0 select-none items-center justify-center overflow-hidden rounded-full text-sm font-black text-white', className)}
      style={{ backgroundColor: corAvatar(contact.id) }}
    >
      {url ? <img src={url} alt="" className="h-full w-full object-cover" /> : iniciais(contact.name, contact.wa_id)}
    </span>
  )
}
