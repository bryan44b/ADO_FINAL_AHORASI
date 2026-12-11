-- =====================================================================
-- BD ADO | Datos: CANCELACION (~275 k filas, 12-15% de los boletos)
-- Una por boleto 'cancelado'. Reembolso por anticipacion respecto a la
-- salida: >= 24 h -> 100%, 6-24 h -> 80%, < 6 h -> 50% del precio.
-- estado_reembolso: 'abonado' (a saldo Max; siempre si se pago con saldo
-- Max), 'reembolsado' (al medio de pago) o 'pendiente'.
-- Fechas antes del corte 2026-12-14. Ids en orden cronologico.
-- Idempotente: ON CONFLICT (cancelacion_id) DO NOTHING.
-- Depende de: boleto y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

INSERT INTO cancelacion (cancelacion_id, boleto_id, fecha_cancelacion, motivo, monto_reembolso, estado_reembolso)
SELECT row_number() OVER (ORDER BY k.fecha_cancelacion, b.boleto_id)::integer,
       b.boleto_id,
       k.fecha_cancelacion,
       (ARRAY['Cambio de planes','Enfermedad del pasajero','Imprevisto laboral','Compra duplicada',
              'Viaje pospuesto','Cambio de destino','Motivos familiares','Error en la fecha'])
           [1 + pg_temp.m2_u('Vmo' || b.r, 8)],
       round(d.precio * k.factor, 2),
       k.estado_reembolso
FROM m2_bol b
JOIN m2_dc d ON d.detalle_id = b.detalle_id
JOIN m2_can0 k ON k.r = b.r
WHERE b.estado = 'cancelado'
ON CONFLICT (cancelacion_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('cancelacion', 'cancelacion_id'),
              COALESCE((SELECT max(cancelacion_id) FROM cancelacion), 1));

COMMIT;

ANALYZE cancelacion;
