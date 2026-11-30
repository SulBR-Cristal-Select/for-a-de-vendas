-- Bonificação separada: TOP1051 / Raslog TOP1017. Aplicação deliberadamente manual.
-- Não aplica na origem, não envia ao ERP, não altera natureza10100000 nem condição cadastrada.
begin;
set local lock_timeout='5s';
set local statement_timeout='90s';

do $preflight$
declare sig text; role_name text; table_name text;
begin
 perform 1 from public.companies where id='432299' for update;
 if not found then raise exception 'Empresa SulBR ausente.'; end if;
 if not exists(select 1 from public.profiles p join auth.users u on u.id=p.id
 where p.id='8f2b9488-93ca-4735-9295-9894ff21b853' and p.company_id='432299' and p.active and p.role='administrador')
 then raise exception 'Willian Auth/administrador ativo não corresponde ao contrato.'; end if;
 foreach sig in array array['sul_private.member()','sul_private.erp_actor_allowed(uuid,jsonb)',
 'sul_private.submission_order(text,text)','sul_private.submission_fingerprint(jsonb)',
 'public.erp_submission_read(text)','public.erp_submission_write(uuid,text,text,text,text,jsonb)',
 'sul_private.online_erp_valid(jsonb,text)','sul_private.online_verified_valid(jsonb)',
 'sul_private.online_required(jsonb,jsonb,public.profiles)','sul_private.online_order(jsonb)',
 'public.save_workspace(jsonb,bigint,uuid)','sul_private.save_online_order(public.profiles,jsonb,jsonb,jsonb)'] loop
  if to_regprocedure(sig) is null then raise exception 'Função obrigatória ausente: %',sig; end if;
 end loop;
 -- GUCs não são credenciais: este protocolo exige ausência de DML direto, inclusive grants por coluna.
 foreach role_name in array array['anon','authenticated'] loop
  foreach table_name in array array['public.orders','public.order_items'] loop
   if has_table_privilege(role_name,table_name,'INSERT,UPDATE,DELETE,TRUNCATE')
    or has_any_column_privilege(role_name,table_name,'INSERT,UPDATE') then
    raise exception 'Contrato inseguro: % possui DML direto em %.',role_name,table_name;
   end if;
  end loop;
 end loop;
 if to_regclass('sul_private.bonification_approvals') is not null then raise exception 'Migração já instalada ou base incompatível.'; end if;
end $preflight$;

create table sul_private.bonification_approvals (
 company_id text not null check(company_id='432299'), order_id text not null,
 fingerprint text not null check(fingerprint ~ '^[0-9a-f]{64}$'),
 hash text check(hash ~ '^[0-9a-f]{64}$'), freight_type text not null check(freight_type in ('C','F')),
 state text not null check(state in ('pending','approved','rejected','withdrawn')),
 requested_by uuid not null references public.profiles(id), requested_at timestamptz not null,
 approved_by uuid references public.profiles(id), approved_at timestamptz,
 rejected_by uuid references public.profiles(id), rejected_at timestamptz,
 withdrawn_by uuid references public.profiles(id), withdrawn_at timestamptz,
 reason text, updated_at timestamptz not null,
 primary key(company_id,order_id),
 foreign key(company_id,order_id) references public.orders(company_id,id),
 check(state<>'approved' or (hash is not null and approved_by is not null and approved_by='8f2b9488-93ca-4735-9295-9894ff21b853'::uuid and approved_at is not null)),
 check(state<>'rejected' or (rejected_by is not null and rejected_by='8f2b9488-93ca-4735-9295-9894ff21b853'::uuid and rejected_at is not null and nullif(btrim(reason),'') is not null)),
 check(state<>'withdrawn' or (withdrawn_by is not null and withdrawn_at is not null))
);
-- Sem FK para orders: a auditoria sobrevive à exclusão legítima de pedido retirado/reprovado.
create table sul_private.bonification_events (
 event_id uuid primary key default gen_random_uuid(), company_id text not null check(company_id='432299'),
 order_id text not null, action text not null check(action in ('request','withdraw','approve','reject')),
 actor_id uuid not null references public.profiles(id), occurred_at timestamptz not null,
 approval jsonb not null
);
create index bonification_events_order on sul_private.bonification_events(company_id,order_id,occurred_at);
alter table sul_private.bonification_approvals enable row level security;
alter table sul_private.bonification_events enable row level security;
revoke all on table sul_private.bonification_approvals,sul_private.bonification_events from public,anon,authenticated,service_role;

