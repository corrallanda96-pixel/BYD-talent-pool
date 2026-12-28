# BYD México · Talent Pool ATS

- `index.html`: la aplicación completa. La conexión a Supabase está en `SCS_CLOUD` (URL y clave pública).
- `supabase/01_setup.sql`: tablas, permisos, historial diario y almacenamiento de CV. Se corre una vez en el proyecto de BYD.
- `supabase/02_equipo.sql`: alta del equipo. Se corre después de crear a las personas en Authentication.

Este repositorio es público: no subas correos reales, contraseñas, la clave `service_role` ni datos de candidatos.
