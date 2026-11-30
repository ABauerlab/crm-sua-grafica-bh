-- "vou ligar o computador" não é pedido de ligação: depois de "ligar" o verbo não pode vir seguido de artigo ou pronome de objeto.
create or replace function private.msg_quer_ligar(p_texto text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_texto, '') ~* '(me\s+lig[ae]r?\y|me\s+liguem?\y|me\s+telefon|(pode|posso|poderia|vou|quero|queria|gostaria\s+de|preciso|prefiro|d[aá]\s+pra|consigo)\s+(te\s+|lhe\s+|voc[eê]s?\s+)?lig(ar|o)\y(?!\s+(o|a|os|as|um|uma|meu|minha|esse|essa|isso|aquele)\y)|lig(ar|o)\s+(pra|para|ai|aí|pro?\s+voc|na\s+gr[aá]fica|a[ií])|(qual|me\s+(passa|manda|d[aá])|tem)\s+.{0,25}(telefone|n[uú]mero|contato)\s+.{0,20}(lig|fixo|telefon)|(falar|conversar|resolver)\s+(por|no|pelo|via|numa|em)\s+(telefone|liga[cç][aã]o|voz|chamada)|(chamada|liga[cç][aã]o)\s+(de\s+)?(voz|v[ií]deo|telef)|telefone\s+(fixo|de\s+voc[eê]s|da\s+gr[aá]fica)|n[uú]mero\s+(fixo|para\s+ligar|pra\s+ligar))';
$$;
