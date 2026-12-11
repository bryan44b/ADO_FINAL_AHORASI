-- =====================================================================
-- BD ADO | Datos: CLIENTE (1,800,000 filas) - generador M2 determinista
-- Nombre de cada cliente = funcion de su id (m2_comun.sql, dominio 'C'); el
-- correo incluye el id, asi que es unico. Celular de 10 digitos con LADA real.
-- Idempotente: ON CONFLICT (cliente_id) DO NOTHING.
-- =====================================================================

\set ON_ERROR_STOP on
\ir m2_comun.sql

BEGIN;

INSERT INTO cliente (cliente_id, correo, numero_celular)
SELECT g,
       CASE pg_temp.m2_u('Cf' || g, 4)
           WHEN 0 THEN x.n || '.' || x.p || g || '@gmail.com'
           WHEN 1 THEN x.n || '_' || x.p || '_' || x.m || g || '@hotmail.com'
           WHEN 2 THEN x.p || '.' || x.n || g || '@outlook.com'
           ELSE x.n || left(x.p, 1) || left(x.m, 1) || g || '@yahoo.com.mx'
       END,
       x.lada || lpad((((pg_temp.m2_h('Cc' || g) % x.modulo) + x.modulo) % x.modulo)::text,
                      10 - length(x.lada), '0')
FROM generate_series(1, 1800000) g
CROSS JOIN LATERAL (
    SELECT pg_temp.m2_ascii(pg_temp.m2_pnom('C', g)) AS n,
           pg_temp.m2_ascii(pg_temp.m2_pap('C', g))  AS p,
           pg_temp.m2_ascii(pg_temp.m2_pam('C', g))  AS m,
           l.lada,
           CASE length(l.lada) WHEN 2 THEN 100000000::bigint ELSE 10000000::bigint END AS modulo
    FROM (SELECT (ARRAY['55','33','81','222','229','999','998','951','961','442',
                        '477','614','664','667','744','722','771','921','993','981'])
                 [1 + pg_temp.m2_u('Cl' || g, 20)] AS lada) l
) x
ORDER BY g
ON CONFLICT (cliente_id) DO NOTHING;

SELECT setval(pg_get_serial_sequence('cliente', 'cliente_id'),
              COALESCE((SELECT max(cliente_id) FROM cliente), 1));

COMMIT;

ANALYZE cliente;
