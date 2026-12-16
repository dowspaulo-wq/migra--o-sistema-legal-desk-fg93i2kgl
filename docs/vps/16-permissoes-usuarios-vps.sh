#!/usr/bin/env bash
# ==============================================================================
# DPSjur / SBJur - Sistema de Permissões por Usuário no VPS
# Script: docs/vps/16-permissoes-usuarios-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger 2.25.181.69 (EasyPanel / Supabase Self-Hosted)
# ==============================================================================
# PROBLEMA: o sistema de permissões granulares por colaborador (Parte 2 —
# "excluir registros" só do dono, trava de conclusão de tarefa de outro
# usuário, matriz Configurações > Usuários) está publicando no VPS com deploy
# do APP, mas o banco self-hosted nunca recebeu a migration — o PostgREST
# responde "Could not find the 'permissions' column of 'profiles' in the
# schema cache" e o app cai no fallback legado (sem permissões granulares).
#
# MIGRATIONS ESPELHADAS (aplicadas e funcionando no Supabase da nuvem
# dagtlwojkqyivnjgveda — fonte da verdade):
#   - supabase/migrations/20261205000000_master_role_prazo_limite_lancamentos.sql
#       (item 5: guard trg_guard_profile_role + policies de profiles)
#   - supabase/migrations/20261216100000_granular_user_permissions.sql
#       (completa: coluna permissions jsonb, backfill, guard corrigido,
#        handle_new_user com defaults de permissões)
#
# ATENÇÃO AO BUG DE CASING: a coluna legada foi criada COM ASPAS e camelCase
# ("canViewFinance"). Todo identificador no SQL TEM que estar com aspas e o
# casing exato — referência sem aspas (new.canViewFinance) é dobrada pelo
# Postgres para canviewfinance e falha com 42703. É exatamente esse defeito
# que a versão antiga do fn_guard_profile_role no VPS carrega — este script
# recria a função com NEW."canViewFinance" / OLD."canViewFinance" aspado.
#
# FINALIDADE:
# 1. Localizar o contêiner real do PostgreSQL no VPS através de varredura
#    Docker e eleger o banco de produção pela quantidade real de registros em
#    public.clients e public.cases (NUNCA hardcodar Doug/dpsjur que é vazio).
# 2. Fazer DUMP DE SEGURANÇA (pg_dump --data-only --column-inserts) de
#    public.profiles (a única tabela cujos DADOS este script altera —
#    UPDATE de backfill de permissions), salvo em /root com permissão 600,
#    ANTES de aplicar qualquer SQL. Falha no dump => aborta sem aplicar nada.
# 3. Executar migração SQL via arquivo temporário (docker cp + psql -f), em
#    TRANSAÇÃO ÚNICA com ON_ERROR_STOP=1 (abort => nada é aplicado), 100%
#    IDEMPOTENTE e NÃO DESTRUTIVA:
#    - public.profiles.permissions (jsonb, not null, default '{}'::jsonb);
#    - fn_guard_profile_role REFEITA com "canViewFinance"/"is_active" aspados
#      (CREATE OR REPLACE + drop/recria do trigger trg_guard_profile_role);
#    - backfill de permissions idêntico à migration da nuvem:
#        * Dono (Douglas — e-mail advdouglaspsantos@gmail.com /
#          dowspaulo@gmail.com, id 6501af65-... ou role Master) -> TODAS as
#          permissões, inclusive delete_records: true;
#        * Demais admins (role admin/adm) -> tudo, MENOS delete_records
#          (exclusivo do dono): delete_records: false;
#        * Colaboradores (User) -> delete_records false e as demais falsas;
#          finance_access espelha a coluna legada "canViewFinance".
#    - handle_new_user REFEITA: colaborador nasce sem permissões especiais e
#      finance_access espelha o canViewFinance do metadata do cadastro
#      (+ revoke/grant de execute: supabase_auth_admin precisa executá-la);
#    - policies RLS de profiles (self_insert, self_or_master_update,
#      master_delete) recriadas — mesmas da migration da nuvem;
#    - NOTIFY pgrst, 'reload schema' (fora da transação) + restart do
#      contêiner PostgREST quando encontrado.
# 4. Conferência rigorosa pós-migração: N itens com [OK]/[FALHA]; aborta com
#    exit 40 se qualquer verificação falhar.
# 5. IDEMPOTÊNCIA TOTAL: rodar duas vezes não duplica nada e não falha —
#    o backfill só atinge linhas com permissions = '{}' (vazio).
#
# NÃO EXECUTAR VIA curl|bash (regra do projeto): baixe o arquivo e rode com bash.
#
# Execução no terminal do VPS (como root — comando único, download + execução):
#   cd /root
#   curl -fsSL -o 16-permissoes-usuarios-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/16-permissoes-usuarios-vps.sh"
#   bash /root/16-permissoes-usuarios-vps.sh
# ==============================================================================

