import React from "react";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { BonificationApproval, BonificationQueue } from "./BonificationApproval";
import OrderSubmission from "./OrderSubmission";
import { canonicalHash } from "../lib/erp-submission-contract";
import {
  canonicalFixture,
  fixtureFingerprint as fingerprint,
  fixtureRequestId as requestId,
} from "../test/submission-fixture";
import {
  BONIFICATION_APPROVER_ID,
  type BonificationApproval as Approval,
  type SubmissionClient,
} from "../lib/erp-submission";
import { fixtureActorId as actorId, fixtureOrderId as orderId } from "../test/submission-fixture";
afterEach(cleanup);
const order = { id: orderId, sellerId: actorId, type: "Bonificação", items: [] };
function setup(state: Approval["state"] | null = null, actor = actorId) {
  const approval: Approval | null = state
    ? { orderId, state, freightType: "C", reason: state === "rejected" ? "Rever quantidade" : null }
    : null;
  const client: SubmissionClient = {
    setIdentity: vi.fn(),
    review: vi.fn(),
    submit: vi.fn(),
    status: vi.fn(),
    bonificationState: vi.fn().mockResolvedValue({ orderId, approval }),
    bonificationAction: vi.fn().mockResolvedValue({
      orderId,
      approval: { orderId, state: "pending", freightType: "C", reason: null },
    }),
    bonificationQueue: vi.fn().mockResolvedValue({ items: [], canApprove: true }),
    bonificationOrder: vi.fn(),
  };
  const refresh = vi.fn(async () => undefined),
    onLocked = vi.fn();
  render(
    <BonificationApproval
      order={order}
      actorId={actor}
      client={client}
      refresh={refresh}
      onLocked={onLocked}
    />,
  );
  return { client, refresh, onLocked };
}
describe("aprovação mínima de bonificação", () => {
  it("titular solicita com frete explícito; não envia ao ERP", async () => {
    const r = setup();
    await screen.findByText("Bonificação ainda não solicitada");
    expect(screen.getByRole("button", { name: /Solicitar aprovação de Willian/ })).toHaveAttribute(
      "aria-disabled",
      "true",
    );
    fireEvent.click(screen.getByRole("combobox", { name: "Frete da bonificação" }));
    fireEvent.click(await screen.findByRole("option", { name: "CIF" }));
    fireEvent.click(screen.getByRole("button", { name: /Solicitar aprovação de Willian/ }));
    await screen.findByText("Aguardando aprovação de Willian");
    expect(r.client.bonificationAction).toHaveBeenCalledWith(orderId, "request", {
      freightType: "C",
    });
    expect(r.client.submit).not.toHaveBeenCalled();
    expect(r.onLocked).toHaveBeenLastCalledWith(true);
  });
  it("pendente permite retirar, mas não conferir ou enviar como vendedor", async () => {
    const r = setup("pending");
    await screen.findByText("Aguardando aprovação de Willian");
    expect(screen.queryByRole("button", { name: "Conferir bonificação" })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Retirar solicitação" }));
    await waitFor(() =>
      expect(r.client.bonificationAction).toHaveBeenCalledWith(orderId, "withdraw", {}),
    );
  });
  it("Willian confere e reprova somente com motivo obrigatório", async () => {
    const r = setup("pending", BONIFICATION_APPROVER_ID);
    await screen.findByRole("button", { name: "Conferir bonificação" });
    const reject = screen.getByRole("button", { name: /Reprovar bonificação/ });
    expect(reject).toHaveAttribute("aria-disabled", "true");
    fireEvent.change(screen.getByRole("textbox", { name: /Motivo da reprovação/ }), {
      target: { value: "Rever quantidade" },
    });
    fireEvent.click(screen.getByRole("button", { name: /Reprovar bonificação/ }));
    await waitFor(() =>
      expect(r.client.bonificationAction).toHaveBeenCalledWith(orderId, "reject", {
        reason: "Rever quantidade",
      }),
    );
    expect(r.client.submit).not.toHaveBeenCalled();
  });
  it("Willian confere frete já solicitado e só envia após aprovação explícita", async () => {
    const r = setup("pending", BONIFICATION_APPROVER_ID);
    const canonical = canonicalFixture(),
      hash = await canonicalHash(canonical);
    vi.mocked(r.client.review).mockResolvedValue({
      orderId,
      fingerprint,
      hash,
      canonical,
      receipt: null,
    });
    vi.mocked(r.client.submit).mockResolvedValue({
      orderId,
      verified: true,
      receipt: {
        id: requestId,
        hash,
        approvedBy: BONIFICATION_APPROVER_ID,
        approvedAt: "2026-11-30T17:00:00Z",
        phase: "confirmado",
        nunota: 101,
        status: "L",
        checkedAt: "2026-11-30T17:00:01Z",
        errorCode: null,
      },
    });
    fireEvent.click(await screen.findByRole("button", { name: "Conferir bonificação" }));
    await screen.findByRole("dialog");
    expect(screen.getByRole("combobox", { name: "Tipo de frete" })).toHaveTextContent("CIF");
    fireEvent.click(screen.getByRole("button", { name: "Conferir pedido" }));
    await screen.findByRole("button", { name: "Aprovar e enviar" });
    expect(r.client.submit).not.toHaveBeenCalled();
    expect(r.client.review).toHaveBeenCalledWith(orderId, "C");
    fireEvent.click(screen.getByRole("button", { name: "Aprovar e enviar" }));
    await waitFor(() => expect(r.client.submit).toHaveBeenCalledTimes(1));
    await waitFor(() => expect(r.refresh).toHaveBeenCalledTimes(1));
  });
  it("reprovação mostra motivo e reabre solicitação para titular", async () => {
    const r = setup("rejected");
    await screen.findByText("Motivo: Rever quantidade");
    expect(
      screen.getByRole("button", { name: /Solicitar aprovação de Willian/ }),
    ).toBeInTheDocument();
    await waitFor(() => expect(r.onLocked).toHaveBeenLastCalledWith(false));
  });
  it("fila vazia e atualização não enviam pedidos", async () => {
    const client = {
      bonificationQueue: vi.fn().mockResolvedValue({ items: [], canApprove: true }),
    } as unknown as SubmissionClient;
    render(<BonificationQueue client={client} />);
    await screen.findByText("Nenhuma bonificação aguardando aprovação ou envio.");
    fireEvent.click(screen.getByRole("button", { name: "Atualizar fila" }));
    await waitFor(() => expect(client.bonificationQueue).toHaveBeenCalledTimes(2));
  });
  it("OrderSubmission nunca oferece envio de bonificação a outro ator", () => {
    render(
      <OrderSubmission
        order={order}
        actorId={actorId}
        client={{} as SubmissionClient}
        refresh={async () => {}}
      />,
    );
    expect(screen.queryByRole("button")).not.toBeInTheDocument();
  });
});
