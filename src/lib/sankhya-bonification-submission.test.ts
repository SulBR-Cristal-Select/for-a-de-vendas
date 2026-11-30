import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  bonificationAction,
  bonificationOrder,
  bonificationQueue,
  bonificationState,
  reviewSubmission,
  submitOrder,
  type SubmissionDeps,
} from "../../supabase/functions/sankhya-online/submission";
import {
  canonicalHash,
  makeCanonical,
  type Row,
  type SubmissionReceipt,
} from "./erp-submission-contract";
import {
  fixtureActorId as owner,
  fixtureOrderId as orderId,
  fixtureRequestId as requestId,
  fixtureFingerprint as fingerprint,
  submissionFixture,
} from "../test/submission-fixture";
const willian = "8f2b9488-93ca-4735-9295-9894ff21b853";
const mocks = vi.hoisted(() => ({ price: vi.fn(), record: vi.fn() }));
vi.mock("../../supabase/functions/sankhya-online/price-context", () => ({
  readPrice: mocks.price,
}));
vi.mock("../../supabase/functions/sankhya-online/read-model", () => ({ readRecord: mocks.record }));
function rig(type = "Bonificação") {
  const order = submissionFixture();
  order["type"] = type;
  const top = type === "Bonificação - Raslog" ? 1017 : 1051;
  (order["erp"] as Row)["operationCode"] = top;
  ((order["erp"] as Row)["payment"] as Row)["code"] = 6;
  let approval: Row | null = {
    orderId,
    state: "pending",
    fingerprint,
    freightType: "C",
    hash: null,
    reason: null,
  };
  let receipt: SubmissionReceipt | null = null;
  const events: string[] = [];
  const rpc = vi.fn(async (name: string, args: Row) => {
    if (name === "erp_submission_read")
      return {
        data: { order: { ...order, receipt, freightType: receipt ? "C" : null }, fingerprint },
        error: null,
      };
    if (name === "bonification_state") return { data: approval && { ...approval }, error: null };
    if (name === "bonification_queue")
      return {
        data: [
          {
            ...approval,
            type,
            number: 1,
            total: 11.75,
            sellerName: "Titular",
            customerName: "Cliente",
          },
        ],
        error: null,
      };
    if (name === "bonification_action") {
      if (args["p_action"] === "approve") {
        if (
          approval?.["state"] !== "pending" &&
          !(approval?.["state"] === "approved" && approval["hash"] === args["p_hash"])
        )
          return { data: null, error: { code: "PT409" } };
        events.push("aprovação");
        approval = {
          ...approval,
          state: "approved",
          hash: args["p_hash"],
          approvedBy: willian,
          approvedAt: "2026-11-30T17:00:00Z",
        };
      } else if (args["p_action"] === "request")
        approval = {
          ...approval,
          orderId,
          fingerprint: args["p_fingerprint"],
          freightType: args["p_freight_type"],
          state: "pending",
        };
      else if (args["p_action"] === "reject")
        approval = { ...approval, state: "rejected", reason: args["p_reason"] };
      else approval = { ...approval, state: "withdrawn" };
      return { data: approval && { ...approval }, error: null };
    }
    throw new Error("RPC inesperada");
  });
  const select = vi.fn(async (sql: string): Promise<Row[]> => {
    if (sql.includes("FROM TGFPAR"))
      return [
        {
          CODPARC: 141,
          CODVEND: 12,
          CLIENTE: "S",
          ATIVO: "S",
          AD_STATUS_PEDIDO: "1",
          SUGTIPNEGSAID: 93,
          CONDICAO_VALIDADA: 6,
          CODNAT: 10100000,
          ATIVA: "S",
          ANALITICA: "S",
        },
      ];
    events.push("cabeçalhos");
    return [];
  });
  const write = vi.fn(async (args: Row) => {
    events.push("recibo");
    if (receipt && args["p_expected_phase"] === null) return { acquired: false, receipt };
    receipt = structuredClone(args["p_receipt"] as SubmissionReceipt);
    return { acquired: true, receipt };
  });
  const includeOrder = vi.fn(async () => {
    events.push("inclusão");
    return 101;
  });
  const deps: SubmissionDeps = {
    actor: { id: willian, company_id: "432299", role: "administrador", active: true },
    rpc,
    write,
    gateway: { select, contextPrices: vi.fn(), includeOrder, confirmOrder: vi.fn() },
  };
  mocks.price.mockResolvedValue({
    customer: { cnpj: "00000000000000", state: "PR" },
    companyCode: 1,
    operationCode: top,
    operationVersion: "2026-01-01T00:00:00",
    payment: { ...((order["erp"] as Row)["payment"] as Row) },
    price: { amount: 11.75, localCode: 108, control: " " },
  });
  mocks.record.mockResolvedValue({ record: { cnpj: "00000000000000", state: "PR" } });
  return {
    deps,
    order,
    rpc,
    select,
    write,
    includeOrder,
    events,
    approval: () => approval,
    setApproval: (a: Row | null) => {
      approval = a;
    },
    receipt: () => receipt,
  };
}
async function query(r: ReturnType<typeof rig>) {
  return {
    orderId,
    freightType: "C",
    fingerprint,
    requestId,
    approved: true,
    hash: await canonicalHash(makeCanonical(r.order, { cnpj: "00000000000000", uf: "PR" }, "C")),
  };
}
beforeEach(() => vi.clearAllMocks());
describe("aprovação servidor da bonificação", () => {
  it.each(["vendedor", "gestor", "administrador"])("proprietário %s nunca envia", async (role) => {
    const r = rig();
    r.deps.actor = {
      ...r.deps.actor,
      id: owner,
      role,
      binding: { userId: owner, sellerId: "sankhya:seller:12", sellerCode: 12, companyCodes: [1] },
    };
    await expect(submitOrder(r.deps, await query(r))).rejects.toMatchObject({
      code: "BONIFICATION_APPROVER_REQUIRED",
    });
    expect(mocks.price).not.toHaveBeenCalled();
    expect(r.write).not.toHaveBeenCalled();
    expect(r.includeOrder).not.toHaveBeenCalled();
  });
  it.each([null, "rejected", "withdrawn"])(
    "sem solicitação vigente %s não cota nem envia",
    async (state) => {
      const r = rig();
      r.setApproval(state ? { ...r.approval(), state } : null);
      await expect(submitOrder(r.deps, await query(r))).rejects.toMatchObject({
        code: "BONIFICATION_APPROVAL_REQUIRED",
      });
      expect(mocks.price).not.toHaveBeenCalled();
      expect(r.includeOrder).not.toHaveBeenCalled();
    },
  );
  it.each([{ freightType: "F" }, { fingerprint: "b".repeat(64) }])(
    "recusa mudança antes da cotação: %j",
    async (patch) => {
      const r = rig();
      r.setApproval({ ...r.approval(), ...patch });
      await expect(submitOrder(r.deps, await query(r))).rejects.toMatchObject({
        code: "BONIFICATION_STATE_CHANGED",
      });
      expect(mocks.price).not.toHaveBeenCalled();
    },
  );
  it.each(["Bonificação", "Bonificação - Raslog"])(
    "propaga tipo %s e aprova antes de cabeçalhos/recibo/inclusão",
    async (type) => {
      const r = rig(type);
      await submitOrder(r.deps, await query(r));
      expect(mocks.price.mock.calls[0]?.[1]).toMatchObject({ type });
      expect(r.events.indexOf("aprovação")).toBeLessThan(r.events.indexOf("cabeçalhos"));
      expect(r.events.indexOf("aprovação")).toBeLessThan(r.events.indexOf("recibo"));
      expect(r.events.indexOf("recibo")).toBeLessThan(r.events.indexOf("inclusão"));
      expect(r.receipt()?.approvedBy).toBe(willian);
      expect(r.receipt()?.approvedAt).toBe("2026-11-30T17:00:00Z");
    },
  );
  it("hash adulterado não registra decisão", async () => {
    const r = rig();
    await expect(
      submitOrder(r.deps, { ...(await query(r)), hash: "b".repeat(64) }),
    ).rejects.toMatchObject({ code: "ERP_APPROVAL_CHANGED" });
    expect(r.approval()?.["state"]).toBe("pending");
    expect(r.includeOrder).not.toHaveBeenCalled();
  });
  it("aprovação persiste quando falha cabeçalho antes de incluir e permite retomada exata", async () => {
    const r = rig(),
      original = r.select.getMockImplementation()!;
    r.select.mockImplementation(async (sql) => {
      if (sql.includes("TGFCAB")) throw new Error("indisponível");
      return original(sql);
    });
    const q = await query(r);
    await expect(submitOrder(r.deps, q)).rejects.toThrow("indisponível");
    expect(r.approval()?.["state"]).toBe("approved");
    expect(r.receipt()).toBeNull();
    expect(r.includeOrder).not.toHaveBeenCalled();
    r.select.mockImplementation(original);
    await submitOrder(r.deps, q);
    expect(r.includeOrder).toHaveBeenCalledTimes(1);
  });
  it("aprovação persiste quando falha gravação do primeiro recibo", async () => {
    const r = rig();
    r.write.mockRejectedValueOnce(new Error("recibo indisponível"));
    await expect(submitOrder(r.deps, await query(r))).rejects.toThrow("recibo indisponível");
    expect(r.approval()?.["state"]).toBe("approved");
    expect(r.includeOrder).not.toHaveBeenCalled();
  });
  it("aprovado não aceita hash diferente", async () => {
    const r = rig();
    r.setApproval({
      ...r.approval(),
      state: "approved",
      hash: "b".repeat(64),
      approvedBy: willian,
      approvedAt: "2026-11-30T17:00:00Z",
    });
    await expect(submitOrder(r.deps, await query(r))).rejects.toMatchObject({
      code: "ERP_APPROVAL_CHANGED",
    });
    expect(r.write).not.toHaveBeenCalled();
  });
  it("duplo clique mantém uma inclusão pelo CAS", async () => {
    const r = rig(),
      q = await query(r);
    await Promise.all([submitOrder(r.deps, q), submitOrder(r.deps, q)]);
    expect(r.includeOrder).toHaveBeenCalledTimes(1);
  });
  it("retentativa com recibo não repete aprovação nem inclusão e não recota", async () => {
    const r = rig(),
      q = await query(r);
    await submitOrder(r.deps, q);
    const decisions = r.events.filter((e) => e === "aprovação").length;
    mocks.price.mockClear();
    await submitOrder(r.deps, q);
    expect(r.events.filter((e) => e === "aprovação")).toHaveLength(decisions);
    expect(r.includeOrder).toHaveBeenCalledTimes(1);
    expect(mocks.price).not.toHaveBeenCalled();
  });
  it.each([{ active: false }, { company_id: "outra" }, { role: "gestor" }])(
    "UUID de Willian não dispensa perfil/empresa/ativação: %j",
    async (patch) => {
      const r = rig();
      r.deps.actor = { ...r.deps.actor, ...patch };
      await expect(submitOrder(r.deps, await query(r))).rejects.toBeDefined();
      expect(r.write).not.toHaveBeenCalled();
      expect(r.includeOrder).not.toHaveBeenCalled();
    },
  );
  it("proprietário pode conferir sem decidir ou enviar", async () => {
    const r = rig();
    r.deps.actor = {
      ...r.deps.actor,
      id: owner,
      role: "vendedor",
      binding: { userId: owner, sellerId: "sankhya:seller:12", sellerCode: 12, companyCodes: [1] },
    };
    await reviewSubmission(r.deps, { orderId, freightType: "C" });
    expect(r.approval()?.["state"]).toBe("pending");
    expect(r.write).not.toHaveBeenCalled();
    expect(r.includeOrder).not.toHaveBeenCalled();
  });
  it("Willian próprio não possui autoisenção", async () => {
    const r = rig();
    r.order["sellerId"] = willian;
    r.setApproval(null);
    await expect(submitOrder(r.deps, await query(r))).rejects.toMatchObject({
      code: "BONIFICATION_APPROVAL_REQUIRED",
    });
  });
  it("Willian não lê venda alheia", async () => {
    const r = rig();
    r.order["type"] = "Venda";
    await expect(reviewSubmission(r.deps, { orderId, freightType: "C" })).rejects.toMatchObject({
      code: "ERP_INVALID_RESPONSE",
    });
  });
  it("review não aprova nem envia, mas exige frete solicitado", async () => {
    const r = rig();
    await reviewSubmission(r.deps, { orderId, freightType: "C" });
    expect(r.approval()?.["state"]).toBe("pending");
    expect(r.write).not.toHaveBeenCalled();
    await expect(reviewSubmission(r.deps, { orderId, freightType: "F" })).rejects.toMatchObject({
      code: "BONIFICATION_STATE_CHANGED",
    });
  });
  it("request usa fingerprint servidor sem cotação ou escrita no ERP", async () => {
    const r = rig();
    await bonificationAction(r.deps, { orderId, action: "request", freightType: "C" });
    expect(r.rpc).toHaveBeenCalledWith(
      "bonification_action",
      expect.objectContaining({ p_fingerprint: fingerprint, p_action: "request" }),
    );
    expect(r.select).not.toHaveBeenCalled();
    expect(r.write).not.toHaveBeenCalled();
  });
  it("reprovação e retirada delegam autorização à RPC do usuário", async () => {
    const r = rig();
    expect(
      (await bonificationAction(r.deps, { orderId, action: "reject", reason: "Ajustar" })).approval[
        "state"
      ],
    ).toBe("rejected");
    expect(
      (await bonificationAction(r.deps, { orderId, action: "withdraw" })).approval["state"],
    ).toBe("withdrawn");
    expect(r.includeOrder).not.toHaveBeenCalled();
  });
  it("não expõe approve como ação direta", async () => {
    const r = rig();
    await expect(bonificationAction(r.deps, { orderId, action: "approve" })).rejects.toMatchObject({
      code: "INVALID_REQUEST",
    });
    expect(r.rpc).not.toHaveBeenCalled();
  });
  it("fila remove recibos e devolve permissão derivada de identidade real", async () => {
    const r = rig();
    expect((await bonificationQueue(r.deps, {})).items).toHaveLength(1);
    await submitOrder(r.deps, await query(r));
    expect((await bonificationQueue(r.deps, {})).items).toHaveLength(0);
  });
  it("fallback usa apenas RPC autorizada, converte workspace e é exclusivo Willian", async () => {
    const r = rig(),
      data = await bonificationOrder(r.deps, { orderId });
    expect(data.order).toMatchObject({ id: orderId, number: 1, total: 11.75, erpSubmission: null });
    expect((data.order["items"] as Row[])[0]?.["qty"]).toBe(1);
    r.deps.actor.id = owner;
    await expect(bonificationOrder(r.deps, { orderId })).rejects.toMatchObject({
      code: "BONIFICATION_APPROVER_REQUIRED",
    });
  });
  it.each(["42501", "PT409", "XX000"])("serializa falha RPC %s", async (code) => {
    const r = rig();
    r.rpc.mockResolvedValueOnce({ data: null, error: { code } });
    await expect(bonificationState(r.deps, { orderId })).rejects.toMatchObject({
      code:
        code === "42501"
          ? "FORBIDDEN"
          : code === "PT409"
            ? "BONIFICATION_STATE_CHANGED"
            : "ERP_SUBMISSION_UNAVAILABLE",
    });
  });
});

