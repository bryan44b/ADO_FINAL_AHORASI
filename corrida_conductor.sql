-- =====================================================================
-- BD ADO | Datos: CORRIDA_CONDUCTOR (1,495,571 filas) - generador M2
-- 1 titular por corrida (1,032,493) + 1 relevo en las 463,078 corridas de
-- mas de 300 min (NOM-087). Cada conductor pertenece a la terminal de origen
-- de sus corridas. Reparto en m2_plan_personal.sql: un conductor maneja a lo
-- sumo 2 corridas de su terminal separadas ~38 dias, por lo que no hay
-- traslapes y el descanso entre corridas supera las 8 h.
-- Idempotente: ON CONFLICT (corrida_id, empleado_id) DO NOTHING.
-- Depende de: corrida, tramo, conductor.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_personal.sql

BEGIN;

INSERT INTO corrida_conductor (corrida_id, empleado_id, rol)
SELECT a.corrida_id,
       t.off_t + CASE WHEN a.k <= t.h_t THEN a.k
                      WHEN a.k <= t.h_t + t.p_t THEN a.k - t.h_t
                      ELSE a.k - t.p_t END,
       a.rol
FROM m2_asig a
JOIN m2_term t USING (terminal_id)
ORDER BY a.corrida_id, a.rol DESC
ON CONFLICT (corrida_id, empleado_id) DO NOTHING;

COMMIT;

ANALYZE corrida_conductor;
