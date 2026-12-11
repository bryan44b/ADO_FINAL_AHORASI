-- =====================================================================
-- BD ADO: ESTADO (16 registros)
-- Catálogo completo de los 16 estados de la República donde opera ADO (https://www.ado.com.mx/terminales).
-- Depende de: ninguna.
-- Script idempotente (ON CONFLICT DO NOTHING): puede ejecutarse múltiples veces sin duplicar datos.
-- Para repetir la carga:  TRUNCATE estado RESTART IDENTITY CASCADE;
-- =====================================================================

SET client_encoding = 'UTF8';

BEGIN;

INSERT INTO estado (estado_id, nombre, codigo_estado) VALUES
    (1, 'Campeche', 'CAMP'),
    (2, 'Chiapas', 'CHIS'),
    (3, 'Ciudad de México', 'CDMX'),
    (4, 'Guerrero', 'GRO'),
    (5, 'Hidalgo', 'HGO'),
    (6, 'Estado de México', 'MEX'),
    (7, 'Michoacán', 'MICH'),
    (8, 'Morelos', 'MOR'),
    (9, 'Oaxaca', 'OAX'),
    (10, 'Puebla', 'PUE'),
    (11, 'Quintana Roo', 'QROO'),
    (12, 'Tabasco', 'TAB'),
    (13, 'Tamaulipas', 'TAMS'),
    (14, 'Tlaxcala', 'TLAX'),
    (15, 'Veracruz', 'VER'),
    (16, 'Yucatán', 'YUC')
ON CONFLICT DO NOTHING;

-- Ajusta el contador de IDENTITY para los siguientes registros
SELECT setval(pg_get_serial_sequence('estado', 'estado_id'), COALESCE((SELECT MAX(estado_id) FROM estado), 1));

COMMIT;

-- Verificación
SELECT COUNT(*) AS total_estados FROM estado;   -- 16
SELECT * FROM estado ORDER BY estado_id LIMIT 10;
