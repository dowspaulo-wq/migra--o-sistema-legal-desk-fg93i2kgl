-- Permissões granulares por usuário (aditivo: não altera policies existentes).
-- Cada chave é um toggle da tela Usuários & Permissões.
-- Usuários existentes recebem o conjunto padrão do seu perfil:
--   Admin/Master -> todas as permissões; demais (Colaborador) -> só as básicas.

alter table public.profiles
  add column if not exists permissions jsonb not null default '{}'::jsonb;

-- Backfill: só para quem ainda não tem permissões gravadas (idempotente).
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
   and lower(role::text) in ('admin', 'master');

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
