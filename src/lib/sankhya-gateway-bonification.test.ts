import { describe, expect, it, vi } from "vitest";
import { readFileSync } from "node:fs";
import { SankhyaGateway } from "../../supabase/functions/sankhya-online/gateway";
const base = process.cwd();
const fixture = JSON.parse(
  readFileSync(`${base}/src/test/fixtures/submission-golden.json`, "utf8"),
)[0].payloadPython;
function payload(top: unknown = "1051", company = "1") {
  const p = structuredClone(fixture);
  p.nota.cabecalho.CODTIPOPER = { $: top };
  p.nota.cabecalho.CODEMP = { $: company };
  return p;
}
function transport(mode = "ok") {
  const request = vi.fn(async (url: string, init: RequestInit) => {
    if (url.endsWith("/authenticate"))
      return Response.json({ access_token: "token-teste", expires_in: 3600 });
    if (url.includes("DbExplorerSP.executeQuery"))
      return Response.json({
        status: "1",
        responseBody: {
          fieldsMetadata: [{ name: "CODEMP" }, { name: "CGC" }],
          rows: [
            [1, "13374270000104"],
            [4, "13374270000457"],
          ],
        },
      });
    if (!url.includes("serviceName=CACSP.incluirNota")) throw new Error("Serviço não esperado");
    if (mode === "timeout") throw new TypeError("Falha simulada");
    if (mode === "missing") return Response.json({ status: "1", responseBody: {} });
    return Response.json({ status: "1", responseBody: { pk: { NUNOTA: { $: "321" } } } });
  });
  return { gateway: new SankhyaGateway((key) => `teste-${key}`, request as typeof fetch), request };
}
describe("gateway real: whitelist fechada e contrato preservado", () => {
  it.each(
    ["1001", "1051", "1017"].flatMap((top) => ["1", "4"].map((company) => ({ top, company }))),
  )("inclui TOP $top empresa $company sem rede real", async ({ top, company }) => {
    const { gateway, request } = transport();
    const p = payload(top, company);
    await expect(gateway.includeOrder(p)).resolves.toBe(321);
    expect(request).toHaveBeenCalledTimes(3);
    const [url, init] = request.mock.calls[2]!;
    expect(url).toBe(
      "https://api.sankhya.com.br/gateway/v1/mgecom/service.sbr?serviceName=CACSP.incluirNota&outputType=json",
    );
    expect(JSON.parse(String(init.body))).toEqual({
      serviceName: "CACSP.incluirNota",
      requestBody: p,
    });
    expect(init.redirect).toBe("error");
  });
  it.each(["1010", "1011", "1012", "9999", "", "01051", "1051 ", 1051, null, undefined])(
    "recusa TOP não exata %s antes do transporte",
    async (top) => {
      const { gateway, request } = transport();
      const p = payload();
      p.nota.cabecalho.CODTIPOPER = { $: top };
      await expect(gateway.includeOrder(p)).rejects.toMatchObject({
        code: "INVALID_REQUEST",
        status: 400,
      });
      expect(request).not.toHaveBeenCalled();
    },
  );
  it.each(["1051", "1017"])("recusa TOP %s ausente", async (top) => {
    const { gateway, request } = transport();
    const p = payload(top);
    delete p.nota.cabecalho.CODTIPOPER;
    await expect(gateway.includeOrder(p)).rejects.toMatchObject({ code: "INVALID_REQUEST" });
    expect(request).not.toHaveBeenCalled();
  });
  it.each(
    ["1051", "1017"].flatMap((top) =>
      ["CODEMP", "TIPMOV", "CODNAT", "EXTRA"].map((field) => ({ top, field })),
    ),
  )("preserva guarda $field em TOP $top", async ({ top, field }) => {
    const { gateway, request } = transport();
    const p = payload(top);
    p.nota.cabecalho[field] = { $: field === "CODEMP" ? "2" : "indevido" };
    await expect(gateway.includeOrder(p)).rejects.toMatchObject({
      code: "INVALID_REQUEST",
      status: 400,
    });
    expect(request).not.toHaveBeenCalled();
  });
  it.each(["1051", "1017"].flatMap((top) => ["timeout", "missing"].map((mode) => ({ top, mode }))))(
    "TOP $top preserva resultado incerto $mode sem repetição",
    async ({ top, mode }) => {
      const { gateway, request } = transport(mode);
      await expect(gateway.includeOrder(payload(top))).rejects.toMatchObject({
        code: "ERP_INCLUSION_UNCERTAIN",
      });
      expect(request.mock.calls.filter(([url]) => url.includes("CACSP.incluirNota"))).toHaveLength(
        1,
      );
    },
  );
});
