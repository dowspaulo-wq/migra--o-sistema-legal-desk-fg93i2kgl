-- Permissões granulares por usuário (aditivo, idempotente).
-- Coluna nova: public.profiles.permissions (jsonb), chaves em src/lib/user-permissions.ts.
-- Padrões do backfill:
--   Dono (Douglas / role Master) -> todas as permissões;
--   Admin (ex.: Cássia)          -> tudo, EXCETO excluir registros (só o dono exclui);
--   Colaborador (User)           -> nada de especial; finance_access espelha canViewFinance legada.
--
-- ATENÇÃO: a coluna legada de perfis foi criada COM ASPAS e camelCase ("canViewFinance"),
-- então todo identificador no SQL TEM que estar com aspas e o casing exato — uma referência
-- sem aspas (new.canViewFinance) é dobrada pelo Postgres para canviewfinance e falha com 42703.
-- O trigger trg_guard_profile_role (fn_guard_profile_role) já foi criado com esse defeito,
-- então ele é recriado AQUI com aspas e derrubado durante o backfill.

alter table public.profiles
  add column if not exists permissions jsonb not null default '{}'::jsonb;

-- 0) Corrigir o guard existente: recria fn_guard_profile_role referenciando "canViewFinance"
--    com aspas (o trigger é derrubado antes do backfill e recriado no final da migration).
create or replace function public.fn_guard_profile_role()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
begin
  if not coalesce(public.fn_is_master(), false) then
    if new.role is distinct from old.role then
      raise exception 'Apenas o nível Master pode alterar níveis de usuário.'
        using errcode = '42501';
    end if;
    if new."is_active" is distinct from old."is_active"
      or new."canViewFinance" is distinct from old."canViewFinance" then
      raise exception 'Apenas o nível Master pode alterar permissões de usuário.'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_guard_profile_role on public.profiles;

-- 1) Dono: e-mail do Douglas, id conhecido ou role Master -> todas as permissões.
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
     or id = '6501af65-cd6c-43c3-958a-3091ce93ba78'::uuid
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

-- 3) Colaboradores: conjunto básico; finance_access espelha a coluna legada "canViewFinance".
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

-- Recria o guard (função corrigida com aspas + trigger), idempotente.
create or replace trigger trg_guard_profile_role
  before update on public.profiles
  for each row
  execute function public.fn_guard_profile_role();

-- 4) Defaults na criação de usuário: colaborador nasce sem permissões especiais;
--    finance_access espelha a "canViewFinance" enviada no metadata do cadastro.
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
begin
  -- Idempotente: se o profile já existe (condição de corrida), não faz nada.
  if exists (select 1 from public.profiles where id = new.id) then
    return null;
  end if;

  insert into public.profiles (id, email, name, role, "canViewFinance", color, is_active, permissions)
  values (
    new.id,
    new.email,
    coalesce(new.raw_user_meta_data->>'name', 'Usuário'),
    coalesce(new.raw_user_meta_data->>'role', 'User'),
    coalesce((new.raw_user_meta_data->>'canViewFinance')::boolean, false),
    coalesce(new.raw_user_meta_data->>'color', '#3b82f6'),
    coalesce((new.raw_user_meta_data->>'is_active')::boolean, true),
    jsonb_build_object(
      'delete_records', false,
      'manage_users', false,
      'manage_integrations', false,
      'finance_access', coalesce((new.raw_user_meta_data->>'canViewFinance')::boolean, false),
      'edit_others_records', false,
      'complete_others_tasks', false
    )
  );
  return new;
end;
$function$;

revoke all on function public.handle_new_user() from public;
grant execute on function public.handle_new_user() to supabase_auth_admin, service_role, authenticated, anon;
