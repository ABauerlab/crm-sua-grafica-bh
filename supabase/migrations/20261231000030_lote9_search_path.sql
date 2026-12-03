-- Lote 9: fixa o search_path de private.kanban_ecommerce (advisor function_search_path_mutable). Idempotente.
set lock_timeout = '3s';
alter function private.kanban_ecommerce(public.orders) set search_path = '';
