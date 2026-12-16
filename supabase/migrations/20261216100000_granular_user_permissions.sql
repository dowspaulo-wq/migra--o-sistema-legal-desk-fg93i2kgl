-- Permissões granulares por usuário (aditivo: não altera policies existentes).
-- Cada chave é um toggle da tela Usuários & Permissões.
-- Usuários existentes recebem o conjunto padrão do seu perfil:
--   Admin/Master -> todas as permissões; demais (Colaborador) -> só as básicas.
-- O acesso ao Financeiro do Colaborador vem da coluna legada "canViewFinance" somente
-- se ela existir (checado em information_schema para não quebrar o apply).

alter table public.profiles
  add column if not exists permissions jsonb not null default '{}'::jsonb;

-- Backfill Admin/Master: só para quem ainda não tem permissões gravadas (idempotente).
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

-- Backfill demais perfis (Colaborador).
do $$
begin
  if exists (
    select 1
      from information_schema.columns
     where table_schema = 'public'
       and table_name = 'profiles'
       and column_name = 'canViewFinance'
  ) then
    execute $q$
      update public.profiles
         set permissions = jsonb_build_object(
           'delete_records', false,
           'manage_users', false,
           'manage_integrations', false,
           'finance_access', coalesce("canViewFinance", false),
           'edit_others_records', false,
           'complete_others_tasks', false
         )
       where permissions = '{}'::jsonb
    $q$;
  else
    update public.profiles
       set permissions = jsonb_build_object(
         'delete_records', false,
         'manage_users', false,
         'manage_integrations', false,
         'finance_access', false,
         'edit_others_records', false,
         'complete_others_tasks', false
       )
     where permissions = '{}'::jsonb;
  end if;
end $$;
