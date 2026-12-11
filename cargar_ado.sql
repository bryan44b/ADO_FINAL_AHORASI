-- #####################################################################
-- cargar_ado.sql - SCRIPT MAESTRO DE CARGA de ado_terminada (PostgreSQL 18)
-- Etapas:
--   1 Esquema (00_ado_database.sql) + 8 catalogos
--   2 Red, flota y horarios: ruta, tramo, tarifa, autobus, corrida
--   3 Inventario: asiento (~43.36 M), disponibilidad (~55.51 M)
--   4 Personal y clientes: empleado, conductor, corrida_conductor,
--     cliente, cuenta, saldo_max
--   5 Datos fiscales: contribuyente, factura
--   6 Preventa: carrito_reservacion, detalle_carrito, detalle_disponibilidad
--     (+ estado final de disponibilidad), pago, boleto, cancelacion,
--     detalle_saldo_max (+ saldo final de saldo_max)
--   7 98_triggers.sql (4 triggers, DESPUES de la carga masiva) y
--     99_verificacion.sql
--
-- Idempotente: si el esquema ya existe NO se borra (00_ado_database.sql
-- solo se ejecuta si falta la tabla corrida o con -v recrear=1); todos los
-- scripts de datos usan ON CONFLICT DO NOTHING y los pasos caros que ya
-- estan completos (asiento, disponibilidad, tablas M2) se omiten.
--
-- Uso (la contrasena SOLO por PGPASSWORD o cargar_ado.ps1 -Password):
--   psql -X -v ON_ERROR_STOP=1 -h localhost -p 5432 -U postgres -d ado_terminada -f cargar_ado.sql
--   ... -v recrear=1            borra y recrea el esquema (carga completa, ~1.5 h)
--   ... -v skip_verificacion=1  no ejecuta 99_verificacion.sql
-- #####################################################################

\set ON_ERROR_STOP on
\encoding UTF8
SET client_encoding = 'UTF8';
\timing off

\if :{?recrear}
\else
    \set recrear 0
\endif
\if :{?skip_verificacion}
\else
    \set skip_verificacion 0
\endif

SELECT (to_regclass('public.corrida') IS NULL OR :'recrear' = '1') AS crear_esquema \gset

\if :crear_esquema
    \echo '=== [1/7] Creando esquema (00_ado_database.sql: 30 tablas, vista, indices) ==='
    \ir 00_ado_database.sql
\else
    \echo '=== [1/7] Esquema existente: se conserva (use -v recrear=1 para recrearlo) ==='
\endif

\echo '=== [1/7] Catalogos ==='
\ir estado.sql
\ir ciudad.sql
\ir terminal.sql
\ir marca.sql
\ir amenidad.sql
\ir marca_amenidad.sql
\ir tipo_tarifa.sql
\ir categoria_pasajero.sql

\echo '=== [2/7] Rutas, tramos, tarifas, flota y corridas ==='
\ir ruta.sql
\ir tramo.sql
\ir tarifa.sql
\ir autobus.sql
\ir corrida.sql

\echo '=== [3/7] Asientos y disponibilidad ==='
SELECT (SELECT count(*) FROM asiento) > 0
   AND (SELECT count(*) FROM asiento) = (SELECT coalesce(sum(ab.numero_asientos), 0)
                                           FROM corrida c JOIN autobus ab USING (autobus_id)) AS asiento_completo \gset
\if :asiento_completo
    \echo '    asiento: ya completo, se omite'
\else
    \ir asiento.sql
\endif
SELECT (SELECT count(*) FROM disponibilidad) > 0
   AND (SELECT count(*) FROM disponibilidad) =
       (SELECT coalesce(sum(ab.numero_asientos::bigint * rt.n), 0)
          FROM corrida c
          JOIN autobus ab USING (autobus_id)
          JOIN (SELECT ruta_id, count(*) AS n FROM tramo GROUP BY ruta_id) rt USING (ruta_id)) AS disp_completa \gset
\if :disp_completa
    \echo '    disponibilidad: ya completa, se omite'
\else
    \ir disponibilidad.sql
\endif

\echo '=== [4/7] Personal, conductores, clientes, cuentas y monederos ==='
SELECT (SELECT count(*) FROM empleado) = 1500000 AS hecho \gset
\if :hecho
    \echo '    empleado: ya cargado'
\else
    \ir empleado.sql
\endif
SELECT (SELECT count(*) FROM conductor) = 1000000 AS hecho \gset
\if :hecho
    \echo '    conductor: ya cargado'
\else
    \ir conductor.sql
\endif
SELECT (SELECT count(*) FROM corrida_conductor) = 1495571 AS hecho \gset
\if :hecho
    \echo '    corrida_conductor: ya cargado'
\else
    \ir corrida_conductor.sql
\endif
SELECT (SELECT count(*) FROM cliente) = 1800000 AS hecho \gset
\if :hecho
    \echo '    cliente: ya cargado'
\else
    \ir cliente.sql
\endif
SELECT (SELECT count(*) FROM cuenta) = 1400000 AS hecho \gset
\if :hecho
    \echo '    cuenta: ya cargado'
\else
    \ir cuenta.sql
\endif
SELECT (SELECT count(*) FROM saldo_max) = 1000000 AS hecho \gset
\if :hecho
    \echo '    saldo_max: ya cargado'
\else
    \ir saldo_max.sql
\endif

\echo '=== [5/7] Contribuyentes y facturas ==='
SELECT (SELECT count(*) FROM contribuyente) = 1050000 AS hecho \gset
\if :hecho
    \echo '    contribuyente: ya cargado'
\else
    \ir contribuyente.sql
\endif
SELECT (SELECT count(*) FROM factura) = 1000000 AS hecho \gset
\if :hecho
    \echo '    factura: ya cargado'
\else
    \ir factura.sql
\endif

\echo '=== [6/7] Preventa: carritos, detalles, asientos, pagos, boletos, cancelaciones y saldo Max ==='
-- detalle_saldo_max es el ultimo paso de la etapa: si ya tiene filas, la etapa termino.
SELECT (SELECT count(*) FROM detalle_saldo_max) > 0 AS hecho \gset
\if :hecho
    \echo '    etapa 6: ya cargada, se omite'
\else
    \ir carrito_reservacion.sql
    \ir detalle_carrito.sql
    \ir detalle_disponibilidad.sql
    \ir pago.sql
    \ir boleto.sql
    \ir cancelacion.sql
    \ir detalle_saldo_max.sql
\endif

\echo '=== [7/7] Triggers (98_triggers.sql) ==='
\ir 98_triggers.sql

\if :skip_verificacion
    \echo '=== [7/7] Verificacion omitida (-v skip_verificacion=1) ==='
\else
    \echo '=== [7/7] Verificacion integral (99_verificacion.sql) ==='
    \ir 99_verificacion.sql
\endif

\echo '=== cargar_ado.sql terminado ==='