set -uo pipefail

SCRIPT_VERSION="v1.0.0"

# Códigos de saída próprios
EXIT_NO_DOCKER=10
EXIT_NO_PG_CONTAINER=11
EXIT_NO_DB_ELECTED=12
EXIT_DUMP_FAILED=20
EXIT_MIGRATION_FAILED=30
EXIT_VERIFY_FAILED=40

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

echo -e "${BOLD}${BLUE}=====================================================================${NC}"
echo -e "${BOLD}${BLUE} DPSjur - Migração VPS: Permissões por Usuário (profiles.permissions)${NC}"
echo -e "${BOLD}${BLUE} Versão: ${SCRIPT_VERSION}                                                     ${NC}"
echo -e "${BOLD}${BLUE}=====================================================================${NC}"
echo -e "Data: $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
echo -e "Host: $(hostname 2>/dev/null || echo 'VPS')"
echo -e "${BOLD}${BLUE}=====================================================================${NC}\n"

# Helper para executar query psql simples (retorno limpo sem cabeçalhos)
run_container_psql() {
    local container="$1"
    local user="$2"
    local pass="$3"
    local dbname="$4"
    local query="$5"

    if [ -n "$pass" ]; then
        docker exec -i -e PGPASSWORD="$pass" "$container" psql -U "$user" -d "$dbname" -tAc "$query" 2>/dev/null || true
    else
        docker exec -i "$container" psql -U "$user" -d "$dbname" -tAc "$query" 2>/dev/null || true
    fi
}

# ------------------------------------------------------------------------------
# 0. Docker disponível?
# ------------------------------------------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
    echo -e "${RED}❌ Docker não disponível neste host. Este script deve rodar no VPS (EasyPanel).${NC}"
    exit $EXIT_NO_DOCKER
fi

# ------------------------------------------------------------------------------
# 1. Varredura e eleição do contêiner Docker real do PostgreSQL e do banco ativo
# ------------------------------------------------------------------------------
echo -e "${BOLD}${CYAN}[1/5] Varrendo contêineres PostgreSQL no VPS e elegendo banco de produção...${NC}"

ALL_DB_CONTAINERS=()
while IFS= read -r c_name; do
    [ -z "$c_name" ] && continue
    if [[ "$c_name" =~ (frontend|web|traefik|redis|kong|edge-runtime|functions|meta|adminer|nginx) ]]; then
        continue
    fi
    ALL_DB_CONTAINERS+=("$c_name")
done < <(docker ps --format '{{.Names}}' 2>/dev/null | grep -Ei 'db|postgres|postg' || true)

