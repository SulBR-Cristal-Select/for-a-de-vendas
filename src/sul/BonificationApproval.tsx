import { useEffect, useRef, useState } from "react";
import { Button, Callout, Card, DataTable, Select, TextField } from "@g4ai/ds";
import {
  BONIFICATION_APPROVER_ID,
  type BonificationApproval as Approval,
  type BonificationQueueItem,
  type SubmissionClient,
} from "../lib/erp-submission";
import type { FreightType, Row } from "../lib/erp-submission-contract";
import { formatERPAmount } from "../lib/erp-decimal";
import OrderSubmission from "./OrderSubmission";

const bonificationStateLabel = {
  pending: "Aguardando aprovação de Willian",
  approved: "Aprovada por Willian",
  rejected: "Reprovada por Willian",
  withdrawn: "Solicitação retirada",
};

export function BonificationApproval({
  order,
  client,
  actorId,
  refresh,
  onLocked,
}: {
  order: Row;
  client: SubmissionClient;
  actorId: string | undefined;
  refresh: () => Promise<unknown>;
  onLocked: (locked: boolean) => void;
}) {
  const [approval, setApproval] = useState<Approval | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [freight, setFreight] = useState("");
  const [reason, setReason] = useState("");
  const active = useRef(true),
    running = useRef(false),
    onLockedRef = useRef(onLocked);
  onLockedRef.current = onLocked;
  const owner = order["sellerId"] === actorId;
  const approver = actorId === BONIFICATION_APPROVER_ID;
  const orderId = String(order["id"]);
  const blocked =
    !loaded ||
    busy ||
    approval?.state === "pending" ||
    approval?.state === "approved" ||
    !!order["erpSubmission"];
  useEffect(() => {
    onLockedRef.current(blocked);
  }, [blocked]);
  useEffect(() => {
    active.current = true;
    setLoaded(false);
    onLockedRef.current(true);
    void client
      .bonificationState(orderId)
      .then((response) => {
        if (!active.current) return;
        setApproval(response.approval);
        setFreight(response.approval?.freightType ?? "");
        setLoaded(true);
      })
      .catch((cause: unknown) => {
        if (active.current)
          setError(
            cause instanceof Error ? cause.message : "Não foi possível consultar a aprovação.",
          );
      });
    return () => {
      active.current = false;
    };
  }, [client, orderId]);
  async function reloadState() {
    if (running.current) return;
    running.current = true;
    setBusy(true);
    setError("");
    try {
      const response = await client.bonificationState(orderId);
      if (active.current) {
        setApproval(response.approval);
        setFreight(response.approval?.freightType ?? "");
        setLoaded(true);
      }
    } catch (cause) {
      if (active.current)
        setError(
          cause instanceof Error ? cause.message : "Não foi possível consultar a aprovação.",
        );
    } finally {
      running.current = false;
      if (active.current) setBusy(false);
    }
  }
  async function act(action: "request" | "withdraw" | "reject") {
    if (running.current || !loaded) return;
    running.current = true;
    setBusy(true);
    setError("");
    onLockedRef.current(true);
    try {
      const response = await client.bonificationAction(
        orderId,
        action,
        action === "request"
          ? { freightType: freight as FreightType }
          : action === "reject"
            ? { reason: reason.trim() }
            : {},
      );
      if (!active.current) return;
      setApproval(response.approval);
      setReason("");
      await refresh();
    } catch (cause) {
      if (active.current)
        setError(
          cause instanceof Error
            ? cause.message
            : "Não foi possível atualizar a solicitação. Consulte o estado antes de repetir.",
        );
    } finally {
      running.current = false;
      if (active.current) setBusy(false);
    }
  }
  return (
    <Card>
      <div className="space-y-4">
        <h2 className="text-section">Aprovação da bonificação</h2>
        {!loaded && !error && <p role="status">Consultando aprovação…</p>}
        {error && <Callout tone="bad">{error}</Callout>}
        <Button
          variant="ghost"
          onClick={() => void reloadState()}
          disabled={busy}
          disabledReason="Aguarde a consulta."
        >
          Consultar aprovação
        </Button>
        {loaded && (
          <>
            <p role="status">
              {approval
                ? bonificationStateLabel[approval.state]
                : "Bonificação ainda não solicitada"}
            </p>
            {approval?.reason && <Callout tone="warn">Motivo: {approval.reason}</Callout>}
            {owner &&
              (!approval || ["rejected", "withdrawn"].includes(approval.state)) &&
              !order["erpSubmission"] && (
                <>
                  <Select
                    label="Frete da bonificação"
                    value={freight}
                    onValueChange={setFreight}
                    options={[
                      { value: "C", label: "CIF" },
                      { value: "F", label: "FOB" },
                    ]}
                    required
                    disabled={busy}
                  />
                  <Button
                    onClick={() => void act("request")}
                    disabled={busy || !["C", "F"].includes(freight)}
                    disabledReason={busy ? "Aguarde a solicitação." : "Escolha CIF ou FOB."}
                  >
                    Solicitar aprovação de Willian
                  </Button>
                </>
              )}
            {approval && ["pending", "approved"].includes(approval.state) && (
              <p className="text-caption text-muted">
                Frete: {approval.freightType === "C" ? "CIF" : "FOB"}. A bonificação só é enviada ao
                Sankhya após aprovação de Willian.
              </p>
            )}
            {owner &&
              approval &&
              ["pending", "approved"].includes(approval.state) &&
              !order["erpSubmission"] && (
                <Button
                  variant="ghost"
                  onClick={() => void act("withdraw")}
                  disabled={busy}
                  disabledReason="Aguarde a solicitação."
                >
                  Retirar solicitação
                </Button>
              )}
            {approver && approval && ["pending", "approved"].includes(approval.state) && (
              <>
                <OrderSubmission
                  order={{ ...order, freightType: approval.freightType }}
                  client={client}
                  actorId={actorId}
                  refresh={async () => {
                    const response = await client.bonificationState(orderId);
                    if (active.current) setApproval(response.approval);
                    return refresh();
                  }}
                />
                {approval.state === "pending" && (
                  <>
                    <TextField
                      label="Motivo da reprovação"
                      value={reason}
                      onChange={setReason}
                      required
                      disabled={busy}
                    />
                    <Button
                      variant="ghost"
                      onClick={() => void act("reject")}
                      disabled={busy || !reason.trim()}
                      disabledReason={
                        busy ? "Aguarde a solicitação." : "Informe o motivo da reprovação."
                      }
                    >
                      Reprovar bonificação
                    </Button>
                  </>
                )}
              </>
            )}
          </>
        )}
      </div>
    </Card>
  );
}

