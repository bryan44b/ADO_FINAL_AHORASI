-- =====================================================================
-- BD ADO | Datos: DETALLE_CARRITO (2,000,000 filas) - generador M2
-- Cada pasajero de un carrito, con corrida_id, tarifa de su tramo
-- origen-destino y marca del autobus, tipo de tarifa, categoria e infantes
-- (categoria 9, ocupa_asiento = FALSE, sin detalle_disponibilidad).
-- precio = round(precio_base*(1-desc tarifa)*(1-desc categoria), 2) + 45.00
-- de seguro si aplica. Estados: pagado, pendiente, cancelado (carritos
-- cancelados o expirados) y cambiado (boleto cambiado; su reemplazo es un
-- detalle 'pagado' del mismo carrito con id >= 1,980,...).
-- Durante la carga masiva se desactivan solo los triggers de usuario de esta
-- tabla (cupo y total ya vienen calculados en el plan); los FK siguen activos.
-- Idempotente: ON CONFLICT (detalle_id) DO NOTHING.
-- Depende de: carrito_reservacion, corrida, tarifa y el plan m2_plan_ventas.sql.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

BEGIN;

ALTER TABLE detalle_carrito DISABLE TRIGGER USER;

INSERT INTO detalle_carrito (detalle_id, reservacion_id, corrida_id, tarifa_id, tipo_tarifa_id, categoria_id,
                             nombre_pasajero, apellidos_pasajero, precio, seguro, estado)
SELECT d.detalle_id, d.r, d.corrida_id, d.tarifa_id, d.tipo_tarifa_id, d.categoria_id,
       d.nombre, d.apellidos, d.precio, d.seguro, d.estado
FROM m2_dc d
WHERE NOT EXISTS (SELECT 1 FROM detalle_carrito x WHERE x.detalle_id = d.detalle_id)
ORDER BY d.detalle_id
ON CONFLICT (detalle_id) DO NOTHING;

ALTER TABLE detalle_carrito ENABLE TRIGGER USER;

SELECT setval(pg_get_serial_sequence('detalle_carrito', 'detalle_id'),
              COALESCE((SELECT max(detalle_id) FROM detalle_carrito), 1));

COMMIT;

ANALYZE detalle_carrito;
