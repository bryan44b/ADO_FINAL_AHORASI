-- =====================================================================
-- BD ADO | Datos: CARRITO_RESERVACION (1,500,000 filas) - generador M2
-- Estados: pagado, cancelado (todo el carrito cancelado), expirado y
-- pendiente (los 3,000 ultimos, vigentes al corte 2026-12-14 00:00).
-- fecha_creacion 2026-09-15..2026-12-13 (90 dias de preventa); expira_en =
-- creacion + 30 min (pendientes: + 2 h). total = suma de sus detalles sin
-- 'cambiado' (lo mismo que mantiene trg_recalcular_total_carrito).
-- Idempotente: ON CONFLICT (reservacion_id) DO NOTHING.
-- Depende de: cliente y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

INSERT INTO carrito_reservacion (reservacion_id, cliente_id, clave_reservacion, fecha_creacion, expira_en,
                                 total, estado, canal_venta)
SELECT c.r,
       c.cliente_id,
       upper(substr(md5('clave:' || c.r), 1, 3)) || lpad(c.r::text, 7, '0'),
       c.t_cr,
       c.expira_en,
       t.total,
       CASE c.rol WHEN 'S' THEN 'pagado' WHEN 'X' THEN 'pagado' WHEN 'C' THEN 'cancelado'
                  WHEN 'E' THEN 'expirado' ELSE 'pendiente' END,
       c.canal
FROM m2_cr c
JOIN m2_tot t USING (r)
ORDER BY c.r
ON CONFLICT (reservacion_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('carrito_reservacion', 'reservacion_id'),
              COALESCE((SELECT max(reservacion_id) FROM carrito_reservacion), 1));

COMMIT;

ANALYZE carrito_reservacion;
