-- =====================================================================
-- BD ADO | Datos de catálogo: CATEGORIA_PASAJERO (9 registros)
-- Módulo 5: Tarifas y tipos de pasajero
-- Depende de: ninguna.
-- Tipos de pasajero y descuentos oficiales (Términos y Condiciones ADO, RN-32, RN-36).
-- Nota: De acuerdo con el esquema 00_ado_database.sql, las categorías con descuento
-- oficial (Niño, INAPAM, Estudiante, Maestro, SNDIF, Fuerzas Armadas) se modelan aquí
-- junto con su porcentaje_descuento, cupo_por_corrida y ocupa_asiento.
-- Script idempotente (ON CONFLICT DO NOTHING): puede ejecutarse múltiples veces sin duplicar datos.
-- Para repetir la carga:  TRUNCATE categoria_pasajero RESTART IDENTITY CASCADE;
-- =====================================================================

SET client_encoding = 'UTF8';

BEGIN;

INSERT INTO categoria_pasajero (categoria_id, nombre, porcentaje_descuento, cupo_por_corrida, ocupa_asiento) VALUES
    (1, 'Adulto',                         0.00, NULL, TRUE),
    (2, 'Niño (5 a 12 años)',            50.00, NULL, TRUE),
    (3, 'INAPAM (Adulto Mayor)',         50.00,    2, TRUE),
    (4, 'Estudiante (Vacaciones SEP)',   50.00,    8, TRUE),
    (5, 'Estudiante (Ciclo Escolar)',    50.00,    2, TRUE),
    (6, 'Maestro (Vacaciones SEP)',      25.00,    2, TRUE),
    (7, 'Persona con Discapacidad',      10.00,    2, TRUE),
    (8, 'Fuerzas Armadas y GN',          20.00,    2, TRUE),
    (9, 'Infante (Menor de 5 años)',    100.00, NULL, FALSE)
ON CONFLICT DO NOTHING;

-- Ajusta el contador de IDENTITY para los siguientes registros
SELECT setval(pg_get_serial_sequence('categoria_pasajero', 'categoria_id'), COALESCE((SELECT MAX(categoria_id) FROM categoria_pasajero), 1));

COMMIT;
