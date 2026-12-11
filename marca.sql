-- =====================================================================
-- Inserciones generadas para BD ADO | Tabla: marca (06 de 30)
-- Total de marcas: 4
-- =====================================================================
SET client_encoding = 'UTF8';
BEGIN;

-- 01 | Amenidades: Asientos reclinables (47°), Pantalla individual, A/A, Equipaje, Sanitario individual, USB/Eléctrica, Comida y agua, Cafetera, Wifi, Audio individual, Sala de espera, Mesa plegable
INSERT INTO marca (marca_id, nombre, clase_servicio) VALUES (1, 'ADO Platino', 'Lujo') ON CONFLICT DO NOTHING;
-- 02 | Amenidades: Asientos reclinables (00°), A/A, Equipaje, USB/Eléctrica
INSERT INTO marca (marca_id, nombre, clase_servicio) VALUES (2, 'AU', 'Económico') ON CONFLICT DO NOTHING;
-- 03 | Amenidades: Asientos reclinables (45°), Pantalla, A/A, Equipaje, Sanitario individual, USB/Eléctrica, Agua, Cafetera, Wifi, Audio individual
INSERT INTO marca (marca_id, nombre, clase_servicio) VALUES (3, 'ADO GL', 'Ejecutivo') ON CONFLICT DO NOTHING;
-- 04 | Amenidades: Asientos reclinables (30°), Pantalla, A/A, Equipaje, Sanitario, USB/Eléctrica, Wifi
INSERT INTO marca (marca_id, nombre, clase_servicio) VALUES (4, 'ADO', 'Primera') ON CONFLICT DO NOTHING;

-- Ajusta el contador de IDENTITY para los siguientes registros
SELECT setval(pg_get_serial_sequence('marca', 'marca_id'), COALESCE((SELECT MAX(marca_id) FROM marca), 1));

COMMIT;