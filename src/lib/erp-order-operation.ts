/** TOPs expressamente aprovadas; somente filial 1 para pedidos novos. */
export const ORDER_OPERATION_BY_TYPE = Object.freeze({
  Venda: 1001,
  Bonificação: 1051,
  "Bonificação - Raslog": 1017,
} as const);
export type ERPOrderType = keyof typeof ORDER_OPERATION_BY_TYPE;
export type ERPOrderOperation = (typeof ORDER_OPERATION_BY_TYPE)[ERPOrderType];
export function isERPOrderType(type: unknown): type is ERPOrderType {
  return typeof type === "string" && Object.hasOwn(ORDER_OPERATION_BY_TYPE, type);
}
export function orderOperation(type: ERPOrderType): ERPOrderOperation {
  return ORDER_OPERATION_BY_TYPE[type];
}