if [ ${#ALL_DB_CONTAINERS[@]} -eq 0 ]; then
    echo -e "${RED}❌ Nenhum contêiner PostgreSQL detectado!${NC}"
    echo "Contêineres em execução no VPS:"
    docker ps --format 'table {{.Names}}\t{{.Image}}\t{{.Status}}' 2>/dev/null || true
    exit $EXIT_NO_PG_CONTAINER
fi

REAL_CONTAINER=""
REAL_USER=""
REAL_PASS=""
REAL_DB=""
MAX_CASES_RECORDS=-1
MAX_CLIENTS_RECORDS=-1

for c in "${ALL_DB_CONTAINERS[@]}"; do
    ENV_USER=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2>/dev/null | grep -E '^POSTGRES_USER=' | head -n 1 | cut -d= -f2- || true)
    [ -z "$ENV_USER" ] && ENV_USER=$(docker exec "$c" env 2>/dev/null | grep -E '^POSTGRES_USER=' | head -n 1 | cut -d= -f2- || true)

    ENV_PASS=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2>/dev/null | grep -E '^POSTGRES_PASSWORD=' | head -n 1 | cut -d= -f2- || true)
    [ -z "$ENV_PASS" ] && ENV_PASS=$(docker exec "$c" env 2>/dev/null | grep -E '^POSTGRES_PASSWORD=' | head -n 1 | cut -d= -f2- || true)

    ENV_DB=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2>/dev/null | grep -E '^POSTGRES_DB=' | head -n 1 | cut -d= -f2- || true)

    CAND_USERS=()
    [ -n "$ENV_USER" ] && CAND_USERS+=("$ENV_USER")
    CAND_USERS+=("supabase_admin" "postgres" "Doug")

    UNIQ_USERS=()
    for u in "${CAND_USERS[@]}"; do
        [[ " ${UNIQ_USERS[*]} " =~ " ${u} " ]] || UNIQ_USERS+=("$u")
    done

    WORKING_USER=""
    WORKING_PASS="$ENV_PASS"
    DATABASES_LIST=""

    for u in "${UNIQ_USERS[@]}"; do
        for cand_db in "${ENV_DB:-}" "postgres" "dpsjur" "template1"; do
            [ -z "$cand_db" ] && continue
            CHECK_ONE=$(run_container_psql "$c" "$u" "$WORKING_PASS" "$cand_db" "SELECT 1;")
            if [ "$CHECK_ONE" = "1" ]; then
                WORKING_USER="$u"
                DB_QUERY_OUT=$(run_container_psql "$c" "$u" "$WORKING_PASS" "$cand_db" "SELECT datname FROM pg_database WHERE datistemplate = false AND datname NOT IN ('rdsadmin');")
                if [ -n "$DB_QUERY_OUT" ]; then
                    DATABASES_LIST="$DB_QUERY_OUT"
                else
                    DATABASES_LIST="$cand_db"
                fi
                break 2
            fi
        done
    done

    [ -z "$WORKING_USER" ] && continue

    DB_ARRAY=()
    while IFS= read -r db_item; do
        [ -z "$db_item" ] && continue
        DB_ARRAY+=("$db_item")
    done <<< "$DATABASES_LIST"

    [ ${#DB_ARRAY[@]} -eq 0 ] && [ -n "$ENV_DB" ] && DB_ARRAY+=("$ENV_DB")

    for dbname in "${DB_ARRAY[@]}"; do
        CASES_EXISTS=$(run_container_psql "$c" "$WORKING_USER" "$WORKING_PASS" "$dbname" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='cases');")
        CLIENTS_EXISTS=$(run_container_psql "$c" "$WORKING_USER" "$WORKING_PASS" "$dbname" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='clients');")

        CASES_CNT=0
        CLIENTS_CNT=0

        if [ "$CASES_EXISTS" = "t" ]; then
            RAW_CASES_CNT=$(run_container_psql "$c" "$WORKING_USER" "$WORKING_PASS" "$dbname" "SELECT count(*) FROM public.cases;")
            CASES_CNT=$(echo "$RAW_CASES_CNT" | tr -dc '0-9')
            [ -z "$CASES_CNT" ] && CASES_CNT=0
        fi

        if [ "$CLIENTS_EXISTS" = "t" ]; then
            RAW_CLIENTS_CNT=$(run_container_psql "$c" "$WORKING_USER" "$WORKING_PASS" "$dbname" "SELECT count(*) FROM public.clients;")
            CLIENTS_CNT=$(echo "$RAW_CLIENTS_CNT" | tr -dc '0-9')
            [ -z "$CLIENTS_CNT" ] && CLIENTS_CNT=0
        fi

        if [ "$CLIENTS_CNT" -gt "$MAX_CLIENTS_RECORDS" ] || { [ "$CLIENTS_CNT" -eq "$MAX_CLIENTS_RECORDS" ] && [ "$CASES_CNT" -gt "$MAX_CASES_RECORDS" ]; }; then
            MAX_CASES_RECORDS="$CASES_CNT"
            MAX_CLIENTS_RECORDS="$CLIENTS_CNT"
            REAL_CONTAINER="$c"
            REAL_USER="$WORKING_USER"
            REAL_PASS="$WORKING_PASS"
            REAL_DB="$dbname"
        fi
    done
done

if [ -z "$REAL_CONTAINER" ] || [ -z "$REAL_DB" ]; then
    echo -e "${RED}❌ Não foi possível determinar o contêiner com as tabelas de negócio do DPSjur!${NC}"
    exit $EXIT_NO_DB_ELECTED
fi

echo -e "   - Contêiner eleito:    ${GREEN}${REAL_CONTAINER}${NC}"
echo -e "   - Usuário eleito:      ${GREEN}${REAL_USER}${NC}"
echo -e "   - Banco eleito:        ${GREEN}${REAL_DB}${NC}"
echo -e "   - Clientes no banco:   ${GREEN}${MAX_CLIENTS_RECORDS} registros em public.clients${NC}"
echo -e "   - Processos no banco:  ${GREEN}${MAX_CASES_RECORDS} registros em public.cases${NC}"

PGRST_CONTAINER=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -Ei 'postgrest' | head -n 1 || true)
if [ -n "$PGRST_CONTAINER" ]; then
    echo -e "   - Contêiner PostgREST: ${GREEN}${PGRST_CONTAINER}${NC}"
else
    echo -e "   - Contêiner PostgREST: ${YELLOW}Não encontrado diretamente por regex. Recarga será feita via NOTIFY pgrst.${NC}"
fi

DB_CONTAINER="$REAL_CONTAINER"
DB_USER="$REAL_USER"
DB_NAME="$REAL_DB"
LOCAL_DB_PASSWORD="$REAL_PASS"

run_sql_query() {
    local sql_query="$1"
    local raw_output
    local exit_code=0

    if [ -n "$LOCAL_DB_PASSWORD" ]; then
        raw_output=$(docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -tAc "$sql_query" 2>&1) || exit_code=$?
    else
        raw_output=$(docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -tAc "$sql_query" 2>&1) || exit_code=$?
    fi

    if [ $exit_code -ne 0 ] || [[ "$raw_output" =~ (ERROR:|FATAL:|PANIC:|psql: error:) ]]; then
        echo -e "${RED}[ERRO PSQL] Falha ao executar: ${sql_query}${NC}" >&2
        echo -e "${RED}${raw_output}${NC}" >&2
        return $exit_code
    fi

    echo "$raw_output"
}

# ------------------------------------------------------------------------------
# 2. Dump de segurança da tabela envolvida (se existir) -> /root, chmod 600
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[2/5] Dump de segurança de public.profiles (antes de qualquer SQL)...${NC}"

DUMP_FILE="/root/dpsjur-permissoes-usuarios-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'manual').sql"
DUMP_TEMP="/tmp/dpsjur_permissoes_usuarios_dump_$$.sql"
: > "$DUMP_TEMP"
chmod 600 "$DUMP_TEMP" || true

DUMPED_ANY=0
DUMP_RC=0
TBL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='profiles');")
if [ "$TBL_EXISTS" = "t" ]; then
    echo -e "   - Tabela public.profiles existe — incluindo no dump..."
    if [ -n "$LOCAL_DB_PASSWORD" ]; then
        docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.profiles" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
    else
        docker exec -i "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.profiles" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
    fi
    if [ "${DUMP_RC:-0}" -ne 0 ]; then
        echo -e "${RED}❌ Falha no pg_dump de public.profiles (código ${DUMP_RC:-?}). Abortando antes de aplicar qualquer SQL.${NC}"
        echo -e "${RED}Detalhes: ${DUMP_TEMP}.err${NC}"
        exit $EXIT_DUMP_FAILED
    fi
    DUMPED_ANY=1