create function sul_private.bonification_json(a sul_private.bonification_approvals) returns jsonb
language sql immutable set search_path=pg_catalog as $$
 select jsonb_build_object('orderId',a.order_id,'state',a.state,'fingerprint',a.fingerprint,'hash',a.hash,
 'freightType',a.freight_type,'reason',a.reason,'requestedBy',a.requested_by,'requestedAt',a.requested_at,
 'approvedBy',a.approved_by,'approvedAt',a.approved_at,'rejectedBy',a.rejected_by,'rejectedAt',a.rejected_at,
 'withdrawnBy',a.withdrawn_by,'withdrawnAt',a.withdrawn_at,'updatedAt',a.updated_at)
$$;
create function sul_private.bonification_willian(p public.profiles) returns boolean
language sql immutable set search_path=pg_catalog as $$
 select coalesce(p.id='8f2b9488-93ca-4735-9295-9894ff21b853'::uuid and p.company_id='432299'
 and p.active and p.role='administrador',false)
$$;
create function public.bonification_state(p_order_id text) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare p public.profiles; o jsonb; a sul_private.bonification_approvals;
begin
 p:=sul_private.member(); o:=sul_private.submission_order(p.company_id,p_order_id);
 if o is null or (o->>'sellerId' is distinct from p.id::text and not sul_private.bonification_willian(p))
 or coalesce(o->>'type','') not in ('Bonificação','Bonificação - Raslog')
 or not coalesce(sul_private.erp_actor_allowed(p.id,o->'erp'),false)
 then raise exception 'Bonificação fora da autorização do titular.' using errcode='42501'; end if;
 select * into a from sul_private.bonification_approvals where company_id=p.company_id and order_id=p_order_id;
 if not found then return null; end if;
 return sul_private.bonification_json(a);
end $$;
create function public.bonification_queue() returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare p public.profiles; result jsonb;
begin
 p:=sul_private.member();
 select coalesce(jsonb_agg(jsonb_build_object('orderId',o.id,'number',o.number,
 'customerName',o.data#>>'{erp,customer,name}','sellerName',coalesce(pr.name,o.data#>>'{erp,sellerName}'),
 'type',o.type,'total',o.total,'state',a.state,'reason',a.reason,'freightType',a.freight_type)
 order by a.requested_at,o.id),'[]'::jsonb) into result
 from sul_private.bonification_approvals a join public.orders o on o.company_id=a.company_id and o.id=a.order_id
 left join public.profiles pr on pr.id=o.seller_id
 where a.company_id=p.company_id and o.type in ('Bonificação','Bonificação - Raslog')
 and (o.seller_id=p.id or sul_private.bonification_willian(p))
 and coalesce(sul_private.erp_actor_allowed(p.id,o.data->'erp'),false);
 return result;
end $$;
create function public.bonification_action(p_order_id text,p_action text,p_fingerprint text default null,
 p_freight_type text default null,p_hash text default null,p_reason text default null) returns jsonb
