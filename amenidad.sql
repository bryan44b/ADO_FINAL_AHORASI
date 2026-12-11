-- =====================================================================
-- Inserciones generadas para BD ADO | Tabla: amenidad (07 de 30)
-- Filtrado exclusivamente para las 4 marcas:
-- ADO Platino, AU, ADO GL, ADO
-- =====================================================================
SET client_encoding = 'UTF8';
BEGIN;

-- Asientos
INSERT INTO amenidad (amenidad_id, nombre) VALUES (1, 'Asientos reclinables 47°') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (2, 'Asientos reclinables 45°') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (3, 'Asientos reclinables 30°') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (4, 'Asientos reclinables 00°') ON CONFLICT DO NOTHING;

-- Pantallas y audio
INSERT INTO amenidad (amenidad_id, nombre) VALUES (5, 'Pantalla individual') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (6, 'Pantalla') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (7, 'Audio individual') ON CONFLICT DO NOTHING;

-- Clima, equipaje, sanitarios y conectividad
INSERT INTO amenidad (amenidad_id, nombre) VALUES (8, 'Aire acondicionado') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (9, 'Equipaje') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (10, 'Sanitario individual') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (11, 'Sanitario') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (12, 'Conexión USB/Eléctrica') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (13, 'Wifi') ON CONFLICT DO NOTHING;

-- Alimentos, bebidas, espera y mobiliario
INSERT INTO amenidad (amenidad_id, nombre) VALUES (14, 'Comida y agua') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (15, 'Agua') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (16, 'Cafetera') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (17, 'Sala de espera') ON CONFLICT DO NOTHING;
INSERT INTO amenidad (amenidad_id, nombre) VALUES (18, 'Mesa plegable') ON CONFLICT DO NOTHING;

-- Ajusta el contador de IDENTITY para los siguientes registros
SELECT setval(pg_get_serial_sequence('amenidad', 'amenidad_id'), COALESCE((SELECT MAX(amenidad_id) FROM amenidad), 1));

COMMIT;