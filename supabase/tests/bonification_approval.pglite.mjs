// Ensaio local sem credenciais. Dependência PGlite fica fora do repositório.
// PGLITE_MODULE=/caminho/node_modules/@electric-sql/pglite/dist/index.js node este-arquivo.mjs
import { fileURLToPath } from "node:url";
const { PGlite } = await import(process.env.PGLITE_MODULE || "@electric-sql/pglite");
import fs from "node:fs";
const root = fileURLToPath(new URL("../", import.meta.url));
const db = new PGlite();
await db.exec(
  `create role anon;create role authenticated;create role service_role;create schema auth;create schema sul_private;create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz);create function auth.uid() returns uuid language sql as $$select (current_setting('request.jwt.claims',true)::jsonb->>'sub')::uuid$$;create function auth.jwt() returns jsonb language sql as $$select current_setting('request.jwt.claims',true)::jsonb$$;`,
);
const core = fs.readFileSync(root + "migrations/20261020132701_sul_core.sql", "utf8");
for (const m of core.matchAll(/create table public\.[\s\S]*?\n\);/g)) await db.exec(m[0]);
await db.exec(
  `alter table public.companies add tax_id text;alter table public.order_items add unit text,add erp jsonb not null default '{}',drop column total;alter table public.order_items alter qty type numeric(18,5),add total numeric(18,2) generated always as(round(qty*price,2)) stored;create table sul_private.erp_actor_bindings(actor_id uuid,company_id text,seller_code integer,company_codes smallint[],team_seller_codes integer[]);create table sul_private.erp_catalogs(company_id text,kind text,key text,data jsonb);`,
);
const commercial = fs.readFileSync(
  root + "migrations/20261022165600_sankhya_commercial_compatibility.sql",
  "utf8",
);
await db.exec(
  commercial.match(/create function sul_private.erp_installments_valid[\s\S]*?\$\$;/)[0],
);
for (const m of commercial.matchAll(/create table public\.[\s\S]*?\n\);/g)) await db.exec(m[0]);
const funcs = new Map();
for (const file of fs
  .readdirSync(root + "migrations")
  .filter((f) => f.endsWith(".sql") && f < "20261130")) {
  const sql = fs.readFileSync(root + "migrations/" + file, "utf8");
  for (const m of sql.matchAll(/create(?: or replace)? function\s+([\w.]+)\s*\([\s\S]*?\$\$\s*;/gi))
    if (!m[0].includes("quote_literal(body)")) funcs.set(m[1], m[0]);
}
let pending = [...funcs].filter(([n]) => !["sul_private.signup"].includes(n));
for (let round = 0; round < 8 && pending.length; round++) {
  const retry = [];
  for (const [name, sql] of pending)
    try {
      await db.exec(sql.replace(/create function/i, "create or replace function"));
    } catch (e) {
      retry.push([name, sql]);
      if (round === 7) console.log("Helper omitido (não chamado):", name, e.message);
    }
  pending = retry;
}
// Aplicar patches reais pós-definições para o contrato atual, sem preflight histórico/dados reais.
for (const file of [
  "20261103210000_manager_own_orders.sql",
  "20261125120000_sulbr_online_order_shape.sql",
  "20261127120000_admin_customer_seller.sql",
]) {
  const sql = fs.readFileSync(root + "migrations/" + file, "utf8");
  for (const m of sql.matchAll(/do \$\$[\s\S]*?end \$\$;/g)) await db.exec(m[0]);
}
await db.exec(
  `alter table public.orders drop constraint orders_company_id_customer_id_fkey;alter table public.order_items drop constraint order_items_company_id_product_id_fkey;create trigger orders_submission_guard before insert or update or delete on public.orders for each row execute function sul_private.submission_guard();create trigger items_submission_guard before insert or update or delete on public.order_items for each row execute function sul_private.submission_guard();insert into public.companies values('432299','SulBR',10,null);insert into auth.users(id) values('8f2b9488-93ca-4735-9295-9894ff21b853'),('11111111-1111-4111-8111-111111111111'),('22222222-2222-4222-8222-222222222222');insert into public.profiles(id,name,role,active) values('8f2b9488-93ca-4735-9295-9894ff21b853','Willian','administrador',true),('11111111-1111-4111-8111-111111111111','Outro admin','administrador',true),('22222222-2222-4222-8222-222222222222','Vendedor','vendedor',true);grant execute on function public.save_workspace(jsonb,bigint,uuid) to authenticated;`,
);
try {
  const migration = fs.readFileSync(
    root + "migrations/20261130173000_bonification_approval.sql",
    "utf8",
  );
  await db.exec("grant update on public.orders to authenticated");
  let refused = false;
  try {
    await db.exec(migration);
  } catch (e) {
    refused = e.message.includes("Contrato inseguro");
    await db.exec("rollback");
  }
  if (!refused) throw Error("Preflight deveria recusar DML direto");
  const residue = await db.query(
    "select to_regclass('sul_private.bonification_approvals') as relation",
  );
  if (residue.rows[0].relation !== null) throw Error("Migração falha deixou resíduo");
  await db.exec("revoke update on public.orders from authenticated");
  console.log("PREFLIGHT DML/ATOMICIDADE: APROVADO");
  await db.exec(migration);
  await db.exec(
    fs.readFileSync(root + "migrations/20261130190000_bonification_payment.sql", "utf8"),
  );
  console.log("ESQUEMA LOCAL: APROVADO");
  await db.exec(fs.readFileSync(root + "tests/bonification_approval.sql", "utf8"));
  console.log(
    "ENSAIO LOCAL: 32 CENÁRIOS ORIGINAIS + 12 REGRESSÕES SAVE_WORKSPACE + GUC/PRIVILÉGIOS/ROLLBACK: APROVADOS",
  );
} catch (e) {
  console.error("FALHA:", e.message, e.where, e.detail);
  process.exitCode = 1;
}
await db.close();