language plpgsql security definer set search_path=pg_catalog,public as $$
declare p public.profiles; o jsonb; a sul_private.bonification_approvals; t timestamptz:=clock_timestamp(); fp text;
begin
 p:=sul_private.member();
 if p_order_id is null or length(p_order_id) not between 1 and 120
 or p_action is null or p_action not in ('request','withdraw','approve','reject') then raise exception 'Ação de bonificação inválida.'; end if;
 perform 1 from public.companies where id=p.company_id for update;
 o:=sul_private.submission_order(p.company_id,p_order_id);
 if o is null or coalesce(o->>'type','') not in ('Bonificação','Bonificação - Raslog')
 or (o->>'sellerId' is distinct from p.id::text and not sul_private.bonification_willian(p))
 or not coalesce(sul_private.erp_actor_allowed(p.id,o->'erp'),false)
 then raise exception 'Bonificação fora da autorização do titular.' using errcode='42501'; end if;
 if nullif(o->'receipt','null'::jsonb) is not null then raise exception 'Envio iniciado: aprovação não pode ser alterada.' using errcode='PT409'; end if;
 select * into a from sul_private.bonification_approvals where company_id=p.company_id and order_id=p_order_id;
 fp:=sul_private.submission_fingerprint(o);
 if p_action in ('request','approve') then
  if o#>>'{erp,mode}' is distinct from 'online' or o->>'status'='Cancelado'
  or o#>'{erp,companyCode}' is distinct from '1'::jsonb
  or o#>'{erp,operationCode}' is distinct from to_jsonb(case o->>'type' when 'Bonificação' then 1051 else 1017 end)
  or jsonb_array_length(o->'items') not between 1 and 50 then raise exception 'Contrato comercial da bonificação inválido.'; end if;
  if p_fingerprint is distinct from fp then raise exception 'Pedido mudou; confira novamente.' using errcode='PT409'; end if;
  if p_freight_type is null or p_freight_type not in ('C','F') then raise exception 'Frete deve ser CIF ou FOB.'; end if;
 end if;
 if p_action='request' then
  if o->>'sellerId' is distinct from p.id::text then raise exception 'Somente proprietário solicita aprovação.' using errcode='42501'; end if;
  if a.state in ('pending','approved') then
   if a.fingerprint=fp and a.freight_type=p_freight_type then return sul_private.bonification_json(a); end if;
   raise exception 'Retire a solicitação antes de substituí-la.' using errcode='PT409';
  end if;
  insert into sul_private.bonification_approvals(company_id,order_id,fingerprint,freight_type,state,requested_by,requested_at,updated_at)
  values(p.company_id,p_order_id,fp,p_freight_type,'pending',p.id,t,t)
  on conflict(company_id,order_id) do update set fingerprint=excluded.fingerprint,freight_type=excluded.freight_type,
   state='pending',hash=null,requested_by=excluded.requested_by,requested_at=t,updated_at=t,
   approved_by=null,approved_at=null,rejected_by=null,rejected_at=null,withdrawn_by=null,withdrawn_at=null,reason=null;
 elsif p_action='withdraw' then
  if o->>'sellerId' is distinct from p.id::text then raise exception 'Somente proprietário retira solicitação.' using errcode='42501'; end if;
  if a.state is null or a.state not in ('pending','approved') then raise exception 'Solicitação não está pendente/aprovada.' using errcode='PT409'; end if;
  update sul_private.bonification_approvals set state='withdrawn',withdrawn_by=p.id,withdrawn_at=t,updated_at=t where company_id=p.company_id and order_id=p_order_id;
 else
  if not sul_private.bonification_willian(p) then raise exception 'Somente Willian aprova ou reprova.' using errcode='42501'; end if;
  if p_action='approve' then
   if p_hash is null or p_hash !~ '^[0-9a-f]{64}$' then raise exception 'Hash canônico inválido.'; end if;
   if a.state='approved' and a.fingerprint=fp and a.freight_type=p_freight_type and a.hash=p_hash then return sul_private.bonification_json(a); end if;
  end if;
  if a.state is distinct from 'pending' then raise exception 'Solicitação não está pendente.' using errcode='PT409'; end if;
  if a.fingerprint is distinct from fp then raise exception 'Revisão solicitada mudou.' using errcode='PT409'; end if;
  if p_action='approve' then
   if a.freight_type is distinct from p_freight_type then raise exception 'Frete difere da solicitação.' using errcode='PT409'; end if;
   update sul_private.bonification_approvals set state='approved',hash=p_hash,approved_by=p.id,approved_at=t,updated_at=t where company_id=p.company_id and order_id=p_order_id;
  else
   if nullif(btrim(p_reason),'') is null or length(p_reason)>2000 then raise exception 'Motivo obrigatório, até2000 caracteres.'; end if;
   update sul_private.bonification_approvals set state='rejected',reason=btrim(p_reason),rejected_by=p.id,rejected_at=t,updated_at=t where company_id=p.company_id and order_id=p_order_id;
  end if;
 end if;
 select * into a from sul_private.bonification_approvals where company_id=p.company_id and order_id=p_order_id;
 insert into sul_private.bonification_events(company_id,order_id,action,actor_id,occurred_at,approval)
 values(p.company_id,p_order_id,p_action,p.id,t,sul_private.bonification_json(a));
 update public.companies set revision=revision+1 where id=p.company_id;
 return sul_private.bonification_json(a);
end $$;

