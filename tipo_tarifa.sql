-- =====================================================================
-- BD ADO | Datos de catálogo: TIPO_TARIFA (6 registros)
-- Módulo 5: Tarifas y tipos de pasajero
-- Depende de: ninguna.
-- Modalidades de compra oficiales y reglas de negocio (RN-39, RN-40, RN-56).
-- Script idempotente (ON CONFLICT DO NOTHING): puede ejecutarse múltiples veces sin duplicar datos.
-- Para repetir la carga:  TRUNCATE tipo_tarifa RESTART IDENTITY CASCADE;
-- =====================================================================

SET client_encoding = 'UTF8';

BEGIN;

INSERT INTO tipo_tarifa (tipo_tarifa_id, nombre, porcentaje_descuento, cancelable, min_limite_cambio) VALUES
    (1, 'Tarifa Regular',                    0.00, TRUE,  30),
    (2, 'Compra Anticipada Web/App (50%)',  50.00, FALSE, 30),
    (3, 'Compra Anticipada Web/App (30%)',  30.00, FALSE, 30),
    (4, 'Compra Anticipada Taquilla (30%)', 30.00, FALSE, 30),
    (5, 'Compra con Tiempo',                20.00, FALSE, 60),
    (6, 'Tarifa Promocional Especial',      15.00, FALSE, 60)
ON CONFLICT DO NOTHING;

-- Ajusta el contador de IDENTITY para los siguientes registros
SELECT setval(pg_get_serial_sequence('tipo_tarifa', 'tipo_tarifa_id'), COALESCE((SELECT MAX(tipo_tarifa_id) FROM tipo_tarifa), 1));

COMMIT;
