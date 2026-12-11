-- =====================================================================
-- BD ADO | Datos: PAGO (~1.65 M filas) - generador M2
-- Pagos de carritos pagados, cancelados y con cambio: un pago aprobado por
-- el total, o pago dividido saldo_max + otro medio (conciliado al centavo).
-- ~3% de los carritos (30% de los expirados) tienen antes un intento
-- 'rechazado' (referencia NULL). Si la cancelacion se reembolso al medio de
-- pago, el pago queda 'reembolsado'. Fechas dentro de [creacion, expira_en].
-- Idempotente: ON CONFLICT (pago_id) DO NOTHING.
-- Depende de: carrito_reservacion y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

INSERT INTO pago (pago_id, reservacion_id, metodo_pago, monto, referencia, fecha_hora, estado)
SELECT p.pago_id, p.r, p.metodo_pago, p.monto,
       CASE WHEN p.estado = 'rechazado' THEN NULL
            ELSE CASE p.metodo_pago WHEN 'efectivo' THEN 'TAQ-' WHEN 'saldo_max' THEN 'SMX-'
                                    WHEN 'transferencia' THEN 'TRF-' ELSE 'AUT-' END
                 || lpad(p.pago_id::text, 9, '0') END,
       p.fecha_hora, p.estado
FROM m2_pg p
ORDER BY p.pago_id
ON CONFLICT (pago_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('pago', 'pago_id'),
              COALESCE((SELECT max(pago_id) FROM pago), 1));

COMMIT;

ANALYZE pago;
