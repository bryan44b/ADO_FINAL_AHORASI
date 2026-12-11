-- =====================================================================
-- BD ADO | Datos: EMPLEADO (1,500,000 filas) - generador M2 determinista
-- Personal de las 219 terminales activas, proporcional a su actividad
-- (paradas de corridas). Por terminal: primero sus conductores (ver
-- m2_plan_personal.sql) y despues taquilleros, mecanicos, administrativos y
-- supervisores. Las 175 terminales sin tramos no tienen personal.
-- Idempotente: ON CONFLICT (empleado_id) DO NOTHING.
-- Depende de: terminal, tramo, corrida.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_personal.sql

BEGIN;

INSERT INTO empleado (empleado_id, nombre, apellido_paterno, apellido_materno, tipo_empleado, terminal_id)
SELECT e.empleado_id,
       pg_temp.m2_pnom('E', e.empleado_id),
       pg_temp.m2_pap('E', e.empleado_id),
       CASE WHEN pg_temp.m2_u('Esm' || e.empleado_id, 100) < 3 THEN NULL
            ELSE pg_temp.m2_pam('E', e.empleado_id) END,
       CASE WHEN e.loc <= t.d_t + t.idle_t THEN 'conductor'
            ELSE CASE WHEN pg_temp.m2_u('Et' || e.empleado_id, 100) < 40 THEN 'taquillero'
                      WHEN pg_temp.m2_u('Et' || e.empleado_id, 100) < 70 THEN 'mecanico'
                      WHEN pg_temp.m2_u('Et' || e.empleado_id, 100) < 88 THEN 'administrativo'
                      ELSE 'supervisor' END
       END,
       t.terminal_id
FROM m2_term t
CROSS JOIN LATERAL (
    SELECT g AS loc, t.off_t + g AS empleado_id
    FROM generate_series(1, t.d_t + t.idle_t + t.o_t) g
) e
ORDER BY e.empleado_id
ON CONFLICT (empleado_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('empleado', 'empleado_id'),
              COALESCE((SELECT max(empleado_id) FROM empleado), 1));

COMMIT;

ANALYZE empleado;
