-- Lote 3 (02/12/2026): "mostrar a arte antes de pagar" e "ver a arte antes" também abrem a Arte s/ Pagamento (única porta
-- no fechamento híbrido). "Vou mandar a arte" segue fora: é o cliente enviando material, não pedindo para ver.
create or replace function private.msg_quer_ver_arte(p_texto text)
returns boolean language sql immutable set search_path = '' as $function$
  select coalesce(p_texto, '') ~* '(pr[eé]via|mock-?up|(mostr|ver|vej|mand|envi|saber)\w*.{0,30}como\s+(vai\s+|ia\s+|iria\s+|v[aã]o\s+)?fic(a|aria|ar|ou)|como\s+(vai\s+|iria\s+|ia\s+)?ficar\s+(a|na|com)\s+(minha\s+)?arte|ver\s+(a|essa|minha|nossa|uma)\s+arte|prova\s+(da|de)\s+arte|(antes\s+de\s+(pagar|imprimir|fechar)).{0,40}(ver|mostr|enviar|mandar)|(ver|mostr\w*|mand\w*).{0,30}(layout|modelo\s+pronto|como\s+ficou))'
      or coalesce(p_texto, '') ~* '((\mmostr\w*|\mver\M|\mvej\w*|\mconferir|\maprovar)\s+(\w+\s+){0,3}arte.{0,30}antes|\marte\s+(pronta\s+)?antes\s+(de|do)\s+(pagar|pagamento|fechar))';
$function$;