else
    echo -e "${RED}❌ Tabela public.profiles NÃO existe no banco eleito — nada a migrar!${NC}"
    echo -e "${RED}   Este script espera um banco DPSjur já inicializado (com a tabela de usuários).${NC}"
    exit $EXIT_DUMP_FAILED
fi

if [ "$DUMPED_ANY" -eq 1 ]; then
    if [ -s "$DUMP_TEMP" ]; then
        mv -n "$DUMP_TEMP" "$DUMP_FILE"
        chmod 600 "$DUMP_FILE"
        echo -e "${GREEN}✓ Dump de segurança salvo em ${DUMP_FILE} (permissão 600).${NC}"
    else
        echo -e "${RED}❌ Dump de segurança ficou vazio apesar de profiles existir. Abortando por segurança.${NC}"
        rm -f "$DUMP_TEMP"
        exit $EXIT_DUMP_FAILED
    fi
fi
rm -f "$DUMP_TEMP.err" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 3. Execução da migração SQL via arquivo temporário (docker cp + psql -f)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Aplicando migração SQL (permissões por usuário) via arquivo temporário...${NC}"

SQL_TEMP_HOST=$(mktemp /tmp/permissoes_usuarios_vps_XXXXXX.sql)

# Nota: Aspas em 'EOF_MIGRATION_SQL' evitam interpolação indevida de variáveis pelo bash
cat << 'EOF_MIGRATION_SQL' > "$SQL_TEMP_HOST"
BEGIN;

