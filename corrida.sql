-- =====================================================================
-- BD ADO: CORRIDA (1,032,493 registros, 2026-12-14 .. 2027-02-28, 13,409/dia)
-- Horarios, rutas y marcas reales (corrida_reales_77d). Saneado para M1B:
--   tipo_corrida = 'de_paso' en rutas multi-tramo (80,234), 'directo' en el resto
--   estado = 'programada'; anden por terminal de origen (ventana 30 min), puerta = (anden+3)/4
--   autobus activo de la misma marca, 0 traslapes, >= 1 h de limpieza y continuidad
--   de ciudad (o >= 24 h en vacio) segun 99_verificacion.sql.
-- Dividido en partes < 50 MB. Ejecutar con psql (usa \ir). Depende de: autobus.sql, ruta.sql, tramo.sql.
-- Idempotente (ON CONFLICT DO NOTHING) + setval. Generado por generar_m1b.py.
-- =====================================================================

\ir corrida_parte_01.sql
\ir corrida_parte_02.sql
\ir corrida_parte_03.sql

SELECT setval(pg_get_serial_sequence('corrida', 'corrida_id'), COALESCE((SELECT MAX(corrida_id) FROM corrida), 1));
