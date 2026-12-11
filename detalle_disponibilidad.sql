-- =====================================================================
-- BD ADO | Datos: DETALLE_DISPONIBILIDAD (~2.2 M filas) + estado final de
-- DISPONIBILIDAD - generador M2
-- Un asiento y sus tramos contiguos (sec_ini..sec_fin) por cada detalle que
-- ocupa asiento en carritos pagados, pendientes y cancelados, y en los
-- reemplazos de los cambios. Las plazas salen del pool 'bloqueado' de M1C.
-- Despues se fija el estado de esas filas de disponibilidad:
--   boleto vigente            -> 'vendido',   bloqueo_expira = NULL
--   carrito pendiente         -> 'bloqueado', bloqueo_expira = expira_en
--   boleto cancelado          -> 'libre',     bloqueo_expira = NULL
--                                (la cancelacion libera la plaza)
-- Los detalles 'cambiado' y los de carritos expirados no tienen fila aqui
-- (su plaza nunca salio del pool). Nada mas cambia en disponibilidad.
-- Durante la carga masiva se desactivan solo los triggers de usuario de esta
-- tabla (trg_bloquear_asiento exige 'libre' y estas plazas vienen del pool).
-- Idempotente: insercion con ON CONFLICT DO NOTHING y UPDATE solo de filas
-- cuyo estado difiere del objetivo; al final VACUUM ANALYZE.
-- Depende de: detalle_carrito, asiento, disponibilidad, tramo y el plan.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_plan_ventas.sql

DROP TABLE IF EXISTS pg_temp.m2_dd;
CREATE TEMP TABLE m2_dd AS
SELECT d.detalle_id, di.disponibilidad_id,
       CASE WHEN d.rol = 'P' THEN 'bloqueado'
            WHEN d.rol = 'C' THEN 'libre'
            ELSE 'vendido' END::varchar(20) AS estado_obj,
       CASE WHEN d.rol = 'P' THEN c.expira_en END AS expira_obj
FROM m2_dc d
JOIN m2_cr c ON c.r = d.r
JOIN m2_plaza p ON p.corrida_id = d.corrida_id AND p.rk = d.plaza_rk
JOIN asiento a ON a.corrida_id = d.corrida_id AND a.numero_asiento = p.numero_asiento
JOIN tramo t ON t.ruta_id = d.ruta_id AND t.secuencia BETWEEN d.sec_ini AND d.sec_fin
JOIN disponibilidad di ON di.asiento_id = a.asiento_id AND di.tramo_id = t.tramo_id
WHERE d.plaza_rk IS NOT NULL;
CREATE UNIQUE INDEX ON m2_dd (disponibilidad_id);
CREATE INDEX ON m2_dd (detalle_id);
ANALYZE m2_dd;

BEGIN;

ALTER TABLE detalle_disponibilidad DISABLE TRIGGER USER;

INSERT INTO detalle_disponibilidad (detalle_id, disponibilidad_id)
SELECT x.detalle_id, x.disponibilidad_id
FROM m2_dd x
WHERE NOT EXISTS (SELECT 1 FROM detalle_disponibilidad y
                  WHERE y.detalle_id = x.detalle_id AND y.disponibilidad_id = x.disponibilidad_id)
ORDER BY x.detalle_id, x.disponibilidad_id
ON CONFLICT (detalle_id, disponibilidad_id) DO NOTHING;

ALTER TABLE detalle_disponibilidad ENABLE TRIGGER USER;

COMMIT;

ANALYZE detalle_disponibilidad;

-- Estado final de disponibilidad, por lotes de disponibilidad_id (un COMMIT por lote).
DO $upd$
DECLARE
    v_lote   CONSTANT INTEGER := 2000000;
    v_desde  INTEGER;
    v_max    INTEGER;
    v_n      BIGINT;
    v_total  BIGINT := 0;
BEGIN
    SELECT min(disponibilidad_id), max(disponibilidad_id) INTO v_desde, v_max FROM m2_dd;
    WHILE v_desde <= v_max LOOP
        UPDATE disponibilidad d
           SET estado = x.estado_obj,
               bloqueo_expira = x.expira_obj
          FROM m2_dd x
         WHERE d.disponibilidad_id = x.disponibilidad_id
           AND x.disponibilidad_id >= v_desde
           AND x.disponibilidad_id < v_desde + v_lote
           AND (d.estado IS DISTINCT FROM x.estado_obj
                OR d.bloqueo_expira IS DISTINCT FROM x.expira_obj);
        GET DIAGNOSTICS v_n = ROW_COUNT;
        v_total := v_total + v_n;
        COMMIT;
        v_desde := v_desde + v_lote;
    END LOOP;
    RAISE NOTICE 'disponibilidad: % filas actualizadas en esta ejecucion', v_total;
END
$upd$;

VACUUM (ANALYZE) disponibilidad;
