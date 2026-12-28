-- Alta del equipo. Correr DESPUÉS de 01_setup.sql.
-- 1. En Supabase: Authentication > Users > Add user, una vez por persona, con "Auto confirm user".
-- 2. Cambia los tres correos de abajo por los mismos con los que creaste a cada persona.
-- No subas a GitHub la copia con los correos reales.
insert into public.team_members (user_id, full_name, role)
select u.id, v.full_name, 'admin'
  from auth.users u
  join (values
    ('CORREO_DE_ANDREA',    'Andrea'),
    ('CORREO_DE_JAQUELINE', 'Jaqueline'),
    ('CORREO_DE_ERIKA',     'Erika')
  ) as v(email, full_name) on lower(u.email) = lower(v.email)
on conflict (user_id) do update set full_name = excluded.full_name;

-- Deben salir las tres personas. Si falta alguien, su correo no coincide con el de Authentication.
select tm.full_name, u.email, tm.role
  from public.team_members tm join auth.users u on u.id = tm.user_id order by 1;