-- Serialização antes de tomar locks nas linhas: mesma ordem de save_workspace/action/write.
create function sul_private.bonification_statement_lock() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
begin perform 1 from public.companies where id='432299' for update; return null; end $$;
create trigger bonification_orders_lock before insert or update or delete on public.orders
 for each statement execute function sul_private.bonification_statement_lock();
create trigger bonification_items_lock before insert or update or delete on public.order_items
 for each statement execute function sul_private.bonification_statement_lock();
create function sul_private.bonification_guard() returns trigger
language plpgsql security definer set search_path=pg_catalog,public as $$
declare locked boolean;
begin
 if TG_TABLE_NAME='orders' then
  if TG_OP='INSERT' then return NEW; end if;
  select exists(select 1 from sul_private.bonification_approvals a where a.company_id=OLD.company_id and a.order_id=OLD.id and a.state in ('pending','approved')) into locked;
  if locked then
   if TG_OP='UPDATE' and NEW is not distinct from OLD then return NEW; end if;
   -- Apenas o protocolo servidor já existente pode acrescentar recibo/frete, sem mudar o comercial.
   if TG_OP='UPDATE' and current_setting('sul_private.submission_write',true)='on'
    and (to_jsonb(NEW)-'data')=(to_jsonb(OLD)-'data')
    and (NEW.data-'erpSubmission'-'freightType')=(OLD.data-'erpSubmission'-'freightType')
    and exists(select 1 from sul_private.bonification_approvals a where a.company_id=OLD.company_id and a.order_id=OLD.id
     and a.state='approved' and a.approved_by='8f2b9488-93ca-4735-9295-9894ff21b853'::uuid
     and a.hash=NEW.data#>>'{erpSubmission,hash}' and a.freight_type=NEW.data->>'freightType'
     and NEW.data#>>'{erpSubmission,approvedBy}'=a.approved_by::text)
   then return NEW; end if;
   raise exception 'Retire a solicitação antes de alterar a bonificação.' using errcode='PT409';
  end if;
  -- Aprovação antiga nunca autoriza um pedido recriado com o mesmo identificador.
  if TG_OP='DELETE' then delete from sul_private.bonification_approvals where company_id=OLD.company_id and order_id=OLD.id; end if;
 else
  if exists(select 1 from sul_private.bonification_approvals a where a.state in ('pending','approved')
   and ((TG_OP<>'INSERT' and a.company_id=OLD.company_id and a.order_id=OLD.order_id)
     or (TG_OP<>'DELETE' and a.company_id=NEW.company_id and a.order_id=NEW.order_id)))
  then raise exception 'Retire a solicitação antes de alterar itens.' using errcode='PT409'; end if;
 end if;
 if TG_OP='DELETE' then return OLD; end if; return NEW;
end $$;
create trigger bonification_orders_guard before insert or update or delete on public.orders for each row execute function sul_private.bonification_guard();
create trigger bonification_items_guard before insert or update or delete on public.order_items for each row execute function sul_private.bonification_guard();

-- Patches pontuais recusam deriva do contrato, preservando toda a lógica/CAS/recibo existente.

do $patch$
declare body text; before_text text; after_text text;
begin
 select pg_get_functiondef('public.erp_submission_read(text)'::regprocedure) into body;
 before_text:='if o is null or o->>''sellerId''<>p.id::text or not sul_private.erp_actor_allowed(p.id,o->''erp'') then raise exception ''Pedido fora do vínculo comercial do titular.'' using errcode=''42501''; end if;'; after_text:='if o is null or (o->>''sellerId'' is distinct from p.id::text and not
 (sul_private.bonification_willian(p) and o->>''type'' in (''Bonificação'',''Bonificação - Raslog'')))
 or not coalesce(sul_private.erp_actor_allowed(p.id,o->''erp''),false)
 then raise exception ''Pedido fora do vínculo comercial do titular.'' using errcode=''42501''; end if;';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: public.erp_submission_read(text)'; end if;
 body:=replace(body,before_text,after_text);
 execute body;
end $patch$;

