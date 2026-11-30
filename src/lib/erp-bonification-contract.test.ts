import { describe, expect, it } from "vitest";
import {
  canonicalHash,
  inclusionPayload,
  makeCanonical,
  type Row,
} from "./erp-submission-contract";
import { submissionFixture, fixtureActorId } from "../test/submission-fixture";

function fixture(type: string, operationCode: number): Row {
  const order = submissionFixture();
  order["type"] = type;
  (order["erp"] as Row)["operationCode"] = operationCode;
  if (type.startsWith("Bonificação")) ((order["erp"] as Row)["payment"] as Row)["code"] = 6;
  return order;
}
const customer = { cnpj: "00000000000000", uf: "PR" };
describe("Contrato comercial de bonificação com valor ERP preservado", () => {
  it.each([
    ["Venda", 1001, "venda"],
    ["Bonificação", 1051, "bonificacao"],
    ["Bonificação - Raslog", 1017, "bonificacao"],
  ] as const)("%s deriva TOP%s e tipo canônico %s", async (type, top, canonicalType) => {
    const canonical = makeCanonical(fixture(type, top), customer, "C");
    const order = canonical.pedidos_fiscais[0];
    expect(order).toMatchObject({
      tipo: canonicalType,
      codigo_top: top,
      codigo_empresa: 1,
      codigo_condicao: type === "Venda" ? 29 : 6,
      codigo_natureza: 10100000,
      tipo_agenda: "1",
      total: 11.75,
    });
    expect(order.itens[0]).toMatchObject({
      valor_unitario: 11.75,
      valor_total: 11.75,
      quantidade: 1,
    });
    canonical.estado = "aprovado";
    Object.assign(canonical.aprovacao, {
      status: "aprovado",
      aprovado_por: fixtureActorId,
      aprovado_em: "2026-11-30T17:00:00Z",
      hash_conteudo: await canonicalHash(canonical),
    });
    const payload = await inclusionPayload(canonical);
    expect(payload.nota.cabecalho["CODTIPOPER"]).toEqual({ $: String(top) });
    expect(payload.nota.itens.item[0]?.["VLRUNIT"]).toEqual({ $: "11.75" });
  });
  it.each([
    ["Bonificação", 1001],
    ["Bonificação", 1017],
    ["Bonificação - Raslog", 1051],
    ["Venda", 1051],
    ["Venda - Raslog", 1017],
  ] as const)("recusa combinação não aprovada %s/TOP%s", (type, top) =>
    expect(() => makeCanonical(fixture(type, top), customer, "C")).toThrow("contrato comercial"),
  );
  it.each(["Bonificação", "Bonificação - Raslog"])(
    "não zera nem aceita preço zerado em %s",
    (type) => {
      const order = fixture(type, type === "Bonificação" ? 1051 : 1017);
      (order["items"] as Row[])[0]!["price"] = "0";
      expect(() => makeCanonical(order, customer, "C")).toThrow("Quantidade, preço ou total");
    },
  );
  it("não aceita TOP adulterada mesmo com hash recalculado", async () => {
    const canonical = makeCanonical(fixture("Bonificação", 1051), customer, "C");
    canonical.pedidos_fiscais[0].codigo_top = 1001;
    canonical.estado = "aprovado";
    Object.assign(canonical.aprovacao, {
      status: "aprovado",
      aprovado_por: fixtureActorId,
      aprovado_em: "2026-11-30T17:00:00Z",
      hash_conteudo: await canonicalHash(canonical),
    });
    await expect(inclusionPayload(canonical)).rejects.toThrow("Operação do pedido");
  });
  it.each([
    ["Bonificação", 1051],
    ["Bonificação - Raslog", 1017],
  ] as const)("recusa filial4 em %s", (type, top) => {
    const order = fixture(type, top);
    (order["erp"] as Row)["companyCode"] = 4;
    expect(() => makeCanonical(order, customer, "C")).toThrow("contrato comercial");
  });
});

it.each([
  ["Bonificação", 1051],
  ["Bonificação - Raslog", 1017],
] as const)("%s recusa condição do cliente em vez de6", (type, top) => {
  const o = fixture(type, top);
  ((o["erp"] as Row)["payment"] as Row)["code"] = 93;
  expect(() => makeCanonical(o, customer, "C")).toThrow("condição 6");
});
