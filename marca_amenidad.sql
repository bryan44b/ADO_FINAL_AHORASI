-- =====================================================================
-- Inserciones generadas para BD ADO | Tabla: marca_amenidad (08 de 30)
-- Depende de: marca (06) y amenidad (07)
-- Alineado con las 4 marcas: ADO Platino, AU, ADO GL, ADO
-- =====================================================================
SET client_encoding = 'UTF8';
BEGIN;

-- Marca: ADO Platino
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Asientos reclinables 47°' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Pantalla individual' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Aire acondicionado' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Equipaje' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Sanitario individual' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Conexión USB/Eléctrica' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Comida y agua' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Cafetera' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Wifi' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Audio individual' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Sala de espera' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO Platino' AND a.nombre = 'Mesa plegable' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;

-- Marca: AU
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'AU' AND a.nombre = 'Asientos reclinables 00°' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'AU' AND a.nombre = 'Aire acondicionado' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'AU' AND a.nombre = 'Equipaje' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'AU' AND a.nombre = 'Conexión USB/Eléctrica' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;

-- Marca: ADO GL
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Asientos reclinables 45°' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Pantalla' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Aire acondicionado' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Equipaje' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Sanitario individual' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Conexión USB/Eléctrica' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Agua' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Cafetera' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Wifi' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO GL' AND a.nombre = 'Audio individual' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;

-- Marca: ADO
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Asientos reclinables 30°' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Pantalla' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Aire acondicionado' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Equipaje' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Sanitario' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Conexión USB/Eléctrica' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;
INSERT INTO marca_amenidad (marca_id, amenidad_id)
SELECT m.marca_id, a.amenidad_id FROM marca m CROSS JOIN amenidad a
WHERE m.nombre = 'ADO' AND a.nombre = 'Wifi' ON CONFLICT (marca_id, amenidad_id) DO NOTHING;

COMMIT;