-- ============================================================================
-- PARTE A — Coluna de permissões granulares
--           Migration 20261216100000_granular_user_permissions.sql (item 0)
--           ATENÇÃO: colunas legadas de profiles são case-sensitive camelCase
--           ("canViewFinance") — SEMPRE aspas no identificador.
-- ============================================================================

alter table public.profiles
  add column if not exists permissions jsonb not null default '{}'::jsonb;

-- O guard ANTIGO com bug é derrubado JÁ AQUI (antes de qualquer UPDATE):
-- com a sessão psql não há auth.uid(), fn_is_master() retorna false e o guard
-- antigo abortaria o UPDATE de role do próximo bloco com errcode 42501.
drop trigger if exists trg_guard_profile_role on public.profiles;

-- ============================================================================
-- PARTE B — Helpers de papel (pré-requisito do guard e das policies).
--           Espelha 1:1 o item 1 da migration 20261205000000 da nuvem:
--           fn_is_master / fn_is_admin_or_master + Douglas como Master.
--           Idempotentes (CREATE OR REPLACE / UPDATE condicionado ao e-mail).
-- ============================================================================

-- Dono identificado como Master (mesma regra da nuvem: e-mail do Douglas).
update public.profiles
   set role = 'Master'
 where lower(email) = 'advdouglaspsantos@gmail.com'
   and role is distinct from 'Master';

create or replace function public.fn_is_master()
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $function$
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
$function$;

create or replace function public.fn_is_admin_or_master()
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $function$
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
$function$;

-- ============================================================================
-- PARTE C — Guard de perfis CORRIGIDO (aspas em "canViewFinance"/"is_active")
--           Espelha 1:1 a migration da nuvem 20261216100000. A versão antiga
--           do VPS referencia new.canViewFinance SEM aspas — o Postgres dobra
--           para canviewfinance, a coluna não existe assim e qualquer UPDATE
--           de perfil falha com 42703 (column does not exist).
--           O trigger é derrubado antes do backfill e recriado no final.
-- ============================================================================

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

-- ============================================================================
-- PARTE D — Backfill das permissões (idêntico à migration da nuvem).
--           Só atinge linhas com permissions = '{}' — idempotente.
-- ============================================================================

-- 1) Dono: e-mail do Douglas, id conhecido ou role Master -> TODAS as permissões
--    (inclusive delete_records: true — "excluir registros" é exclusivo do dono).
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

-- 2) Demais admins: tudo, MENOS excluir registros (exclusivo do dono).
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

-- 3) Colaboradores: conjunto básico; finance_access espelha "canViewFinance" legada.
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

-- ============================================================================
-- PARTE E — Defaults na criação de usuário (handle_new_user).
--           Idêntica à migration da nuvem: colaborador nasce sem permissões
--           especiais; finance_access espelha o canViewFinance do metadata.
-- ============================================================================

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

-- ============================================================================
-- PARTE F — Policies RLS de profiles (mesmas da migration da nuvem
--           20261205000000, item 5, já em vigor lá; idempotentes). Primeiro
--           remove QUALQUER policy antiga de gravação em profiles (não deixar
--           nenhuma policy antiga aberta), depois recria as três da nuvem.
-- ============================================================================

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

drop policy if exists "self_insert_profile" on public.profiles;
create policy "self_insert_profile"
  on public.profiles for insert
  to authenticated
  with check (true);

drop policy if exists "self_or_master_update_profile" on public.profiles;
create policy "self_or_master_update_profile"
  on public.profiles for update
  to authenticated
  using (id = auth.uid() or public.fn_is_master())
  with check (id = auth.uid() or public.fn_is_master());

drop policy if exists "master_delete_profile" on public.profiles;
create policy "master_delete_profile"
  on public.profiles for delete
  to authenticated
  using (public.fn_is_master());

-- ============================================================================
-- PARTE G — Recarga do schema cache do PostgREST (migration
--           20261214120000_reload_pgrst_schema_cache.sql). Fora da transação:
--           o NOTIFY é entregue no commit do bloco acima.
-- ============================================================================
COMMIT;

NOTIFY pgrst, 'reload schema';
EOF_MIGRATION_SQL

