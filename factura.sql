-- =====================================================================
-- BD ADO | Datos: FACTURA (1,000,000 filas, FAC-0000001..FAC-1000000)
-- Una factura por carrito pagado de un cliente con RFC (contribuyente
-- principal PF o, si la cuenta lo tiene, su segundo RFC PM). total = suma
-- exacta de los boletos vigentes del carrito; subtotal = total / 1.16.
-- Folios en orden cronologico; fecha posterior al pago y < 2026-12-14.
-- Idempotente: ON CONFLICT (folio_factura) DO NOTHING.
-- Depende de: contribuyente y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

INSERT INTO factura (folio_factura, uuid_sat, contribuyente_id, rfc, razon_social, regimen_fiscal,
                     uso_cfdi, codigo_postal, subtotal, impuestos, total, fecha, estatus)
SELECT f.folio_factura,
       md5('uuid_sat:' || f.folio_factura)::uuid,
       f.contribuyente_id, cb.rfc, cb.razon_social, cb.regimen_fiscal, cb.uso_cfdi, cb.codigo_postal,
       round(t.total / 1.16, 2),
       t.total - round(t.total / 1.16, 2),
       t.total,
       f.fecha,
       'vigente'
FROM m2_fac f
JOIN contribuyente cb ON cb.contribuyente_id = f.contribuyente_id
JOIN (
    SELECT d.r, sum(d.precio) AS total
    FROM m2_dc d JOIN m2_bol b ON b.detalle_id = d.detalle_id
    WHERE b.estado = 'vigente'
    GROUP BY d.r
) t ON t.r = f.r
ORDER BY f.folio_factura
ON CONFLICT (folio_factura) DO NOTHING;

COMMIT;

ANALYZE factura;
