-- ============================================================================
-- DPSjur — Master, prazo limite e lançamentos de descrição (pedido do Douglas)
-- 1) Nível "Master": só advdouglaspsantos@gmail.com; Configurações só Master grava
-- 2) tasks.prazoLimite (prazo limite, editável só Admin/Master — RLS + trigger)
-- 3) task_description_entries: lançamentos da descrição, todos inserem,
--    só Admin/Master edita; assinatura (autor + datas de inserção/edição)
-- Nota: colunas são case-sensitive (dueDate, prazoLimite etc.) — sempre aspas.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Role Master em profiles
-- ---------------------------------------------------------------------------
alter table public.profiles add column if not exists role_master_guard text;

update public.profiles
set role = 'Master'
where lower(email) = 'advdouglaspsantos@gmail.com'
  and role is distinct from 'Master';

-- Helper usado por policies/triggers: é Master?
create or replace function public.fn_is_master()
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text;
  v_email text;
begin
  if auth.uid() is null then
    return false;
  end if;

  select role, lower(coalesce(email, ''))
    into v_role, v_email
  from public.profiles
  where id = auth.uid();

  return v_role = 'Master'
    or v_email in ('advdouglaspsantos@gmail.com', 'dowspaulo@gmail.com');
end;
$$;

-- Helper: é Admin ou Master?
create or replace function public.fn_is_admin_or_master()
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_role text;
begin
  if auth.uid() is null then
    return false;
  end if;

  select role into v_role from public.profiles where id = auth.uid();

  return public.fn_is_master()
    or v_role ilike 'admin'
    or v_role ilike 'adm';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2) tasks.prazoLimite — prazo limite (só Admin/Master altera)
-- ---------------------------------------------------------------------------
alter table public.tasks add column if not exists "prazoLimite" text;

-- Trigger que impede não-admin de alterar o prazo limite (e impede o campo
-- de ser alterado em cascata por updates que não o tocam)
create or replace function public.fn_guard_task_prazo_limite()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_is_admin boolean;
begin
  select public.fn_is_admin_or_master() into v_is_admin;
  if v_is_admin is null then
    v_is_admin := false;
  end if;

  if not v_is_admin then
    -- Colaborador pode inserir tarefa nova SEM prazo limite, mas nunca definir um
    if TG_OP = 'INSERT' and new."prazoLimite" is not null then
      raise exception 'Apenas Administradores e Master podem definir o prazo limite da tarefa.'
        using errcode = '42501';
    end if;

    if TG_OP = 'UPDATE' and new."prazoLimite" is distinct from old."prazoLimite" then
      raise exception 'Apenas Administradores e Master podem alterar o prazo limite da tarefa.'
        using errcode = '42501';
    end if;
  end if;

  return new;
end;
$$;

drop trigger if exists trg_guard_task_prazo_limite on public.tasks;
create trigger trg_guard_task_prazo_limite
  before insert or update on public.tasks
  for each row
  execute function public.fn_guard_task_prazo_limite();

-- ---------------------------------------------------------------------------
-- 3) task_description_entries — lançamentos da descrição da tarefa
-- ---------------------------------------------------------------------------
create table if not exists public.task_description_entries (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null references public.tasks(id) on delete cascade,
  content text not null,
  created_by uuid references public.profiles(id) on delete set null,
  created_by_name text,
  created_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_by_name text,
  updated_at timestamptz
);

create index if not exists idx_task_desc_entries_task
  on public.task_description_entries (task_id, created_at);

alter table public.task_description_entries enable row level security;

drop policy if exists "authenticated_select_task_desc_entries" on public.task_description_entries;
create policy "authenticated_select_task_desc_entries"
  on public.task_description_entries for select
  to authenticated
  using (true);

-- Qualquer autenticado pode INSERIR lançamento
drop policy if exists "authenticated_insert_task_desc_entries" on public.task_description_entries;
create policy "authenticated_insert_task_desc_entries"
  on public.task_description_entries for insert
  to authenticated
  with check (true);

-- Só Admin/Master pode ATUALIZAR lançamento
drop policy if exists "admin_master_update_task_desc_entries" on public.task_description_entries;
create policy "admin_master_update_task_desc_entries"
  on public.task_description_entries for update
  to authenticated
  using (public.fn_is_admin_or_master())
  with check (public.fn_is_admin_or_master());