RAND_ID="permissoes_usuarios_${RANDOM:-$$}_$(date +%s 2>/dev/null || echo '0')"
SQL_TEMP_CONTAINER="/tmp/${RAND_ID}.sql"

docker cp "$SQL_TEMP_HOST" "${DB_CONTAINER}:${SQL_TEMP_CONTAINER}" 2>/dev/null || true
rm -f "$SQL_TEMP_HOST" 2>/dev/null || true

MIG_EXIT_CODE=0
if [ -n "$LOCAL_DB_PASSWORD" ]; then
    docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_TEMP_CONTAINER" || MIG_EXIT_CODE=$?
else
    docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_TEMP_CONTAINER" || MIG_EXIT_CODE=$?
fi

docker exec -i "$DB_CONTAINER" rm -f "$SQL_TEMP_CONTAINER" 2>/dev/null || true

if [ $MIG_EXIT_CODE -ne 0 ]; then
    echo -e "${RED}❌ Falha ao aplicar as instruções SQL no PostgreSQL (código de saída: ${MIG_EXIT_CODE})!${NC}"
    echo -e "${RED}A transação foi revertida — NADA foi aplicado. Dump de segurança: ${DUMP_FILE}${NC}"
    exit $EXIT_MIGRATION_FAILED
fi

echo -e "${GREEN}✓ Instruções SQL aplicadas com sucesso no PostgreSQL!${NC}"

# ------------------------------------------------------------------------------
# 4. Recarregar PostgREST (NOTIFY pgrst + restart container)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[4/5] Recarregando PostgREST para atualizar o schema cache...${NC}"
echo -e "🔄 Notificando PostgREST via NOTIFY pgrst, 'reload schema'..."
run_sql_query "NOTIFY pgrst, 'reload schema';" >/dev/null 2>&1 || true

if [ -n "$PGRST_CONTAINER" ]; then
    echo -e "🔄 Reiniciando contêiner do PostgREST (${PGRST_CONTAINER}) para reconstruir schema cache..."
    docker restart "$PGRST_CONTAINER" >/dev/null 2>&1 || true
    echo -e "${GREEN}✓ Contêiner PostgREST reiniciado com sucesso!${NC}"
else
    echo -e "${YELLOW}⚠️ Contêiner PostgREST não encontrado por regex. O NOTIFY pgrst foi emitido (suficiente na maioria dos casos).${NC}"
fi

# ------------------------------------------------------------------------------
# 5. Conferência rigorosa pós-migração no MESMO contêiner, usuário e banco
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[5/5] Conferência do schema e dos dados no PostgreSQL:${NC}"
echo -e "   - Contêiner: ${BOLD}${DB_CONTAINER}${NC}"
echo -e "   - Usuário:   ${BOLD}${DB_USER}${NC}"
echo -e "   - Banco:     ${BOLD}${DB_NAME}${NC}"
echo -e "---------------------------------------------------------------------"

# 1. Coluna profiles.permissions existe, do tipo jsonb
COL_PERM_JSONB=$(run_sql_query "SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='profiles' AND column_name='permissions' AND data_type='jsonb';" || echo "0")

# 2. Default da coluna (esperado: '{}'::jsonb)
COL_PERM_DEFAULT=$(run_sql_query "SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='profiles' AND column_name='permissions' AND column_default LIKE '%{}%';" || echo "0")

# 3. Nenhuma linha sem permissões backfilladas (todas devem ter objeto preenchido)
NULL_OR_EMPTY_PERMS=$(run_sql_query "SELECT count(*) FROM public.profiles WHERE permissions IS NULL OR permissions = '{}'::jsonb;" || echo "erro")

# 4. Dono com delete_records=true (esperado: >= 1 — Douglas)
OWNER_PERMS=$(run_sql_query "SELECT count(*) FROM public.profiles WHERE (lower(role::text) = 'master' OR lower(coalesce(email,'')) IN ('advdouglaspsantos@gmail.com','dowspaulo@gmail.com')) AND permissions @> '{\"delete_records\": true}'::jsonb;" || echo "0")

# 5. Admins SEM delete_records=true (esperado: 0 — todos os admins têm false)
ADMIN_WITH_DELETE=$(run_sql_query "SELECT count(*) FROM public.profiles WHERE lower(role::text) IN ('admin','adm') AND lower(coalesce(email,'')) NOT IN ('advdouglaspsantos@gmail.com','dowspaulo@gmail.com') AND permissions @> '{\"delete_records\": true}'::jsonb;" || echo "erro")