it.each([
  ["Bonificação", 1051],
  ["Bonificação - Raslog", 1017],
] as const)("%s revalida condição6 antes de confirmar documento existente", async (type, top) => {
  const r = rig(type),
    original = r.select.getMockImplementation()!;
  let status = "A";
  r.select.mockImplementation(async (sql) => {
    if (sql.includes("FROM TGFCAB"))
      return [
        {
          NUNOTA: 101,
          CODEMP: 1,
          CODPARC: 141,
          CODVEND: 12,
          CODTIPOPER: top,
          CODTIPVENDA: 6,
          CODNAT: 10100000,
          AD_STATUS_PEDIDO: "1",
          TIPMOV: "P",
          DTNEG: "26/10/2026",
          DTPREVENT: "27/10/2026",
          NUMPEDIDO2: "FIXTURE-SEM-ENV",
          CIF_FOB: "C",
          STATUSNOTA: status,
          VLRNOTA: "11.75",
          OBSERVACAO_VAZIA: "S",
        },
      ];
    if (sql.includes("FROM TGFITE"))
      return [
        {
          CODPROD: 11240,
          CODVOL: "PC",
          CODLOCALORIG: 108,
          CONTROLE: " ",
          QTDNEG: "1",
          VLRUNIT: "11.75",
          VLRTOT: "11.75",
          PERCDESC: "0",
        },
      ];
    return original(sql);
  });
  vi.mocked(r.deps.gateway.confirmOrder).mockImplementation(async () => {
    status = "L";
  });
  expect((await submitOrder(r.deps, await query(r))).verified).toBe(true);
  expect(r.includeOrder).not.toHaveBeenCalled();
  expect(r.deps.gateway.confirmOrder).toHaveBeenCalledTimes(1);
  const registry = r.select.mock.calls.filter(([sql]) => sql.includes("FROM TGFPAR"));
  expect(registry.length).toBeGreaterThanOrEqual(2);
  expect(registry.every(([sql]) => sql.includes("T.CODTIPVENDA=6"))).toBe(true);
});
