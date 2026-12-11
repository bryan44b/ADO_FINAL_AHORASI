-- =====================================================================
-- BD ADO | Datos: DETALLE_SALDO_MAX (~1.0 M filas) + saldo final de SALDO_MAX
-- 1:1 'cargo' por cada pago con metodo 'saldo_max' y 1:1 'abono' por cada
-- cancelacion 'abonado', en el monedero del cliente del carrito.
-- Despues: saldo_max.saldo = saldo base (saldo_max.sql) + abonos, de modo que
-- el saldo inicial implicito (saldo - abonos + cargos) = base + cargos >= 0.
-- Idempotente: ON CONFLICT DO NOTHING y UPDATE absoluto solo si difiere.
-- Depende de: pago, cancelacion, saldo_max y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

INSERT INTO detalle_saldo_max (detalle_saldo_id, cancelacion_id, saldo_max_id, pago_id, tipo_movimiento,
                               monto, fecha_hora, descripcion)
SELECT row_number() OVER (ORDER BY m.fecha_hora, m.tipo_movimiento, m.ref)::integer,
       m.cancelacion_id, m.saldo_max_id, m.pago_id, m.tipo_movimiento, m.monto, m.fecha_hora, m.descripcion
FROM (
    SELECT NULL::integer AS cancelacion_id, c.saldo_max_id, p.pago_id, 'cargo' AS tipo_movimiento,
           p.monto, p.fecha_hora, p.pago_id AS ref,
           'Cargo por pago de la reservacion ' || p.reservacion_id AS descripcion
    FROM pago p
    JOIN m2_cr c ON c.r = p.reservacion_id
    WHERE p.metodo_pago = 'saldo_max' AND p.estado IN ('aprobado', 'reembolsado')
    UNION ALL
    SELECT cn.cancelacion_id, c.saldo_max_id, NULL, 'abono',
           cn.monto_reembolso, cn.fecha_cancelacion, cn.cancelacion_id,
           'Abono por cancelación del boleto ' || cn.boleto_id
    FROM cancelacion cn
    JOIN boleto b ON b.boleto_id = cn.boleto_id
    JOIN detalle_carrito dc ON dc.detalle_id = b.detalle_id
    JOIN m2_cr c ON c.r = dc.reservacion_id
    WHERE cn.estado_reembolso = 'abonado' AND cn.monto_reembolso > 0
) m
ON CONFLICT (detalle_saldo_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('detalle_saldo_max', 'detalle_saldo_id'),
              COALESCE((SELECT max(detalle_saldo_id) FROM detalle_saldo_max), 1));

-- Saldo final = base + abonos (absoluto, reejecutable)
UPDATE saldo_max s
   SET saldo = round(pg_temp.m2_u('Sb' || s.saldo_max_id, 300001) / 100.0, 2) + a.abonos
  FROM (SELECT saldo_max_id, sum(monto) AS abonos
          FROM detalle_saldo_max WHERE tipo_movimiento = 'abono'
         GROUP BY saldo_max_id) a
 WHERE a.saldo_max_id = s.saldo_max_id
   AND s.saldo IS DISTINCT FROM round(pg_temp.m2_u('Sb' || s.saldo_max_id, 300001) / 100.0, 2) + a.abonos;

COMMIT;

ANALYZE detalle_saldo_max;
ANALYZE saldo_max;
