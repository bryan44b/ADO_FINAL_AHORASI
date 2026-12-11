-- =====================================================================
-- m2_plan_personal.sql - Plan determinista de personal (tablas pg_temp).
-- Lo incluyen empleado.sql, conductor.sql y corrida_conductor.sql; si el plan
-- ya existe en la sesion no se recalcula.
--
-- m2_asig : una fila por asignacion requerida (1 titular por corrida + 1 relevo
--           en corridas de mas de 300 min, NOM-087), con su terminal de origen
--           y su rango k (orden de salida dentro de la terminal).
-- m2_term : por cada una de las 219 terminales activas (origen o destino de
--           algun tramo): conductores con asignacion (d_t), conductores sin
--           asignacion (idle_t), otro personal (o_t) y el desplazamiento de
--           empleado_id del bloque de la terminal.
--
-- Regla de reparto de conductores (0 traslapes, descanso >= 8 h): en cada
-- terminal con n_t asignaciones, h_t = ceil(n_t/2) y p_t = floor(0.345*n_t).
-- La asignacion k <= h_t usa al conductor k; la asignacion h_t+k (k <= p_t)
-- reutiliza al conductor k (unos 38 dias despues, muy por encima de la
-- duracion maxima de 1,385 min + 8 h); el resto usa conductores nuevos.
-- Totales: empleado = 1,500,000 (1,000,000 conductores + 500,000 otros).
-- =====================================================================

\ir m2_comun.sql

DO $plan$
BEGIN
    IF to_regclass('pg_temp.m2_term') IS NOT NULL THEN
        RETURN;
    END IF;

    CREATE TEMP TABLE m2_asig AS
    WITH rm AS (
        SELECT ruta_id, max(min_llegada) - min(min_salida) AS dur
        FROM tramo GROUP BY ruta_id
    ),
    orig AS (
        SELECT ruta_id, terminal_origen_id AS terminal_id FROM tramo WHERE secuencia = 1
    ),
    a AS (
        SELECT c.corrida_id, o.terminal_id, c.fecha_hora_salida, r.rol
        FROM corrida c
        JOIN rm USING (ruta_id)
        JOIN orig o USING (ruta_id)
        CROSS JOIN (VALUES ('titular'::varchar(20)), ('relevo'::varchar(20))) r(rol)
        WHERE r.rol = 'titular' OR rm.dur > 300
    )
    SELECT a.corrida_id, a.terminal_id, a.rol,
           row_number() OVER (PARTITION BY a.terminal_id
                              ORDER BY a.fecha_hora_salida, a.corrida_id, a.rol DESC)::integer AS k
    FROM a;

    CREATE TEMP TABLE m2_term AS
    WITH act AS (
        SELECT terminal_id, sum(n)::numeric AS a
        FROM (
            SELECT t.terminal_origen_id AS terminal_id, count(*) AS n
            FROM corrida c JOIN tramo t USING (ruta_id) GROUP BY 1
            UNION ALL
            SELECT t.terminal_destino_id, count(*)
            FROM corrida c JOIN tramo t USING (ruta_id) GROUP BY 1
        ) x
        GROUP BY terminal_id
    ),
    nt AS (SELECT terminal_id, count(*)::integer AS n_t FROM m2_asig GROUP BY terminal_id),
    b AS (
        SELECT act.terminal_id, act.a, coalesce(nt.n_t, 0) AS n_t
        FROM act LEFT JOIN nt USING (terminal_id)
    ),
    c AS (
        SELECT b.*, floor(n_t * 0.345)::integer AS p_t, ((n_t + 1) / 2)::integer AS h_t
        FROM b
    ),
    d AS (
        SELECT c.*, (n_t - p_t) AS d_t,
               sum(a) OVER () AS sa,
               sum(n_t - p_t) OVER () AS sd
        FROM c
    ),
    e AS (
        SELECT d.*,
               floor((1000000 - sd) * a / sa)::integer AS idle0,
               greatest(5, floor(500000 * a / sa))::integer AS o0
        FROM d
    ),
    f AS (
        SELECT e.*, sum(idle0) OVER () AS si, sum(o0) OVER () AS so FROM e
    ),
    g AS (
        SELECT terminal_id, n_t, p_t, h_t, d_t,
               idle0 + CASE WHEN terminal_id = 1 THEN (1000000 - sd - si)::integer ELSE 0 END AS idle_t,
               o0 + CASE WHEN terminal_id = 1 THEN (500000 - so)::integer ELSE 0 END AS o_t
        FROM f
    )
    SELECT g.*,
           (coalesce(sum(d_t + idle_t + o_t) OVER (ORDER BY terminal_id
                                                   ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0))::integer AS off_t
    FROM g;

    CREATE UNIQUE INDEX ON m2_term (terminal_id);
    ANALYZE m2_asig;
    ANALYZE m2_term;

    IF (SELECT count(*) FROM m2_term) <> 219
       OR (SELECT sum(d_t + idle_t) FROM m2_term) <> 1000000
       OR (SELECT sum(o_t) FROM m2_term) <> 500000
       OR (SELECT min(idle_t) FROM m2_term) < 0
       OR NOT EXISTS (SELECT 1 FROM m2_term WHERE terminal_id = 1)
       OR (SELECT count(*) FROM m2_asig) <> 1495571 THEN
        RAISE EXCEPTION 'm2_plan_personal: plan inconsistente (terminales=%, conductores=%, otros=%, asignaciones=%)',
            (SELECT count(*) FROM m2_term), (SELECT sum(d_t + idle_t) FROM m2_term),
            (SELECT sum(o_t) FROM m2_term), (SELECT count(*) FROM m2_asig);
    END IF;
END
$plan$;