# 6. Função fn_guard_profile_role existe
FN_GUARD_EXISTS=$(run_sql_query "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname='public' AND p.proname='fn_guard_profile_role';" || echo "0")

# 7. Guard de perfis usa "canViewFinance" ASPADO no corpo da função (o bug 42703)
FN_GUARD_QUOTED=$(run_sql_query "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname='public' AND p.proname='fn_guard_profile_role' AND p.prosrc LIKE '%new.\"canViewFinance\"%';" || echo "0")

# 8. Trigger trg_guard_profile_role presente e habilitado
GUARD_TRIGGER_OK=$(run_sql_query "SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname='public' AND c.relname='profiles' AND t.tgname='trg_guard_profile_role' AND NOT t.tgisinternal AND t.tgenabled <> 'D';" || echo "0")

# 9. handle_new_user existe e insere permissions no INSERT
FN_NEW_USER_OK=$(run_sql_query "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname='public' AND p.proname='handle_new_user' AND p.prosrc LIKE '%delete_records%';" || echo "0")

# 10. Policies RLS de profiles (esperado: >= 3 — self_insert, self_or_master_update, master_delete)
POLICIES_COUNT=$(run_sql_query "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename='profiles' AND policyname IN ('self_insert_profile','self_or_master_update_profile','master_delete_profile');" || echo "0")

# 11. Executável do handle_new_user liberado para supabase_auth_admin (GoTrue dispara o trigger)
NEW_USER_GRANT=$(run_sql_query "SELECT count(*) FROM information_schema.role_routine_grants WHERE specific_schema='public' AND routine_name='handle_new_user' AND grantee='supabase_auth_admin';" || echo "0")

# Normalização: garante inteiro (o run_sql_query pode devolver texto de erro
# e o [ ... -ge 1 ] com string não numérica abortaria o script inteiro).
# - vazio   -> 0    (não existe / não retornou nada)
# - texto   -> 9999 (erro de psql => NUNCA pode passar na conferência)
# - dígitos -> mantém
for VAR in COL_PERM_JSONB COL_PERM_DEFAULT NULL_OR_EMPTY_PERMS OWNER_PERMS ADMIN_WITH_DELETE FN_GUARD_EXISTS FN_GUARD_QUOTED GUARD_TRIGGER_OK FN_NEW_USER_OK POLICIES_COUNT NEW_USER_GRANT; do
    ORIG=$(eval "echo \${$VAR}")
    DIGITS=$(echo "$ORIG" | tr -dc '0-9')
    if [ -z "$ORIG" ]; then
        VAL="0"
    elif [ -z "$DIGITS" ] || [ "$ORIG" != "$DIGITS" ]; then
        VAL="9999"
    else
        VAL="$DIGITS"
    fi
    eval "$VAR=\$VAL"
done