export function BonificationQueue({ client }: { client: SubmissionClient }) {
  const [items, setItems] = useState<BonificationQueueItem[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState("");
  const [revision, setRevision] = useState(0);
  useEffect(() => {
    let active = true;
    setLoading(true);
    setError("");
    void client
      .bonificationQueue()
      .then((response) => {
        if (active) setItems(response.canApprove ? response.items : []);
      })
      .catch((cause: unknown) => {
        if (active)
          setError(cause instanceof Error ? cause.message : "Não foi possível consultar a fila.");
      })
      .finally(() => {
        if (active) setLoading(false);
      });
    return () => {
      active = false;
    };
  }, [client, revision]);
  return (
    <Card>
      <div className="space-y-4">
        <h2 className="text-section">Bonificações para aprovação</h2>
        <Button
          variant="ghost"
          onClick={() => setRevision((value) => value + 1)}
          disabled={loading}
          disabledReason="Aguarde a consulta."
        >
          Atualizar fila
        </Button>
        {loading ? (
          <p role="status">Consultando bonificações…</p>
        ) : error ? (
          <Callout tone="bad">{error}</Callout>
        ) : !items.length ? (
          <p>Nenhuma bonificação aguardando aprovação ou envio.</p>
        ) : (
          <DataTable
            rows={items}
            rowKey={(item) => item.orderId}
            label="Bonificações para aprovação"
            columns={[
              {
                key: "number",
                header: "Pedido",
                primary: true,
                cell: (item) => (
                  <a className="ds-link" href={`#/pedidos/${item.orderId}`}>
                    {item.number}
                  </a>
                ),
              },
              { key: "customer", header: "Cliente", cell: (item) => item.customerName },
              { key: "seller", header: "Vendedor", cell: (item) => item.sellerName },
              { key: "type", header: "Tipo", cell: (item) => item.type },
              {
                key: "total",
                header: "Total",
                cell: (item) => formatERPAmount(String(item.total)) ?? item.total,
              },
              {
                key: "state",
                header: "Estado",
                cell: (item) => bonificationStateLabel[item.state],
              },
            ]}
          />
        )}
      </div>
    </Card>
  );
}