do $patch$
declare body text; before_text text; after_text text;
begin
 select pg_get_functiondef('public.erp_submission_write(uuid,text,text,text,text,jsonb)'::regprocedure) into body;
 before_text:='if o is null or o->>''sellerId''<>p.id::text or not sul_private.erp_actor_allowed(p.id,o->''erp'') then raise exception ''Pedido fora do vínculo comercial do titular.'' using errcode=''42501''; end if;'; after_text:='if o is null or not coalesce(sul_private.erp_actor_allowed(p.id,o->''erp''),false)
 or (case when o->>''type'' in (''Bonificação'',''Bonificação - Raslog'') then not sul_private.bonification_willian(p)
 else o->>''sellerId'' is distinct from p.id::text end)
 then raise exception ''Pedido fora do vínculo comercial do titular.'' using errcode=''42501''; end if;';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: public.erp_submission_write(uuid,text,text,text,text,jsonb)'; end if;
 body:=replace(body,before_text,after_text);
 before_text:='if o#>>''{erp,mode}'' is distinct from ''online'' or o->>''type''<>''Venda'' or o->>''status''=''Cancelado'' or jsonb_array_length(o->''items'') not between 1 and 50 then raise exception ''Pedido online incompatível.''; end if;'; after_text:='if o#>>''{erp,mode}'' is distinct from ''online'' or coalesce(o->>''type'','''') not in (''Venda'',''Bonificação'',''Bonificação - Raslog'')
 or o#>''{erp,companyCode}'' is distinct from ''1''::jsonb
 or o#>''{erp,operationCode}'' is distinct from to_jsonb(case o->>''type'' when ''Venda'' then 1001 when ''Bonificação'' then 1051 when ''Bonificação - Raslog'' then 1017 end)
 or o->>''status''=''Cancelado'' or jsonb_array_length(o->''items'') not between 1 and 50 then raise exception ''Pedido online incompatível.''; end if;';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: public.erp_submission_write(uuid,text,text,text,text,jsonb)'; end if;
 body:=replace(body,before_text,after_text);
 before_text:='previous:=nullif(o->''receipt'',''null''::jsonb);'; after_text:='previous:=nullif(o->''receipt'',''null''::jsonb);
 -- Antes até mesmo do primeiro recibo: não basta ser dono/admin nem apresentar um hash sintático.
 if o->>''type'' in (''Bonificação'',''Bonificação - Raslog'') and not exists(
  select 1 from sul_private.bonification_approvals a where a.company_id=p.company_id and a.order_id=p_order_id
  and a.state=''approved'' and a.approved_by=''8f2b9488-93ca-4735-9295-9894ff21b853''::uuid
  and a.fingerprint=sul_private.submission_fingerprint(o) and a.fingerprint=p_fingerprint
  and a.freight_type=p_freight_type and a.hash=p_receipt->>''hash''
  and p_receipt->>''approvedBy''=a.approved_by::text)
 then raise exception ''Bonificação exige aprovação vigente de Willian.'' using errcode=''42501''; end if;';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: public.erp_submission_write(uuid,text,text,text,text,jsonb)'; end if;
 body:=replace(body,before_text,after_text);
 before_text:='if exists(select 1 from public.orders other where other.company_id=p.company_id and other.id<>p_order_id'; after_text:='if nullif(btrim(o->>''clientOrder''),'''') is not null and exists(select 1 from public.orders other where other.company_id=p.company_id and other.id<>p_order_id';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: public.erp_submission_write(uuid,text,text,text,text,jsonb)'; end if;
 body:=replace(body,before_text,after_text);
 execute body;
end $patch$;

do $patch$
declare body text; before_text text; after_text text;
begin
 select pg_get_functiondef('sul_private.online_erp_valid(jsonb,text)'::regprocedure) into body;
 before_text:='if e->''operationCode'' is distinct from ''1001''::jsonb'; after_text:='if not coalesce(e->''operationCode'' in (''1001''::jsonb,''1051''::jsonb,''1017''::jsonb),false)';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: sul_private.online_erp_valid(jsonb,text)'; end if;
 body:=replace(body,before_text,after_text);
 execute body;
end $patch$;