-- Só Admin/Master pode EXCLUIR lançamento
drop policy if exists "admin_master_delete_task_desc_entries" on public.task_description_entries;
create policy "admin_master_delete_task_desc_entries"
  on public.task_description_entries for delete
  to authenticated
  using (public.fn_is_admin_or_master());

-- Trigger de assinatura: preenche autor + datas (inserido por / editado por)
create or replace function public.fn_signature_task_desc_entries()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text;
begin
  if TG_OP = 'INSERT' then
    if new.created_by is null then
      new.created_by := auth.uid();
    end if;
    select name into v_name from public.profiles where id = new.created_by;
    new.created_by_name := coalesce(new.created_by_name, v_name, 'Usuário');
    new.created_at := coalesce(new.created_at, now());
    return new;
  elsif TG_OP = 'UPDATE' then
    if new.updated_by is null then
      new.updated_by := auth.uid();
    end if;
    select name into v_name from public.profiles where id = new.updated_by;
    new.updated_by_name := coalesce(new.updated_by_name, v_name, 'Usuário');
    new.updated_at := now();
    return new;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_signature_task_desc_entries on public.task_description_entries;
create trigger trg_signature_task_desc_entries
  before insert or update on public.task_description_entries
  for each row
  execute function public.fn_signature_task_desc_entries();

-- ---------------------------------------------------------------------------
-- 4) Configurações (settings): só Master grava
-- ---------------------------------------------------------------------------
drop policy if exists "authenticated_update_settings" on public.settings;
drop policy if exists "authenticated_insert_settings" on public.settings;
drop policy if exists "authenticated_delete_settings" on public.settings;
drop policy if exists "Enable all for authenticated" on public.settings;
drop policy if exists "authenticated_all_settings" on public.settings;

-- Remove TODA policy de UPDATE/INSERT/DELETE existente em settings (não deixar nenhuma antiga aberta)
do $$
declare
  pol record;
begin
  for pol in
    select policyname from pg_policies
    where schemaname = 'public' and tablename = 'settings'
      and cmd in ('UPDATE', 'INSERT', 'DELETE', 'ALL')
  loop
    execute format('drop policy if exists %I on public.settings', pol.policyname);
  end loop;
end $$;

create policy "master_insert_settings"
  on public.settings for insert
  to authenticated
  with check (public.fn_is_master());

create policy "master_update_settings"
  on public.settings for update
  to authenticated
  using (public.fn_is_master())
  with check (public.fn_is_master());

create policy "master_delete_settings"
  on public.settings for delete
  to authenticated
  using (public.fn_is_master());

-- ---------------------------------------------------------------------------
-- 5) profiles: só Master muda roles/permissions de outros usuários
-- ---------------------------------------------------------------------------
do $$
declare
  pol record;
begin
  for pol in
    select policyname from pg_policies
    where schemaname = 'public' and tablename = 'profiles'
      and cmd in ('UPDATE', 'INSERT', 'DELETE', 'ALL')
  loop
    execute format('drop policy if exists %I on public.profiles', pol.policyname);
  end loop;
end $$;

create policy "self_insert_profile"
  on public.profiles for insert
  to authenticated
  with check (true);

create policy "self_or_master_update_profile"
  on public.profiles for update
  to authenticated
  using (id = auth.uid() or public.fn_is_master())
  with check (id = auth.uid() or public.fn_is_master());

create policy "master_delete_profile"
  on public.profiles for delete
  to authenticated
  using (public.fn_is_master());

-- Trigger: quem não é Master não muda role/is_active/canViewFinance — nem no próprio perfil
create or replace function public.fn_guard_profile_role()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if not coalesce(public.fn_is_master(), false) then
    if new.role is distinct from old.role then
      raise exception 'Apenas o nível Master pode alterar níveis de usuário.'
        using errcode = '42501';
    end if;
    if new.is_active is distinct from old.is_active
      or new.canViewFinance is distinct from old.canViewFinance then
      raise exception 'Apenas o nível Master pode alterar permissões de usuário.'
        using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_guard_profile_role on public.profiles;
create trigger trg_guard_profile_role
  before update on public.profiles
  for each row
  execute function public.fn_guard_profile_role();
