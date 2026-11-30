-- Ensaio separado da implantação. Executar apenas em base local/isolada.
begin;
-- Ensaio autocontido: apenas contas Auth já existentes, nenhuma sequência/ERP.
do $qa$
declare w uuid:='8f2b9488-93ca-4735-9295-9894ff21b853'; a uuid; z uuid;
 oid text:='qa-bon-'||gen_random_uuid()::text; oid2 text:='qa-bon-'||gen_random_uuid()::text;
 e jsonb; ie jsonb; o jsonb; fp text; r jsonb; x jsonb; q jsonb;
 rev bigint; seq bigint; called boolean; refused boolean; events bigint; checks integer:=0; f text; role_name text; v jsonb; mapped_type text; top integer; b jsonb; state_copy jsonb; approval_copy jsonb; request_id uuid; saved_rev bigint; extra_checks integer:=0;
begin
 perform 1 from public.companies where id='432299' for update;
 select revision into rev from public.companies where id='432299';
 select last_value,is_called into seq,called from public.orders_number_seq;
 select p.id into a from public.profiles p join auth.users u on u.id=p.id
 where p.company_id='432299' and p.active and p.role='administrador' and p.id<>w order by p.id limit 1;
 select p.id into z from public.profiles p join auth.users u on u.id=p.id
 where p.company_id='432299' and p.active and p.id not in (a,w) order by p.id limit 1;
 if a is null or z is null then raise exception 'QA exige outro administrador ativo e terceiro perfil Auth existente.'; end if;
 foreach role_name in array array['anon','authenticated','service_role'] loop
  assert not has_table_privilege(role_name,'sul_private.bonification_approvals','INSERT,UPDATE,DELETE,SELECT'),'aprovação privada';
  assert not has_table_privilege(role_name,'sul_private.bonification_events','INSERT,UPDATE,DELETE,SELECT'),'auditoria privada';
 end loop;
 foreach f in array array['public.bonification_action(text,text,text,text,text,text)','public.bonification_queue()','public.bonification_state(text)'] loop
  assert has_function_privilege('authenticated',f,'EXECUTE'),'RPC autenticada';
  assert not has_function_privilege('anon',f,'EXECUTE'),'RPC sem anon';
  assert not has_function_privilege('service_role',f,'EXECUTE'),'RPC sem service';
 end loop;
 assert not has_function_privilege('authenticated','public.erp_submission_write(uuid,text,text,text,text,jsonb)','EXECUTE'),'recibo servidor';
 assert has_function_privilege('service_role','public.erp_submission_write(uuid,text,text,text,text,jsonb)','EXECUTE'),'recibo backend';
 assert not has_function_privilege('authenticated','sul_private.bonification_guard()','EXECUTE'),'helper privado';
 -- Executa com a role real: GUC configurável não concede DML nas tabelas.
 execute 'set local role authenticated';
 perform set_config('sul_private.submission_write','on',true);
 refused:=false;
 begin update public.orders set status='Cancelado' where false;
 exception when insufficient_privilege then refused:=true; end;
 assert refused,'GUC não concede UPDATE a authenticated';
 refused:=false;
 begin delete from public.order_items where false;
 exception when insufficient_privilege then refused:=true; end;
 assert refused,'GUC não concede DELETE a authenticated';
 perform set_config('sul_private.submission_write','',true);
 execute 'reset role';

 begin
  if exists(select 1 from public.orders where company_id='432299' and number in (-810000001030,-810000001031,-810000001032)) then raise exception 'Numeração QA ocupada.'; end if;
  e:='{"source":"sankhya","mode":"online","companyCode":1,"provider":"native-context-api","tableCode":null,"tableVersion":null,"readAt":"2026-11-30T17:00:00Z","operationCode":1051,"operationVersion":"QA","sellerCode":990000010,"sellerName":"QA","customer":{"id":"sankhya:customer:990000091","partnerCode":990000091,"name":"QA","fantasy":null},"creditBlocked":false,"date":"2026-11-30","payment":{"code":6,"label":"QA","version":"QA","isCredit":false,"installments":[{"sequence":1,"days":0,"percentage":100}],"rules":{"hasFormula":false}}}';
  ie:='{"source":"sankhya","mode":"online","companyCode":1,"provider":"native-context-api","tableCode":null,"tableVersion":null,"readAt":"2026-11-30T17:00:00Z","product":{"id":"sankhya:product:990000092","productCode":990000092,"name":"QA"},"quantityDecimals":5,"multiple":null,"localCode":0,"control":""}';
  -- Validação completa dos snapshots e do vínculo exato tipo/TOP, inclusive desvios.
  foreach mapped_type in array array['Venda','Bonificação','Bonificação - Raslog'] loop
   top:=case mapped_type when 'Venda' then 1001 when 'Bonificação' then 1051 else 1017 end;
   e:=jsonb_set(e||jsonb_build_object('operationCode',top),'{payment,code}',to_jsonb(case when top=1001 then 93 else 6 end));
   v:=jsonb_build_object('id',oid,'requested',jsonb_build_object('id',oid,'type',mapped_type,
    'customerId','sankhya:customer:990000091','date','2026-11-30','payment','QA','erp',e,
    'items',jsonb_build_array(jsonb_build_object('productId','sankhya:product:990000092','qty',1,'price',10,'unit','UN'))),
    'erp',e,'items',jsonb_build_array(jsonb_build_object('productId','sankhya:product:990000092','qty',1,'price',10,'unit','UN','erp',ie)));
   assert sul_private.online_verified_valid(v),'tipo/TOP/condição válido';
   if top<>1001 then
    assert not sul_private.online_erp_valid(jsonb_set(e,'{payment,code}','93'),'order'),'bonificação recusa condição93';
   end if;
   assert not sul_private.online_verified_valid(jsonb_set(v,'{erp,operationCode}',to_jsonb(case when top=1001 then 1051 else 1001 end))),'tipo/TOP adulterado';
   assert not sul_private.online_verified_valid(jsonb_set(v,'{erp,companyCode}','4')),'filial4 recusada';
  end loop;
  e:=e||'{"operationCode":1051}'::jsonb;
  assert not sul_private.online_erp_valid(e||'{"operationCode":1010}'::jsonb,'order'),'TOP não mapeada';
  -- Numeração explícita, jamais nextval. IDs de fixtures são únicos e revertidos.
  insert into public.orders(company_id,id,number,customer_id,seller_id,type,status,date,delivery,agenda,total,data) overriding system value values
   ('432299',oid,-810000001030,'sankhya:customer:990000091',a,'Bonificação','Orçamento','2026-11-30','2026-12-01','1 - IMEDIATO',10,jsonb_build_object('erp',e,'payment','QA','clientOrder','')),
   ('432299',oid2,-810000001031,'sankhya:customer:990000091',a,'Venda','Orçamento','2026-11-30','2026-12-01','1 - IMEDIATO',10,jsonb_build_object('erp',e||'{"operationCode":1001}'::jsonb,'payment','QA','clientOrder',''));
  insert into public.order_items(company_id,order_id,product_id,qty,price,unit,erp) values
   ('432299',oid,'sankhya:product:990000092',1,10,'UN',ie),('432299',oid2,'sankhya:product:990000092',1,10,'UN',ie);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
  fp:=public.erp_submission_read(oid)->>'fingerprint';
  assert public.bonification_state(oid) is null,'sem aprovação inicial'; checks:=checks+1;
  r:=jsonb_build_object('id',gen_random_uuid(),'hash',repeat('a',64),'approvedBy',w,'approvedAt',clock_timestamp(),'phase','inclusao_incerta','nunota',null,'status',null,'checkedAt',null,'errorCode',null);
  refused:=false;begin perform public.erp_submission_write(w,oid,fp,'C',null,r);exception when insufficient_privilege then refused:=true;end; assert refused,'sem aprovação não envia';checks:=checks+1;
  refused:=false;begin perform public.bonification_action(oid,'request',repeat('0',64),'C');exception when sqlstate 'PT409' then refused:=true;end;assert refused,'FP exato';checks:=checks+1;
  refused:=false;begin perform public.bonification_action(oid,'request',fp,null);exception when others then refused:=true;end;assert refused,'frete obrigatório';checks:=checks+1;
  x:=public.bonification_action(oid,'request',fp,'C');assert x->>'state'='pending','solicitado';checks:=checks+1;
  select count(*) into events from sul_private.bonification_events where order_id=oid;
  x:=public.bonification_action(oid,'request',fp,'C');
  assert (select count(*)=events from sul_private.bonification_events where order_id=oid),'request idempotente';checks:=checks+1;
  refused:=false;begin update public.orders set status='Concluído' where id=oid and company_id='432299';exception when sqlstate 'PT409' then refused:=true;end;assert refused,'cabeçalho congelado';checks:=checks+1;
  refused:=false;begin delete from public.orders where id=oid and company_id='432299';exception when sqlstate 'PT409' then refused:=true;end;assert refused,'exclusão congelada';checks:=checks+1;
  refused:=false;begin update public.order_items set qty=2 where order_id=oid and company_id='432299';exception when sqlstate 'PT409' then refused:=true;end;assert refused,'itens congelados';checks:=checks+1;
  update public.orders set status='Concluído' where id=oid2 and company_id='432299';checks:=checks+1;
  -- Regressões reais de save_workspace (não apenas DML direto). Pedido pendente
  -- permanece no snapshot completo ao salvar venda, cliente e outro registro.
  insert into public.workspace_records(company_id,kind,id,data) values
   ('432299','collections/pedidos/tipos',oid||'-tipo','{"name":"Bonificação"}'),
   ('432299','collections/pedidos/tipos',oid||'-venda','{"name":"Venda"}');
  insert into public.customers(company_id,id,seller_id,name,fantasy,data) values
   ('432299',oid||'-cliente',a,'QA cliente','QA','{}');
  approval_copy:=public.bonification_state(oid);
  b:=public.get_workspace();
  state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid2 then row_order||'{"notes":"QA venda"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  x:=public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());
  assert (select data->>'notes'='QA venda' from public.orders where company_id='432299' and id=oid2),'save venda enquanto pending';
  assert public.bonification_state(oid)=approval_copy,'save venda preserva pending';extra_checks:=extra_checks+1;
  b:=public.get_workspace();state_copy:=jsonb_set(b->'state','{customers}',(select jsonb_agg(case when row_order->>'id'=oid||'-cliente' then row_order||'{"fantasy":"QA alterado"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,customers}') row_order));
  x:=public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());
  assert (select fantasy='QA alterado' from public.customers where company_id='432299' and id=oid||'-cliente'),'save cliente enquanto pending';
  assert public.bonification_state(oid)=approval_copy,'cliente preserva pending';extra_checks:=extra_checks+1;
  b:=public.get_workspace();state_copy:=jsonb_set(b->'state','{tasks}',(b#>'{state,tasks}')||jsonb_build_array(jsonb_build_object('id',oid||'-task','date','2026-11-30','name','QA tarefa','sellerId',a)));
  x:=public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());
  assert exists(select 1 from public.workspace_records where company_id='432299' and kind='tasks' and id=oid||'-task'),'save outro registro enquanto pending';extra_checks:=extra_checks+1;
  b:=public.get_workspace();state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid then row_order||'{"source":"metadado-de-transporte"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  x:=public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());
  assert public.bonification_state(oid)=approval_copy,'refresh source preserva pending';
  assert public.erp_submission_read(oid)->>'fingerprint'=fp,'refresh preserva fingerprint';extra_checks:=extra_checks+1;
  b:=public.get_workspace();state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid then row_order||'{"notes":"adulterado"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  refused:=false;begin perform public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());exception when sqlstate 'PT409' then refused:=true;end;
  assert refused,'editor não altera bonificação pending';assert public.bonification_state(oid)=approval_copy,'edição recusada preserva pending';extra_checks:=extra_checks+1;
  state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid then row_order||'{"type":"Venda"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  refused:=false;begin perform public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());exception when sqlstate 'PT409' then refused:=true;end;
  assert refused,'editor não troca bonificação pending por venda';extra_checks:=extra_checks+1;
  -- GUC pode ser definido por authenticated: não é autorização nem deve abrir save.
  perform set_config('sul_private.submission_write','on',true);
  refused:=false;begin perform public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());exception when sqlstate 'PT409' then refused:=true;end;
  perform set_config('sul_private.submission_write','',true);
  assert refused,'GUC não libera edição via RPC';extra_checks:=extra_checks+1;

  refused:=false;begin perform public.bonification_action(oid,'approve',fp,'C',repeat('a',64));exception when insufficient_privilege then refused:=true;end;assert refused,'outro admin não aprova';checks:=checks+1;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',z,'role','authenticated')::text,true);
  refused:=false;begin perform public.bonification_action(oid,'withdraw');exception when insufficient_privilege then refused:=true;end;assert refused,'terceiro não retira';checks:=checks+1;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',w,'role','authenticated')::text,true);
  assert public.erp_submission_read(oid)->>'fingerprint'=fp,'Willian lê pedido alheio';checks:=checks+1;
  refused:=false;begin perform public.erp_submission_read(oid2);exception when insufficient_privilege then refused:=true;end;assert refused,'Willian não lê venda alheia para envio';checks:=checks+1;
  assert exists(select 1 from jsonb_array_elements(public.bonification_queue()) y where y->>'orderId'=oid),'fila';checks:=checks+1;
  refused:=false;begin perform public.bonification_action(oid,'reject');exception when others then refused:=true;end;assert refused,'motivo obrigatório';checks:=checks+1;
  x:=public.bonification_action(oid,'reject',null,null,null,'Ajustar');assert x->>'state'='rejected','reprovado';checks:=checks+1;
  refused:=false;begin perform public.erp_submission_write(w,oid,fp,'C',null,r);exception when insufficient_privilege then refused:=true;end;assert refused,'reprovado não envia';checks:=checks+1;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
  update public.order_items set qty=2 where order_id=oid and company_id='432299';
  update public.orders set total=20 where id=oid and company_id='432299';
  refused:=false;begin perform public.bonification_action(oid,'request',fp,'C');exception when sqlstate 'PT409' then refused:=true;end;assert refused,'edição invalida revisão';checks:=checks+1;
  fp:=public.erp_submission_read(oid)->>'fingerprint';
  perform public.bonification_action(oid,'request',fp,'F');
  perform set_config('request.jwt.claims',jsonb_build_object('sub',w,'role','authenticated')::text,true);
  refused:=false;begin perform public.bonification_action(oid,'approve',fp,'C',repeat('a',64));exception when sqlstate 'PT409' then refused:=true;end;assert refused,'aprova frete exato';checks:=checks+1;
  x:=public.bonification_action(oid,'approve',fp,'F',repeat('a',64));assert x->>'state'='approved','aprovado';checks:=checks+1;
  -- Mesmas regressões após aprovação: refresh não apaga hash, aprovador ou revisão.
  approval_copy:=public.bonification_state(oid);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
  b:=public.get_workspace();state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid then row_order||'{"source":"refresh"}'::jsonb when row_order->>'id'=oid2 then row_order||'{"notes":"QA venda approved"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  request_id:=gen_random_uuid();saved_rev:=(b->>'revision')::bigint;
  x:=public.save_workspace(state_copy,saved_rev,request_id);
  assert public.bonification_state(oid)=approval_copy,'refresh/save venda preserva approved';
  assert public.erp_submission_read(oid)->>'fingerprint'=fp,'approved fingerprint preservado';extra_checks:=extra_checks+1;
  x:=public.save_workspace(state_copy,saved_rev,request_id);
  assert (x->>'revision')::bigint=saved_rev+1,'save replay idempotente';extra_checks:=extra_checks+1;
  refused:=false;begin perform public.save_workspace(state_copy,saved_rev,gen_random_uuid());exception when sqlstate 'PT409' then refused:=true;end;
  assert refused,'save revisão obsoleta recusada';extra_checks:=extra_checks+1;
  b:=public.get_workspace();state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid then row_order||'{"type":"Venda"}'::jsonb else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  refused:=false;begin perform public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());exception when sqlstate 'PT409' then refused:=true;end;
  assert refused,'editor não troca approved por venda';extra_checks:=extra_checks+1;
  -- Snapshot ERP comercial refrescado não pode ser silenciosamente aprovado de novo.
  state_copy:=jsonb_set(b->'state','{orders}',(select jsonb_agg(case when row_order->>'id'=oid then jsonb_set(row_order,'{erp,readAt}','"2026-11-30T18:00:00Z"') else row_order end) from jsonb_array_elements(b#>'{state,orders}') row_order));
  refused:=false;begin perform public.save_workspace(state_copy,(b->>'revision')::bigint,gen_random_uuid());exception when sqlstate 'PT409' then refused:=true;end;
  assert refused,'refresh ERP não substitui revisão aprovada';assert public.bonification_state(oid)=approval_copy,'refresh recusado conserva aprovação';extra_checks:=extra_checks+1;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',w,'role','authenticated')::text,true);
  select count(*) into events from sul_private.bonification_events where order_id=oid;
  x:=public.bonification_action(oid,'approve',fp,'F',repeat('a',64));assert (select count(*)=events from sul_private.bonification_events where order_id=oid),'approve idempotente';checks:=checks+1;
  refused:=false;begin perform public.erp_submission_write(a,oid,fp,'F',null,r||jsonb_build_object('approvedBy',a));exception when insufficient_privilege then refused:=true;end;assert refused,'dono não substitui Willian';checks:=checks+1;
  refused:=false;begin perform public.erp_submission_write(w,oid,fp,'F',null,r||jsonb_build_object('hash',repeat('b',64)));exception when insufficient_privilege then refused:=true;end;assert refused,'hash exato';checks:=checks+1;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
  begin
   x:=public.erp_submission_write(w,oid,fp,'F',null,r);assert x->>'acquired'='true','TOP1051 aprovado envia';
   raise exception 'Reverter somente ensaio do recibo1051.' using errcode='QB031';
  exception when sqlstate 'QB031' then null; end;
  x:=public.bonification_action(oid,'withdraw');assert x->>'state'='withdrawn','retirado aprovado';checks:=checks+1;
  refused:=false;begin perform public.erp_submission_write(w,oid,fp,'F',null,r);exception when insufficient_privilege then refused:=true;end;assert refused,'retirado não envia';checks:=checks+1;
  -- Tipo Raslog, nova revisão, sem reaproveitar aprovação antiga.
  update public.orders set type='Bonificação - Raslog',data=jsonb_set(data,'{erp,operationCode}','1017') where company_id='432299' and id=oid;
  fp:=public.erp_submission_read(oid)->>'fingerprint';perform public.bonification_action(oid,'request',fp,'F');
  perform set_config('request.jwt.claims',jsonb_build_object('sub',w,'role','authenticated')::text,true);
  perform public.bonification_action(oid,'approve',fp,'F',repeat('a',64));
  x:=public.erp_submission_write(w,oid,fp,'F',null,r);assert x->>'acquired'='true','Raslog aprovado envia';checks:=checks+1;
  x:=public.erp_submission_write(w,oid,fp,'F',null,r);assert x->>'acquired'='false','CAS evita duplo envio';checks:=checks+1;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',a,'role','authenticated')::text,true);
  refused:=false;begin perform public.bonification_action(oid,'withdraw');exception when sqlstate 'PT409' then refused:=true;end;assert refused,'recibo impede retirada';checks:=checks+1;
  x:=public.erp_submission_write(a,oid2,sul_private.submission_fingerprint(sul_private.submission_order('432299',oid2)),'C',null,r||jsonb_build_object('id',gen_random_uuid(),'approvedBy',a));
  assert x->>'acquired'='true','venda livre e dois números externos vazios não colidem';checks:=checks+1;
  -- Willian também submete o próprio pedido à aprovação: nenhuma isenção por autoria.
  begin
   insert into public.orders(company_id,id,number,customer_id,seller_id,type,status,date,delivery,agenda,total,data) overriding system value
   values('432299',oid||'-self',-810000001032,'sankhya:customer:990000091',w,'Bonificação','Orçamento','2026-11-30','2026-12-01','1 - IMEDIATO',10,jsonb_build_object('erp',e,'payment','QA','clientOrder',''));
   insert into public.order_items(company_id,order_id,product_id,qty,price,unit,erp)
   values('432299',oid||'-self','sankhya:product:990000092',1,10,'UN',ie);
   perform set_config('request.jwt.claims',jsonb_build_object('sub',w,'role','authenticated')::text,true);
   o:=public.erp_submission_read(oid||'-self');
   refused:=false;begin perform public.erp_submission_write(w,oid||'-self',o->>'fingerprint','C',null,r);exception when insufficient_privilege then refused:=true;end;assert refused,'Willian sem autoisenção';
   perform public.bonification_action(oid||'-self','request',o->>'fingerprint','C');
   perform public.bonification_action(oid||'-self','approve',o->>'fingerprint','C',repeat('a',64));
   x:=public.erp_submission_write(w,oid||'-self',o->>'fingerprint','C',null,r);assert x->>'acquired'='true','Willian aprova próprio pedido explicitamente';
   raise exception 'Reverter ensaio do pedido próprio.' using errcode='QB032';
  exception when sqlstate 'QB032' then null; end;
  -- Finalização conserva CAS e NUNOTA.
  r:=r||jsonb_build_object('phase','incluido','nunota',990001);
  x:=public.erp_submission_write(w,oid,fp,'F','inclusao_incerta',r);assert x->>'acquired'='true','incluído';checks:=checks+1;
  r:=r||jsonb_build_object('phase','confirmado','status','L','checkedAt',clock_timestamp());
  x:=public.erp_submission_write(w,oid,fp,'F','incluido',r);assert x->>'acquired'='true','confirmado';checks:=checks+1;
  assert (select last_value=seq and is_called=called from public.orders_number_seq),'sequência não consumida';
  raise exception 'Reversão exclusiva das fixtures QA.' using errcode='QB030';
 exception when sqlstate 'QB030' then null;
 end;
 assert checks=32,'cobertura QA original';
 assert extra_checks=12,'regressões save_workspace';
 assert not exists(select 1 from public.orders where company_id='432299' and id in (oid,oid2)),'pedidos revertidos';
 assert not exists(select 1 from sul_private.bonification_events where order_id in (oid,oid2)),'eventos revertidos';
 assert not exists(select 1 from sul_private.bonification_approvals where order_id in (oid,oid2)),'aprovações revertidas';
 assert not exists(select 1 from public.customers where id=oid||'-cliente'),'cliente revertido';
 assert not exists(select 1 from public.workspace_records where id in (oid||'-task',oid||'-tipo',oid||'-venda')),'registros revertidos';
 assert (select revision=rev from public.companies where id='432299'),'revisão revertida';
 assert (select last_value=seq and is_called=called from public.orders_number_seq),'sequência preservada';
 raise notice 'Bonificação: % cenários originais + % regressões save_workspace, privilégios e reversão aprovados; sem ERP.',checks,extra_checks;
end $qa$;
rollback;
