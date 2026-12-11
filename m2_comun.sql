-- =====================================================================
-- m2_comun.sql - Funciones auxiliares de sesion (pg_temp) para los
-- generadores M2 (empleado ... detalle_saldo_max).
-- No crea objetos permanentes: todo vive en pg_temp y desaparece al cerrar
-- la sesion. Lo incluyen (\ir) todos los generadores M2.
-- Determinismo: todo valor "aleatorio" sale de hashtextextended(clave, 2026),
-- que es estable para una misma version/plataforma de PostgreSQL.
-- =====================================================================

SET client_encoding = 'UTF8';

-- Hash 64 bits determinista de una clave de texto.
CREATE OR REPLACE FUNCTION pg_temp.m2_h(t text) RETURNS bigint
LANGUAGE sql IMMUTABLE AS $$ SELECT hashtextextended(t, 2026) $$;

-- Entero uniforme en [0, n) a partir de una clave.
CREATE OR REPLACE FUNCTION pg_temp.m2_u(t text, n integer) RETURNS integer
LANGUAGE sql IMMUTABLE AS $$ SELECT (((hashtextextended(t, 2026) % n) + n) % n)::integer $$;

-- Nombres de pila (40 femeninos / 40 masculinos).
CREATE OR REPLACE FUNCTION pg_temp.m2_nombre(k integer, femenino boolean) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
SELECT CASE WHEN femenino THEN
  (ARRAY['María','Guadalupe','Juana','Margarita','Verónica','Leticia','Rosa','Patricia','Elizabeth','Gabriela',
         'Alejandra','Adriana','Laura','Claudia','Silvia','Sandra','Mónica','Teresa','Martha','Yolanda',
         'Fernanda','Daniela','Valeria','Sofía','Ximena','Andrea','Paola','Karla','Diana','Lucía',
         'Brenda','Lorena','Araceli','Beatriz','Carmen','Elena','Isabel','Natalia','Regina','Camila'])[1 + k % 40]
ELSE
  (ARRAY['José','Juan','Luis','Carlos','Jorge','Miguel','Francisco','Jesús','Antonio','Alejandro',
         'Pedro','Ricardo','Manuel','Fernando','Roberto','Eduardo','Javier','Daniel','Arturo','Sergio',
         'Raúl','Enrique','Mario','Héctor','Óscar','Rafael','Martín','Alberto','Diego','Andrés',
         'Emiliano','Santiago','Mateo','Sebastián','Leonardo','Gerardo','Hugo','Iván','Rodrigo','Tomás'])[1 + k % 40]
END $$;

-- Apellidos (60).
CREATE OR REPLACE FUNCTION pg_temp.m2_apellido(k integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
SELECT (ARRAY['Hernández','García','Martínez','López','González','Pérez','Rodríguez','Sánchez','Ramírez','Cruz',
              'Flores','Gómez','Morales','Vázquez','Reyes','Jiménez','Torres','Díaz','Gutiérrez','Ruiz',
              'Mendoza','Aguilar','Ortiz','Moreno','Castillo','Romero','Álvarez','Méndez','Chávez','Rivera',
              'Juárez','Ramos','Domínguez','Herrera','Medina','Castro','Vargas','Guzmán','Velázquez','Muñoz',
              'Rojas','Contreras','Salazar','Luna','Ortega','Santiago','Guerrero','Estrada','Bautista','Cortés',
              'Soto','Alvarado','Espinoza','Lara','Ávila','Ríos','Cervantes','Silva','Delgado','Vega'])[1 + k % 60] $$;

-- Quita acentos y pasa a minusculas (para correos).
CREATE OR REPLACE FUNCTION pg_temp.m2_ascii(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT lower(translate(t, 'ÁÉÍÓÚÜÑáéíóúüñ', 'AEIOUUNaeiouun')) $$;

-- Persona determinista por (dominio, id): genero, nombre y apellidos.
CREATE OR REPLACE FUNCTION pg_temp.m2_fem(dom text, id integer) RETURNS boolean
LANGUAGE sql IMMUTABLE AS $$ SELECT pg_temp.m2_u(dom || 'g' || id, 2) = 0 $$;
CREATE OR REPLACE FUNCTION pg_temp.m2_pnom(dom text, id integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT pg_temp.m2_nombre(pg_temp.m2_u(dom || 'n' || id, 40), pg_temp.m2_fem(dom, id)) $$;
CREATE OR REPLACE FUNCTION pg_temp.m2_pap(dom text, id integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT pg_temp.m2_apellido(pg_temp.m2_u(dom || 'p' || id, 60)) $$;
CREATE OR REPLACE FUNCTION pg_temp.m2_pam(dom text, id integer) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT pg_temp.m2_apellido(pg_temp.m2_u(dom || 'm' || id, 60)) $$;

-- Pseudo-hash estilo bcrypt (no es una contrasena real).
CREATE OR REPLACE FUNCTION pg_temp.m2_bcrypt(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$ SELECT '$2b$10$' || substr(md5(t) || md5('x' || t), 1, 53) $$;
