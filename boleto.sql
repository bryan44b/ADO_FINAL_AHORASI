-- =====================================================================
-- BD ADO | Datos: BOLETO (~1.97 M filas) - generador M2
-- Un boleto por detalle de carrito pagado / cancelado / con cambio.
-- Estados: 'vigente', 'cancelado' y 'cambiado' (0 'usado': ninguna corrida
-- ha salido). Los boletos de reemplazo apuntan al cambiado con
-- boleto_reemplazado_id. folio_factura en los boletos vigentes de los
-- carritos facturados. boleto_id BOL-2026nnnnnnn en orden de emision.
-- Idempotente: ON CONFLICT (boleto_id) DO NOTHING.
-- Depende de: detalle_carrito, factura y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

INSERT INTO boleto (boleto_id, folio_factura, detalle_id, boleto_reemplazado_id, estado, fecha_emision)
SELECT b.boleto_id,
       CASE WHEN b.estado = 'vigente' THEN f.folio_factura END,
       b.detalle_id,
       CASE WHEN b.es_cambio THEN o.boleto_id END,
       b.estado,
       b.fecha_emision
FROM m2_bol b
LEFT JOIN m2_fac f ON f.r = b.r
LEFT JOIN m2_bol o ON b.es_cambio AND o.r = b.r AND NOT o.es_cambio
ORDER BY b.boleto_id
ON CONFLICT (boleto_id) DO NOTHING;

COMMIT;

ANALYZE boleto;
