-- Permissões granulares por usuário (aditivo, idempotente).
-- Coluna nova: public.profiles.permissions (jsonb), chaves em src/lib/user-permissions.ts.
-- Padrões do backfill:
--   Dono (Douglas / role Master) -> todas as permissões;
--   Admin (ex.: Cássia)          -> tudo, EXCETO excluir registros (só o dono exclui);
--   Colaborador (User)           -> nada de especial; finance_access espelha canViewFinance legada.

alter table public.profiles
  add column if not exists permissions jsonb not null default '{}'::jsonb;

-- 1) Dono: e-mail do Douglas ou role Master -> todas as permissões.
update public.profiles
   set permissions = jsonb_build_object(
     'delete_records', true,
     'manage_users', true,
     'manage_integrations', true,
     'finance_access', true,
     'edit_others_records', true,
     'complete_others_tasks', true
   )
 where permissions = '{}'::jsonb
   and (
     lower(coalesce(email, '')) in ('advdouglaspsantos@gmail.com', 'dowspaulo@gmail.com')
     or lower(role::text) = 'master'
   );

-- 2) Demais admins: tudo, menos excluir registros (exclusivo do dono).
update public.profiles
   set permissions = jsonb_build_object(
     'delete_records', false,
     'manage_users', true,
     'manage_integrations', true,
     'finance_access', true,
     'edit_others_records', true,
     'complete_others_tasks', true
   )
 where permissions = '{}'::jsonb
   and lower(role::text) in ('admin', 'adm');

-- 3) Colaboradores: conjunto básico; finance_access espelha a coluna legada canViewFinance.
update public.profiles
   set permissions = jsonb_build_object(
     'delete_records', false,
     'manage_users', false,
     'manage_integrations', false,
     'finance_access', coalesce("canViewFinance", false),
     'edit_others_records', false,
     'complete_others_tasks', false
   )
 where permissions = '{}'::jsonb;