do $patch$
declare body text; before_text text; after_text text;
begin
 select pg_get_functiondef('sul_private.online_verified_valid(jsonb)'::regprocedure) into body;
 before_text:='or not sul_private.online_erp_valid(e,''order'') or o->>''customerId'' is distinct from e#>>''{customer,id}'''; after_text:='or not sul_private.online_erp_valid(e,''order'')
 or coalesce(o->>''type'','''') not in (''Venda'',''Bonificação'',''Bonificação - Raslog'')
 or e->''companyCode'' is distinct from ''1''::jsonb
 or e->''operationCode'' is distinct from to_jsonb(case o->>''type'' when ''Venda'' then 1001 when ''Bonificação'' then 1051 when ''Bonificação - Raslog'' then 1017 end)
 or o->>''customerId'' is distinct from e#>>''{customer,id}''';
 if length(body)-length(replace(body,before_text,''))<>length(before_text) then raise exception 'Contrato incompatível: sul_private.online_verified_valid(jsonb)'; end if;
 body:=replace(body,before_text,after_text);
 execute body;
end $patch$;


-- Snapshot completo: pedidos inalterados já são ignorados por save_workspace. A exceção
-- é source (metadado de transporte): não pode disparar replace de itens congelados.
-- Validar ANTES do preflight/prova impede trocar bonificação por venda/manual pelo editor.
do $patch$
declare body text; anchor text; replacement text;
begin
 select pg_get_functiondef('public.save_workspace(jsonb,bigint,uuid)'::regprocedure) into body;
 anchor:='perform sul_private.scope_write_guard(p_state,p);';
 replacement:=anchor||$text$
 if exists(select 1 from sul_private.bonification_approvals a
  join jsonb_array_elements(p_state->'orders') proposed on proposed->>'id'=a.order_id
  left join jsonb_array_elements(before_state->'orders') persisted on persisted->>'id'=a.order_id
  where a.company_id=p.company_id and a.state in ('pending','approved')
  and (proposed-'source') is distinct from (persisted-'source')) then
  raise exception 'Retire a solicitação antes de alterar a bonificação.' using errcode='PT409';
 end if;
$text$;
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then raise exception 'Contrato incompatível: save_workspace scope'; end if;
 body:=replace(body,anchor,replacement);
 -- Há vários loops com a mesma otimização. Restringir ao loop orders.
 anchor:=$anchor$ for rec in select value from jsonb_array_elements(p_state->'orders') loop
  select value into old from jsonb_array_elements(before_state->'orders') where value->>'id'=rec->>'id';
  if old=rec then continue; end if;$anchor$;
 replacement:=anchor||$text$
  if (rec-'source') is not distinct from (old-'source') and exists(
   select 1 from sul_private.bonification_approvals a where a.company_id=p.company_id
   and a.order_id=rec->>'id' and a.state in ('pending','approved')) then continue; end if;
$text$;
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then raise exception 'Contrato incompatível: save_workspace orders'; end if;
 execute replace(body,anchor,replacement);
end $patch$;
-- Defesa também no helper privado: nunca regrava itens de revisão congelada.
do $patch$
declare body text; anchor text; replacement text;
begin
 select pg_get_functiondef('sul_private.save_online_order(public.profiles,jsonb,jsonb,jsonb)'::regprocedure) into body;
 anchor:='owner:=coalesce(owner,p.id);';
 replacement:=$text$if exists(select 1 from sul_private.bonification_approvals a where a.company_id=p.company_id
  and a.order_id=o->>'id' and a.state in ('pending','approved')) then
  if (o-'source') is distinct from (old-'source') then
   raise exception 'Retire a solicitação antes de alterar a bonificação.' using errcode='PT409';
  end if;
  return;
 end if;
 $text$||anchor;
 if length(body)-length(replace(body,anchor,''))<>length(anchor) then raise exception 'Contrato incompatível: save_online_order'; end if;
 execute replace(body,anchor,replacement);
end $patch$;

-- Sem acesso direto às tabelas/helpers, inclusive service_role. O backend usa apenas a RPC de recibo.
revoke all on function sul_private.bonification_json(sul_private.bonification_approvals),
 sul_private.bonification_willian(public.profiles),sul_private.bonification_statement_lock(),sul_private.bonification_guard()
 from public,anon,authenticated,service_role;
revoke all on function public.bonification_state(text),public.bonification_queue(),
 public.bonification_action(text,text,text,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.bonification_state(text),public.bonification_queue(),
 public.bonification_action(text,text,text,text,text,text) to authenticated;
revoke all on function public.erp_submission_read(text),public.erp_submission_write(uuid,text,text,text,text,jsonb)
 from public,anon,authenticated,service_role;
grant execute on function public.erp_submission_read(text) to authenticated;
grant execute on function public.erp_submission_write(uuid,text,text,text,text,jsonb) to service_role;
commit;