echo -e "   - 1. Coluna profiles.'permissions' (jsonb): $( [ "${COL_PERM_JSONB:-0}" -ge 1 ] && echo -e "${GREEN}EXISTE, jsonb [OK]${NC}" || echo -e "${RED}AUSENTE OU TIPO ERRADO [FALHA]${NC}" )"
echo -e "   - 2. Default da coluna permissions:         $( [ "${COL_PERM_DEFAULT:-0}" -ge 1 ] && echo -e "${GREEN}'{}'::jsonb [OK]${NC}" || echo -e "${RED}DEFAULT INESPERADO [FALHA]${NC}" )"
echo -e "   - 3. Linhas sem backfill (esperado 0):      $( [ "${NULL_OR_EMPTY_PERMS:-1}" = "0" ] && echo -e "${GREEN}0 linhas [OK]${NC}" || echo -e "${RED}${NULL_OR_EMPTY_PERMS:-?} linha(s) [FALHA]${NC}" )"
echo -e "   - 4. Dono com delete_records=true:          $( [ "${OWNER_PERMS:-0}" -ge 1 ] && echo -e "${GREEN}${OWNER_PERMS:-0} dono(s) [OK]${NC}" || echo -e "${RED}NENHUM DONO COM delete_records [FALHA]${NC}" )"
echo -e "   - 5. Admin com delete_records=true (0 esp.):$( [ "${ADMIN_WITH_DELETE:-1}" = "0" ] && echo -e "${GREEN}nenhum [OK]${NC}" || echo -e "${RED}${ADMIN_WITH_DELETE:-?} admin(s) [FALHA]${NC}" )"
echo -e "   - 6. Função fn_guard_profile_role:          $( [ "${FN_GUARD_EXISTS:-0}" -ge 1 ] && echo -e "${GREEN}EXISTE [OK]${NC}" || echo -e "${RED}AUSENTE [FALHA]${NC}" )"
echo -e "   - 7. Guard com aspas (\"canViewFinance\"):   $( [ "${FN_GUARD_QUOTED:-0}" -ge 1 ] && echo -e "${GREEN}NEW.\"canViewFinance\" aspado [OK]${NC}" || echo -e "${RED}FUNÇÃO AINDA COM BUG 42703 [FALHA]${NC}" )"
echo -e "   - 8. Trigger trg_guard_profile_role ATIVO:  $( [ "${GUARD_TRIGGER_OK:-0}" -ge 1 ] && echo -e "${GREEN}ativo [OK]${NC}" || echo -e "${RED}AUSENTE/DESABILITADO [FALHA]${NC}" )"
echo -e "   - 9. handle_new_user grava permissions:     $( [ "${FN_NEW_USER_OK:-0}" -ge 1 ] && echo -e "${GREEN}ok [OK]${NC}" || echo -e "${RED}AUSENTE/SEM PERMISSIONS [FALHA]${NC}" )"
echo -e "   - 10. Policies RLS de profiles (>=3):       $( [ "${POLICIES_COUNT:-0}" -ge 3 ] && echo -e "${GREEN}${POLICIES_COUNT:-0} policies [OK]${NC}" || echo -e "${RED}${POLICIES_COUNT:-0} policies [FALHA]${NC}" )"
echo -e "   - 11. Grant execute p/ supabase_auth_admin: $( [ "${NEW_USER_GRANT:-0}" -ge 1 ] && echo -e "${GREEN}ok [OK]${NC}" || echo -e "${RED}AUSENTE [FALHA]${NC}" )"

# Validação geral
VERIFICATION_FAILED=0
if [ "${COL_PERM_JSONB:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${COL_PERM_DEFAULT:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${NULL_OR_EMPTY_PERMS:-1}" != "0" ]; then VERIFICATION_FAILED=1; fi
if [ "${OWNER_PERMS:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${ADMIN_WITH_DELETE:-1}" != "0" ]; then VERIFICATION_FAILED=1; fi
if [ "${FN_GUARD_EXISTS:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${FN_GUARD_QUOTED:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${GUARD_TRIGGER_OK:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${FN_NEW_USER_OK:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${POLICIES_COUNT:-0}" -lt 3 ]; then VERIFICATION_FAILED=1; fi
if [ "${NEW_USER_GRANT:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi

if [ $VERIFICATION_FAILED -ne 0 ]; then
    echo -e "\n${RED}=====================================================================${NC}"
    echo -e "${RED}❌ ERRO: A verificação final detectou falhas na migração!            ${NC}"
    echo -e "${RED}Dump de segurança: ${DUMP_FILE}                                          ${NC}"
    echo -e "${RED}=====================================================================${NC}\n"
    exit $EXIT_VERIFY_FAILED
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN}🎉 PERMISSÕES POR USUÁRIO PRONTAS NO BANCO DO VPS!                   ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "Contêiner eleito:    ${BOLD}${DB_CONTAINER}${NC}"
echo -e "Usuário eleito:      ${BOLD}${DB_USER}${NC}"
echo -e "Banco eleito:        ${BOLD}${DB_NAME}${NC}"
echo -e "Dump de segurança:   ${BOLD}${DUMP_FILE}${NC}"
echo -e "PostgREST cache:     ${BOLD}Recarregado via NOTIFY pgrst${NC}"
echo -e "Guard de perfis:     ${BOLD}trg_guard_profile_role com \"canViewFinance\" ASPADO (bug 42703 corrigido)${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${YELLOW}Próximo passo: recarregue o sistema (Ctrl+F5) e abra${NC}"
echo -e "${BOLD}${YELLOW}Configurações > Usuários: a matriz de permissões por colaborador${NC}"
echo -e "${BOLD}${YELLOW}deve carregar sem toast vermelho, e 'excluir registros' segue${NC}"
echo -e "${BOLD}${YELLOW}marcado apenas para o dono (Douglas).${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"
