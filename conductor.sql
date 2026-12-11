-- =====================================================================
-- BD ADO | Datos: CONDUCTOR (1,000,000 filas) - generador M2 determinista
-- 1:1 con empleado.tipo_empleado = 'conductor'.
-- numero_licencia = estado.codigo_estado || lpad(empleado_id, 7, '0').
-- Licencias vigentes al menos hasta 2027-03-01 (cubren toda la temporada).
-- Estados: los que tienen corridas asignadas quedan 'asignado' / 'disponible'
-- / 'descanso'; los que no tienen corridas 'disponible' / 'descanso' /
-- 'inactivo'. Nunca 'en_ruta' (todas las corridas estan 'programada').
-- Idempotente: ON CONFLICT (empleado_id) DO NOTHING.
-- Depende de: empleado (y el mismo plan m2_plan_personal.sql).
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_personal.sql

BEGIN;

INSERT INTO conductor (empleado_id, numero_licencia, vencimiento_licencia, estado_actual)
SELECT e.empleado_id,
       es.codigo_estado || lpad(e.empleado_id::text, 7, '0'),
       DATE '2027-03-01' + pg_temp.m2_u('Lv' || e.empleado_id, 1826),
       CASE WHEN e.empleado_id - t.off_t <= t.d_t THEN
                CASE WHEN pg_temp.m2_u('Le' || e.empleado_id, 100) < 85 THEN 'asignado'
                     WHEN pg_temp.m2_u('Le' || e.empleado_id, 100) < 95 THEN 'disponible'
                     ELSE 'descanso' END
            ELSE
                CASE WHEN pg_temp.m2_u('Le' || e.empleado_id, 100) < 50 THEN 'disponible'
                     WHEN pg_temp.m2_u('Le' || e.empleado_id, 100) < 80 THEN 'descanso'
                     ELSE 'inactivo' END
       END
FROM empleado e
JOIN m2_term t ON t.terminal_id = e.terminal_id
JOIN terminal te ON te.terminal_id = e.terminal_id
JOIN ciudad ci ON ci.ciudad_id = te.ciudad_id
JOIN estado es ON es.estado_id = ci.estado_id
WHERE e.tipo_empleado = 'conductor'
ORDER BY e.empleado_id
ON CONFLICT (empleado_id) DO NOTHING;

COMMIT;

ANALYZE conductor;
