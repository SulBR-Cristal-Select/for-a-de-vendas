import { describe, expect, it, vi } from "vitest";
import { createSubmissionClient } from "./erp-submission";
import { fixtureActorId as actorId, fixtureOrderId as orderId } from "../test/submission-fixture";
const approval = { orderId, state: "pending", freightType: "C", reason: null };
describe("cliente de bonificação na sessão de envio", () => {
  it("solicita sem fingerprint local e lê estado validado", async () => {
    const transport = vi.fn().mockResolvedValue({ data: { orderId, approval }, error: null });
    const client = createSubmissionClient(transport);
    client.setIdentity(actorId);
    expect(await client.bonificationAction(orderId, "request", { freightType: "C" })).toEqual({
      orderId,
      approval,
    });
    expect(transport.mock.calls[0]?.[0]).toEqual({
      operation: "bonification-action",
      query: { orderId, action: "request", freightType: "C" },
    });
    expect((await client.bonificationState(orderId)).approval?.state).toBe("pending");
  });
  it("exige frete para solicitar e motivo para reprovar, sem chamar transporte", async () => {
    const transport = vi.fn(),
      client = createSubmissionClient(transport);
    client.setIdentity(actorId);
    await expect(client.bonificationAction(orderId, "request")).rejects.toMatchObject({
      code: "INVALID_REQUEST",
    });
    await expect(
      client.bonificationAction(orderId, "reject", { reason: "  " }),
    ).rejects.toMatchObject({ code: "INVALID_REQUEST" });
    expect(transport).not.toHaveBeenCalled();
  });
  it("fila não exige orderId e valida a resposta", async () => {
    const transport = vi.fn().mockResolvedValue({
      data: {
        items: [
          {
            ...approval,
            number: 10,
            customerName: "Cliente sintético",
            sellerName: "Vendedor sintético",
            type: "Bonificação",
            total: 20,
          },
        ],
        canApprove: true,
      },
      error: null,
    });
    const client = createSubmissionClient(transport);
    client.setIdentity(actorId);
    expect((await client.bonificationQueue()).items).toHaveLength(1);
    expect(transport.mock.calls[0]?.[0]).toEqual({ operation: "bonification-queue", query: {} });
  });
  it("descarta resposta de aprovação de outro pedido", async () => {
    const client = createSubmissionClient(async () => ({
      data: { orderId, approval: { ...approval, orderId: actorId } },
      error: null,
    }));
    client.setIdentity(actorId);
    await expect(client.bonificationState(orderId)).rejects.toMatchObject({
      code: "INVALID_RESPONSE",
    });
  });
  it("troca de sessão cancela consulta da fila e descarta resposta tardia", async () => {
    let finish!: (v: { data: unknown; error: null }) => void;
    const transport = vi.fn(
      (_body, _signal) =>
        new Promise<{ data: unknown; error: null }>((resolve) => {
          finish = resolve;
        }),
    );
    const client = createSubmissionClient(transport);
    client.setIdentity(actorId);
    const pending = client.bonificationQueue();
    client.setIdentity(null);
    expect(transport.mock.calls[0]?.[1].aborted).toBe(true);
    finish({ data: { items: [], canApprove: true }, error: null });
    await expect(pending).rejects.toMatchObject({ code: "REQUEST_CANCELLED" });
  });
  it("detalhe restrito aceita somente bonificação com itens do pedido consultado", async () => {
    const transport = vi
      .fn()
      .mockResolvedValueOnce({
        data: { orderId, order: { id: orderId, type: "Bonificação - Raslog", items: [] } },
        error: null,
      })
      .mockResolvedValueOnce({
        data: { orderId, order: { id: orderId, type: "Venda", items: [] } },
        error: null,
      });
    const client = createSubmissionClient(transport);
    client.setIdentity(actorId);
    expect((await client.bonificationOrder(orderId)).order["type"]).toBe("Bonificação - Raslog");
    await expect(client.bonificationOrder(orderId)).rejects.toMatchObject({
      code: "INVALID_RESPONSE",
    });
  });
});
