-- M1C: genera disponibilidad por asiento y tramo de la ruta de cada corrida.
-- La asignacion libre/ocupada usa hash de (corrida_id, numero_asiento) y es
-- coherente en todos los tramos de cada plaza.
-- Los ocupados se precargan como bloqueados (no vendidos sin boleto).
-- Reejecutable: la clave (asiento_id, tramo_id) evita duplicados.
-- Uso: psql -X -v ON_ERROR_STOP=1 -d ado_terminada -f disponibilidad.sql

\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

DO $m1c$
DECLARE
    v_batch_size   INTEGER := 10000;
    v_min_id       INTEGER;
    v_max_id       INTEGER;
    v_from_id      INTEGER;
    v_to_id        INTEGER;
    v_total_rows   BIGINT;
    v_inserted     BIGINT;
    v_total        BIGINT := 0;
    v_started_at   TIMESTAMP;
BEGIN
    IF to_regclass('pg_temp.m1c_corrida_filas') IS NOT NULL THEN
        DROP TABLE pg_temp.m1c_corrida_filas;
    END IF;
    CREATE TEMP TABLE m1c_corrida_filas ON COMMIT DROP AS
    SELECT corrida_id, n_tramos, n_filas
    FROM (
        SELECT co.corrida_id,
               count(t.tramo_id)::BIGINT AS n_tramos,
               (au.numero_asientos::BIGINT * count(t.tramo_id))::BIGINT AS n_filas
        FROM corrida co
        JOIN autobus au ON au.autobus_id = co.autobus_id
        JOIN tramo t ON t.ruta_id = co.ruta_id
        GROUP BY co.corrida_id, au.numero_asientos
    ) q;

    CREATE UNIQUE INDEX ON m1c_corrida_filas (corrida_id);
    ANALYZE m1c_corrida_filas;

    SELECT COALESCE(sum(n_filas), 0),
           min(corrida_id),
           max(corrida_id)
      INTO v_total_rows, v_min_id, v_max_id
      FROM m1c_corrida_filas;

    IF v_min_id IS NOT NULL THEN
        v_from_id := v_min_id;
        WHILE v_from_id <= v_max_id LOOP
            v_to_id := v_from_id + v_batch_size;
            v_started_at := clock_timestamp();

            WITH plazas AS (
                SELECT a.asiento_id,
                       a.corrida_id,
                       mod(
                           hashtextextended(
                               a.corrida_id::TEXT || ':' || a.numero_asiento,
                               0
                           ),
                           5
                       ) = 0 AS es_libre
                FROM asiento a
                JOIN m1c_corrida_filas cf USING (corrida_id)
                WHERE a.corrida_id >= v_from_id
                  AND a.corrida_id < v_to_id
            ),
            tramos AS (
                SELECT p.asiento_id,
                       p.corrida_id,
                       p.es_libre,
                       t.tramo_id
                FROM plazas p
                JOIN corrida co ON co.corrida_id = p.corrida_id
                JOIN tramo t ON t.ruta_id = co.ruta_id
            )
            INSERT INTO disponibilidad
                (asiento_id, tramo_id, estado, bloqueo_expira)
            SELECT asiento_id,
                   tramo_id,
                   CASE WHEN es_libre THEN 'libre' ELSE 'bloqueado' END,
                   CASE WHEN es_libre THEN NULL
                        ELSE TIMESTAMP '2027-03-01 00:00:00' END
            FROM tramos
            ORDER BY corrida_id, asiento_id, tramo_id
            ON CONFLICT (asiento_id, tramo_id) DO NOTHING;

            GET DIAGNOSTICS v_inserted = ROW_COUNT;
            v_total := v_total + v_inserted;
            RAISE NOTICE 'disponibilidad corrida_id [%..%): % filas; %',
                v_from_id, v_to_id, v_inserted,
                clock_timestamp() - v_started_at;

            v_from_id := v_to_id;
        END LOOP;
    END IF;

    PERFORM setval(
        pg_get_serial_sequence('disponibilidad', 'disponibilidad_id'),
        COALESCE((SELECT max(disponibilidad_id) FROM disponibilidad), 1),
        EXISTS (SELECT 1 FROM disponibilidad)
    );

    RAISE NOTICE 'disponibilidad: % insertadas; filas esperadas = %',
        v_total, v_total_rows;
END
$m1c$;

ANALYZE disponibilidad;
