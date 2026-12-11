-- M1C: genera un asiento por plaza de cada autobus asignado a una corrida.
-- Reejecutable: la clave (corrida_id, numero_asiento) evita duplicados.
-- Uso: psql -X -v ON_ERROR_STOP=1 -d ado_terminada -f asiento.sql

\set ON_ERROR_STOP on
SET client_encoding = 'UTF8';

DO $m1c$
DECLARE
    v_batch_size   INTEGER := 10000;
    v_min_id       INTEGER;
    v_max_id       INTEGER;
    v_from_id      INTEGER;
    v_to_id        INTEGER;
    v_started_at   TIMESTAMP;
    v_inserted     BIGINT;
    v_total        BIGINT := 0;
BEGIN
    SELECT min(corrida_id), max(corrida_id)
      INTO v_min_id, v_max_id
      FROM corrida;

    IF v_min_id IS NOT NULL THEN
        v_from_id := v_min_id;
        WHILE v_from_id <= v_max_id LOOP
            v_to_id := v_from_id + v_batch_size;
            v_started_at := clock_timestamp();

            INSERT INTO asiento (corrida_id, numero_asiento)
            SELECT co.corrida_id, plazas.numero_asiento::TEXT
            FROM corrida co
            JOIN autobus au ON au.autobus_id = co.autobus_id
            CROSS JOIN LATERAL generate_series(1, au.numero_asientos)
                AS plazas(numero_asiento)
            WHERE co.corrida_id >= v_from_id
              AND co.corrida_id < v_to_id
            ORDER BY co.corrida_id, plazas.numero_asiento
            ON CONFLICT (corrida_id, numero_asiento) DO NOTHING;

            GET DIAGNOSTICS v_inserted = ROW_COUNT;
            v_total := v_total + v_inserted;
            RAISE NOTICE 'asiento corrida_id [%..%): % filas; %',
                v_from_id, v_to_id, v_inserted,
                clock_timestamp() - v_started_at;

            v_from_id := v_to_id;
        END LOOP;
    END IF;

    PERFORM setval(
        pg_get_serial_sequence('asiento', 'asiento_id'),
        COALESCE((SELECT max(asiento_id) FROM asiento), 1),
        EXISTS (SELECT 1 FROM asiento)
    );

    RAISE NOTICE 'asiento: total insertado en esta ejecucion = %', v_total;
END
$m1c$;

ANALYZE asiento;
