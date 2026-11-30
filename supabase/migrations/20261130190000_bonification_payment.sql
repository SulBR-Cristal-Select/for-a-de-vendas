-- Exceção comercial autorizada: TOP1051/1017 exigem condição6 consultada no ERP.
-- Venda1001 mantém a validação TGFCPL.SUGTIPNEGSAID no gateway.
-- Sem literal de label/versão: ambos continuam vindo de TGFTPV vigente.
begin;
do $patch$
declare body text; before_text text; after_text text;
begin
 select pg_get_functiondef('sul_private.online_erp_valid(jsonb,text)'::regprocedure) into body;
 before_text:='if kind=''order'' then';
 after_text:='if kind=''order'' then
  if e->''operationCode'' in (''1051''::jsonb,''1017''::jsonb)
   and e#>''{payment,code}'' is distinct from ''6''::jsonb then return false; end if;';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then
  raise exception 'Contrato incompatível: sul_private.online_erp_valid(jsonb,text)'; end if;
 body:=replace(body,before_text,after_text);
 execute body;
end $patch$;
commit;
