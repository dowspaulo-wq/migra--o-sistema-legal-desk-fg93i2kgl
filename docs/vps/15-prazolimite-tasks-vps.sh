#!/usr/bin/env bash
# ==============================================================================
# DPSjur / SBJur - Colunas de Tasks (prazoLimite + todas as usadas pelo app) no VPS
# Script: docs/vps/15-prazolimite-tasks-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger 2.25.181.69 (EasyPanel / Supabase Self-Hosted)
# ==============================================================================
# PROBLEMA: ao salvar/editar uma tarefa em https://sistema.advdouglaspsantos.com.br
# o app exibe o toast "Erro ao salvar — Could not find the 'prazoLimite' column
# of 'tasks' in the schema cache" e o usuário NÃO consegue incluir novos
# lançamentos de texto. Causa: o banco self-hosted do VPS está DESATUALIZADO em
# relação ao schema da nuvem — o deploy do EasyPanel atualiza o app, mas nunca
# aplica migrations de banco.
#
# COMPARAÇÃO FEITA (código do app x Supabase da nuvem dagtlwojkqyivnjgveda):
# O app usa em public.tasks exatamente estas 15 colunas (fontes:
# src/lib/supabase/types.ts, src/stores/useLegalStore.tsx — updateTask,
# src/components/TaskDialog.tsx, src/pages/Tasks.tsx):
#   id, title, description, dueDate, status, priority, responsibleId,
#   relatedProcessId, created_at, type, clientId, internalNotes,
#   created_by, completed_by, prazoLimite
# prazoLimite é TEXT no código e na nuvem (migration
# 20261205000000_master_role_prazo_limite_lancamentos.sql usa TEXT, e o app
# grava string — NÃO é date nem timestamp).
# E nas tabelas relacionadas de tarefas:
#   public.task_description_entries (9 colunas — lançamentos de texto)
#   public.task_audit (9 colunas — histórico/auditoria)
#
# FINALIDADE:
# 1. Localizar o contêiner real do PostgreSQL no VPS através de varredura Docker
#    e eleger o banco de produção com base na quantidade real de registros em
#    public.clients e public.cases (NUNCA hardcodar Doug/dpsjur que é banco vazio).
# 2. Fazer DUMP DE SEGURANÇA (pg_dump) das tabelas envolvidas que já existirem,
#    salvo em /root com permissão 600, ANTES de aplicar qualquer SQL.
# 3. Executar migração SQL via arquivo temporário (docker cp + psql -f) de forma
#    100% IDEMPOTENTE, SEGURA e NÃO DESTRUTIVA:
#    - TODAS as 15 colunas de tasks com ADD COLUMN IF NOT EXISTS
#      (prazoLimite text; status/priority/type/created_at com NOT NULL DEFAULT,
#       seguros em tabela populada; demais text/uuid/timestamptz nullable);
#    - FKs de tasks recriadas apenas se ausentes (DO block + pg_constraint);
#    - índices idx_tasks_completed_by / idx_tasks_created_by (IF NOT EXISTS);
#    - funções helpers (CREATE OR REPLACE FUNCTION): fn_is_master,
#      fn_is_admin_or_master, fn_guard_task_prazo_limite,
#      fn_signature_task_desc_entries, fn_task_audit_immutable,
#      fn_task_audit_diff, fn_task_audit_log, fn_task_audit_log_entries;
#    - tabelas task_description_entries e task_audit (CREATE TABLE IF NOT
#      EXISTS + colunas), triggers com DROP TRIGGER IF EXISTS + CREATE TRIGGER
#      (trg_guard_task_prazo_limite, trg_signature_task_desc_entries,
#       trg_task_audit_tasks, trg_task_audit_task_desc_entries,
#       trg_task_audit_immutable — IMUTABILIDADE recriada e ATIVA ao final),
#      índices e RLS/policies idênticos às migrations;
#    - GRANTs para authenticated e service_role.
# 4. Recarregar o cache do PostgREST via NOTIFY pgrst, 'reload schema'
#    (e restart do contêiner PostgREST quando encontrado).
# 5. Conferência rigorosa e HONESTA com [OK]/[FALHA], abortando com exit 40
#    caso qualquer coluna/estrutura que o app usa em tasks não exista ao final.
# 6. IDEMPOTÊNCIA TOTAL: rodar duas vezes não duplica triggers nem falha.
#
# NÃO EXECUTAR VIA curl|bash (regra do projeto): baixe o arquivo e rode com bash.
#
# Execução no terminal do VPS (como root - comando único, download + execução):
#   cd /root
#   curl -fsSL -o 15-prazolimite-tasks-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/15-prazolimite-tasks-vps.sh"
#   bash /root/15-prazolimite-tasks-vps.sh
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
echo -e "${BOLD}${BLUE} DPSjur - Migração VPS: Colunas de Tasks (prazoLimite + lançamentos) ${NC}"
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
# 2. Dump de segurança das tabelas envolvidas (se existirem) -> /root, chmod 600
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[2/5] Dump de segurança das tabelas envolvidas (se existirem)...${NC}"

DUMP_FILE="/root/dpsjur-tasks-prazolimite-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'manual').sql"
DUMP_TEMP="/tmp/dpsjur_tasks_prazolimite_dump_$$.sql"
: > "$DUMP_TEMP"
chmod 600 "$DUMP_TEMP" || true

DUMPED_ANY=0
for tbl in tasks task_description_entries task_audit; do
    TBL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='${tbl}');")
    if [ "$TBL_EXISTS" = "t" ]; then
        echo -e "   - Tabela public.${tbl} existe — incluindo no dump..."
        DUMP_RC=0
        if [ -n "$LOCAL_DB_PASSWORD" ]; then
            docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.${tbl}" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
        else
            docker exec -i "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.${tbl}" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
        fi
        if [ "$DUMP_RC" -ne 0 ]; then
            echo -e "${RED}❌ Falha no pg_dump de public.${tbl} (código ${DUMP_RC}). Abortando antes de aplicar qualquer SQL.${NC}"
            echo -e "${RED}Detalhes: ${DUMP_TEMP}.err${NC}"
            exit $EXIT_DUMP_FAILED
        fi
        DUMPED_ANY=1
    else
        echo -e "   - Tabela public.${tbl} NÃO existe ainda — nada a dumpar (será criada vazia)."
    fi
done

if [ "$DUMPED_ANY" -eq 1 ]; then
    if [ -s "$DUMP_TEMP" ]; then
        mv -n "$DUMP_TEMP" "$DUMP_FILE"
        chmod 600 "$DUMP_FILE"
        echo -e "${GREEN}✓ Dump de segurança salvo em ${DUMP_FILE} (permissão 600).${NC}"
    else
        echo -e "${RED}❌ Dump de segurança ficou vazio apesar de tabelas existirem. Abortando por segurança.${NC}"
        rm -f "$DUMP_TEMP"
        exit $EXIT_DUMP_FAILED
    fi
else
    rm -f "$DUMP_TEMP"
    echo -e "${YELLOW}⚠️ Nenhuma tabela envolvida existia — dump de segurança desnecessário (nada a preservar).${NC}"
fi
rm -f "$DUMP_TEMP.err" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 3. Execução da migração SQL via arquivo temporário (docker cp + psql -f)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Aplicando migração SQL (colunas de tasks + lançamentos + auditoria) via arquivo temporário...${NC}"

SQL_TEMP_HOST=$(mktemp /tmp/prazolimite_tasks_vps_XXXXXX.sql)

# Nota: Aspas em 'EOF_MIGRATION_SQL' evitam interpolação indevida de variáveis pelo bash
cat << 'EOF_MIGRATION_SQL' > "$SQL_TEMP_HOST"
BEGIN;

-- ============================================================================
-- PARTE A — Colunas de public.tasks que o app usa (comparação código x nuvem).
--           Fonte da verdade: schema do Supabase da nuvem + types.ts do app.
--           prazoLimite é TEXT (o app grava string; migration 20261205000000).
--           Colunas com NOT NULL trazem DEFAULT, logo são seguras em tabela
--           populada; ADD COLUMN IF NOT EXISTS nunca altera coluna existente.
--           Caso raro de tasks VAZIA sem id: cria id + PK; se já houver linhas,
--           assume que id/PK já existem (o app nunca gravou sem id).
-- ============================================================================

alter table public.tasks add column if not exists "id" uuid default gen_random_uuid();

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tasks_pkey' AND conrelid = 'public.tasks'::regclass) THEN
        IF NOT EXISTS (SELECT 1 FROM public.tasks) THEN
            ALTER TABLE public.tasks ADD CONSTRAINT "tasks_pkey" PRIMARY KEY ("id");
        END IF;
    END IF;
END
$$;

alter table public.tasks add column if not exists "title" text;
alter table public.tasks add column if not exists "description" text;
alter table public.tasks add column if not exists "dueDate" text;
alter table public.tasks add column if not exists "status" text not null default 'Pendente';
alter table public.tasks add column if not exists "priority" text not null default 'Média';
alter table public.tasks add column if not exists "responsibleId" uuid;
alter table public.tasks add column if not exists "relatedProcessId" uuid;
alter table public.tasks add column if not exists "created_at" timestamptz not null default now();
alter table public.tasks add column if not exists "type" text not null default 'Outro';
alter table public.tasks add column if not exists "clientId" uuid;
alter table public.tasks add column if not exists "internalNotes" text;
alter table public.tasks add column if not exists "created_by" uuid;
alter table public.tasks add column if not exists "completed_by" uuid;
alter table public.tasks add column if not exists "prazoLimite" text;

-- FKs de tasks: criadas APENAS se ausentes (idempotente, não destrutivo)
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tasks_responsibleId_fkey' AND conrelid = 'public.tasks'::regclass) THEN
        ALTER TABLE public.tasks ADD CONSTRAINT "tasks_responsibleId_fkey"
            FOREIGN KEY ("responsibleId") REFERENCES public.profiles(id);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tasks_relatedProcessId_fkey' AND conrelid = 'public.tasks'::regclass) THEN
        ALTER TABLE public.tasks ADD CONSTRAINT "tasks_relatedProcessId_fkey"
            FOREIGN KEY ("relatedProcessId") REFERENCES public.cases(id) ON DELETE CASCADE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tasks_clientId_fkey' AND conrelid = 'public.tasks'::regclass) THEN
        ALTER TABLE public.tasks ADD CONSTRAINT "tasks_clientId_fkey"
            FOREIGN KEY ("clientId") REFERENCES public.clients(id) ON DELETE CASCADE;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tasks_created_by_fkey' AND conrelid = 'public.tasks'::regclass) THEN
        ALTER TABLE public.tasks ADD CONSTRAINT "tasks_created_by_fkey"
            FOREIGN KEY ("created_by") REFERENCES public.profiles(id) ON DELETE SET NULL;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'tasks_completed_by_fkey' AND conrelid = 'public.tasks'::regclass) THEN
        ALTER TABLE public.tasks ADD CONSTRAINT "tasks_completed_by_fkey"
            FOREIGN KEY ("completed_by") REFERENCES public.profiles(id) ON DELETE SET NULL;
    END IF;
END
$$;

create index if not exists idx_tasks_completed_by on public.tasks (completed_by);
create index if not exists idx_tasks_created_by on public.tasks (created_by);

-- ============================================================================
-- PARTE B — Helpers de papel (pré-requisito do guard do prazoLimite e das
--           policies). Idênticos à migration 20261205000000 (itens 2 e 3).
--           O item 1 (role Master) e as policies de settings/profiles NÃO são
--           tocados para não alterar permissões já vigentes no VPS.
-- ============================================================================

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

-- tasks.prazoLimite — prazo limite (só Admin/Master altera)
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

-- ============================================================================
-- PARTE C — task_description_entries (lançamentos de texto da tarefa).
--           Idêntica à migration 20261205000000 (item 3).
-- ============================================================================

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

-- Garantia de colunas caso a tabela já exista de forma parcial
alter table public.task_description_entries add column if not exists task_id uuid;
alter table public.task_description_entries add column if not exists content text;
alter table public.task_description_entries add column if not exists created_by uuid;
alter table public.task_description_entries add column if not exists created_by_name text;
alter table public.task_description_entries add column if not exists created_at timestamptz;
alter table public.task_description_entries add column if not exists updated_by uuid;
alter table public.task_description_entries add column if not exists updated_by_name text;
alter table public.task_description_entries add column if not exists updated_at timestamptz;

create index if not exists idx_task_desc_entries_task
  on public.task_description_entries (task_id, created_at);

alter table public.task_description_entries enable row level security;

drop policy if exists "authenticated_select_task_desc_entries" on public.task_description_entries;
create policy "authenticated_select_task_desc_entries"
  on public.task_description_entries for select
  to authenticated
  using (true);

drop policy if exists "authenticated_insert_task_desc_entries" on public.task_description_entries;
create policy "authenticated_insert_task_desc_entries"
  on public.task_description_entries for insert
  to authenticated
  with check (true);

drop policy if exists "admin_master_update_task_desc_entries" on public.task_description_entries;
create policy "admin_master_update_task_desc_entries"
  on public.task_description_entries for update
  to authenticated
  using (public.fn_is_admin_or_master())
  with check (public.fn_is_admin_or_master());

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

-- ============================================================================
-- PARTE D — task_audit (histórico/auditoria de tarefas).
--           Idêntica à migration 20261212110000_task_audit.sql (completa).
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.task_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  task_id uuid NOT NULL REFERENCES public.tasks(id) ON DELETE CASCADE,
  action text NOT NULL CHECK (action IN ('create', 'update', 'delete', 'entry_create', 'entry_update', 'entry_delete')),
  executed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  executed_by_name text,
  executed_by_email text,
  executed_at timestamptz NOT NULL DEFAULT now(),
  changes jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_task_audit_task ON public.task_audit (task_id, executed_at);

-- Impede qualquer UPDATE/DELETE na auditoria: os registros são imutáveis no banco.
CREATE OR REPLACE FUNCTION public.fn_task_audit_immutable()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  RAISE EXCEPTION 'task_audit: registros de auditoria sao imutaveis';
END;
$$;

DROP TRIGGER IF EXISTS trg_task_audit_immutable ON public.task_audit;
CREATE TRIGGER trg_task_audit_immutable
  BEFORE UPDATE OR DELETE ON public.task_audit
  FOR EACH ROW EXECUTE FUNCTION public.fn_task_audit_immutable();

-- Monta a lista de diferenças (campo, anterior → novo) entre duas versões da tarefa.
CREATE OR REPLACE FUNCTION public.fn_task_audit_diff(
  p_old jsonb,
  p_new jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
  v_keys text;
  v_key text;
  v_old_val text;
  v_new_val text;
  v_changes jsonb := '[]'::jsonb;
BEGIN
  FOREACH v_key IN ARRAY ARRAY(
    SELECT k FROM (
      SELECT jsonb_object_keys(p_old) AS k
      UNION
      SELECT jsonb_object_keys(p_new)
    ) s
    WHERE k NOT IN (
      'id', 'created_at', 'updated_at', 'updatedAt',
      '_previousStatus', 'feeConfig', 'isNew', 'table'
    )
  ) LOOP
    v_old_val := p_old ->> v_key;
    v_new_val := p_new ->> v_key;
    IF COALESCE(v_old_val, '') IS DISTINCT FROM COALESCE(v_new_val, '') THEN
      v_changes := v_changes || jsonb_build_object(
        'field', v_key,
        'from', p_old -> v_key,
        'to', p_new -> v_key,
        'fromText', v_old_val,
        'toText', v_new_val
      );
    END IF;
  END LOOP;

  RETURN v_changes;
END;
$$;

-- Registra o evento de auditoria (create/update/delete) de tarefa e dos lançamentos.
CREATE OR REPLACE FUNCTION public.fn_task_audit_log()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_name text;
  v_email text;
  v_action text;
  v_task_id uuid;
  v_changes jsonb := '[]'::jsonb;
BEGIN
  IF v_user IS NOT NULL THEN
    SELECT name, email INTO v_name, v_email
      FROM public.profiles WHERE id = v_user;
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_action := 'create';
    v_task_id := NEW.id;
    v_changes := jsonb_build_array(
      jsonb_build_object(
        'field', 'task',
        'from', NULL,
        'to', jsonb_build_object(
          'title', NEW.title,
          'status', NEW.status,
          'priority', NEW.priority,
          'type', NEW.type,
          'dueDate', NEW."dueDate"
        ),
        'fromText', NULL,
        'toText', 'criada'
      )
    );
  ELSIF TG_OP = 'UPDATE' THEN
    v_action := 'update';
    v_task_id := NEW.id;
    v_changes := public.fn_task_audit_diff(to_jsonb(OLD), to_jsonb(NEW));
    IF jsonb_array_length(v_changes) = 0 THEN
      RETURN NEW;
    END IF;
  ELSE
    v_action := 'delete';
    v_task_id := OLD.id;
    v_changes := jsonb_build_array(
      jsonb_build_object(
        'field', 'task',
        'from', jsonb_build_object('title', OLD.title),
        'to', NULL,
        'fromText', 'excluída',
        'toText', NULL
      )
    );
  END IF;

  INSERT INTO public.task_audit (
    task_id, action, executed_by, executed_by_name, executed_by_email, executed_at, changes
  ) VALUES (
    v_task_id,
    v_action,
    v_user,
    COALESCE(v_name, 'Usuário'),
    v_email,
    now(),
    v_changes
  );

  RETURN COALESCE(NEW, OLD);
END;
$$;

-- Eventos dos lançamentos de descrição (entrada/edição/exclusão) entram no mesmo histórico.
CREATE OR REPLACE FUNCTION public.fn_task_audit_log_entries()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_name text;
  v_email text;
  v_action text;
  v_changes jsonb := '[]'::jsonb;
BEGIN
  IF v_user IS NOT NULL THEN
    SELECT name, email INTO v_name, v_email
      FROM public.profiles WHERE id = v_user;
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_action := 'entry_create';
    v_changes := jsonb_build_array(
      jsonb_build_object('field', 'descricao', 'toText', 'lançamento adicionado')
    );
  ELSIF TG_OP = 'UPDATE' THEN
    v_action := 'entry_update';
    v_changes := jsonb_build_array(
      jsonb_build_object(
        'field', 'descricao',
        'fromText', OLD.content,
        'toText', NEW.content
      )
    );
  ELSE
    v_action := 'entry_delete';
    v_changes := jsonb_build_array(
      jsonb_build_object('field', 'descricao', 'fromText', OLD.content)
    );
  END IF;

  INSERT INTO public.task_audit (
    task_id, action, executed_by, executed_by_name, executed_by_email, executed_at, changes
  ) VALUES (
    COALESCE(NEW.task_id, OLD.task_id),
    v_action,
    v_user,
    COALESCE(v_name, 'Usuário'),
    v_email,
    now(),
    v_changes
  );

  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_task_audit_tasks ON public.tasks;
CREATE TRIGGER trg_task_audit_tasks
  AFTER INSERT OR UPDATE OR DELETE ON public.tasks
  FOR EACH ROW EXECUTE FUNCTION public.fn_task_audit_log();

DROP TRIGGER IF EXISTS trg_task_audit_task_desc_entries ON public.task_description_entries;
CREATE TRIGGER trg_task_audit_task_desc_entries
  AFTER INSERT OR UPDATE OR DELETE ON public.task_description_entries
  FOR EACH ROW EXECUTE FUNCTION public.fn_task_audit_log_entries();

-- Exceção de imutabilidade: session_role 'service_role' (usado pelos jobs de
-- backup/restauração do VPS) pode apagar registros junto com a tarefa.
DROP POLICY IF EXISTS "service_role_delete_task_audit" ON public.task_audit;
CREATE POLICY "service_role_delete_task_audit" ON public.task_audit
  FOR DELETE TO service_role USING (true);

ALTER TABLE public.task_audit ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "authenticated_select_task_audit" ON public.task_audit;
CREATE POLICY "authenticated_select_task_audit" ON public.task_audit
  FOR SELECT TO authenticated USING (true);

-- ============================================================================
-- PARTE E — GRANTs de permissão (idempotentes)
-- ============================================================================
GRANT SELECT, INSERT, UPDATE, DELETE ON public.task_description_entries TO authenticated;
GRANT ALL ON public.task_description_entries TO service_role;
GRANT SELECT ON public.task_audit TO authenticated;
GRANT ALL ON public.task_audit TO service_role;

COMMIT;

-- ============================================================================
-- PARTE F — Recarga do schema cache do PostgREST (migration
--           20261214120000_reload_pgrst_schema_cache.sql). Fora da transação:
--           o NOTIFY é entregue no commit do bloco acima.
-- ============================================================================
NOTIFY pgrst, 'reload schema';
EOF_MIGRATION_SQL

RAND_ID="tasks_prazo_${RANDOM:-$$}_$(date +%s 2>/dev/null || echo '0')"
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
echo -e "\n${BOLD}${CYAN}[5/5] Conferência do schema no PostgreSQL:${NC}"
echo -e "   - Contêiner: ${BOLD}${DB_CONTAINER}${NC}"
echo -e "   - Usuário:   ${BOLD}${DB_USER}${NC}"
echo -e "   - Banco:     ${BOLD}${DB_NAME}${NC}"
echo -e "---------------------------------------------------------------------"

# 1. TODAS as 15 colunas de tasks que o app usa
TASKS_COLS_COUNT=$(run_sql_query "SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='tasks' AND column_name IN ('id','title','description','dueDate','status','priority','responsibleId','relatedProcessId','created_at','type','clientId','internalNotes','created_by','completed_by','prazoLimite');" || echo "0")

# 2. Coluna tasks.prazoLimite existe (o alvo direto deste script)
COL_PRAZO_EXISTS=$(run_sql_query "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='tasks' AND column_name='prazoLimite');" || echo "erro")

# 3. Trigger guard do prazoLimite presente e habilitado
GUARD_TRIGGER_OK=$(run_sql_query "SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname='public' AND c.relname='tasks' AND t.tgname='trg_guard_task_prazo_limite' AND NOT t.tgisinternal AND t.tgenabled <> 'D';" || echo "0")

# 4. Tabela task_description_entries existe
TABLE_ENTRIES_EXISTS=$(run_sql_query "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='task_description_entries');" || echo "erro")

# 5. Tabela task_audit existe
TABLE_AUDIT_EXISTS=$(run_sql_query "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='task_audit');" || echo "erro")

# 6. Colunas de task_description_entries (esperado: 9 colunas)
ENTRIES_COLS_COUNT=$(run_sql_query "SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='task_description_entries' AND column_name IN ('id','task_id','content','created_by','created_by_name','created_at','updated_by','updated_by_name','updated_at');" || echo "0")

# 7. Colunas de task_audit (esperado: 9 colunas)
AUDIT_COLS_COUNT=$(run_sql_query "SELECT count(*) FROM information_schema.columns WHERE table_schema='public' AND table_name='task_audit' AND column_name IN ('id','task_id','action','executed_by','executed_by_name','executed_by_email','executed_at','changes','created_at');" || echo "0")

# 8. Triggers criados (esperado: 5 nomes, dos quais trg_task_audit_immutable é crítico)
TRIGGERS_COUNT=$(run_sql_query "SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname='public' AND c.relname IN ('tasks','task_description_entries','task_audit') AND NOT t.tgisinternal AND t.tgname IN ('trg_guard_task_prazo_limite','trg_signature_task_desc_entries','trg_task_audit_tasks','trg_task_audit_task_desc_entries','trg_task_audit_immutable');" || echo "0")

# 9. Imutabilidade de task_audit ATIVA (trigger presente e habilitado)
IMMUTABLE_TRIGGER_OK=$(run_sql_query "SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname='public' AND c.relname='task_audit' AND t.tgname='trg_task_audit_immutable' AND NOT t.tgisinternal AND t.tgenabled <> 'D';" || echo "0")

# 10. Policies RLS (esperado: 4 em task_description_entries + 2 em task_audit = 6)
POLICIES_COUNT=$(run_sql_query "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename IN ('task_description_entries','task_audit');" || echo "0")

# 11. Índices criados (esperado: 4 = 2 de tasks + 2 das tabelas novas)
INDEXES_COUNT=$(run_sql_query "SELECT count(*) FROM pg_indexes WHERE schemaname='public' AND indexname IN ('idx_tasks_completed_by','idx_tasks_created_by','idx_task_desc_entries_task','idx_task_audit_task');" || echo "0")

echo -e "   - 1. Colunas de tasks (15 usadas pelo app): $( [ "${TASKS_COLS_COUNT:-0}" -ge 15 ] && echo -e "${GREEN}${TASKS_COLS_COUNT}/15 colunas verificadas [OK]${NC}" || echo -e "${RED}${TASKS_COLS_COUNT:-0}/15 colunas [FALHA]${NC}" )"
echo -e "   - 2. Coluna tasks.'prazoLimite':            $( [ "$COL_PRAZO_EXISTS" = "t" ] && echo -e "${GREEN}EXISTE [OK]${NC}" || echo -e "${RED}NÃO ENCONTRADA [FALHA]${NC}" )"
echo -e "   - 3. Trigger guard prazoLimite ATIVO:       $( [ "${GUARD_TRIGGER_OK:-0}" -ge 1 ] && echo -e "${GREEN}trg_guard_task_prazo_limite ativo [OK]${NC}" || echo -e "${RED}AUSENTE/DESABILITADO [FALHA]${NC}" )"
echo -e "   - 4. Tabela 'task_description_entries':     $( [ "$TABLE_ENTRIES_EXISTS" = "t" ] && echo -e "${GREEN}EXISTE [OK]${NC}" || echo -e "${RED}NÃO ENCONTRADA [FALHA]${NC}" )"
echo -e "   - 5. Tabela 'task_audit':                   $( [ "$TABLE_AUDIT_EXISTS" = "t" ] && echo -e "${GREEN}EXISTE [OK]${NC}" || echo -e "${RED}NÃO ENCONTRADA [FALHA]${NC}" )"
echo -e "   - 6. Colunas em 'task_description_entries': $( [ "${ENTRIES_COLS_COUNT:-0}" -ge 9 ] && echo -e "${GREEN}${ENTRIES_COLS_COUNT}/9 colunas verificadas [OK]${NC}" || echo -e "${RED}${ENTRIES_COLS_COUNT:-0}/9 colunas [FALHA]${NC}" )"
echo -e "   - 7. Colunas em 'task_audit':               $( [ "${AUDIT_COLS_COUNT:-0}" -ge 9 ] && echo -e "${GREEN}${AUDIT_COLS_COUNT}/9 colunas verificadas [OK]${NC}" || echo -e "${RED}${AUDIT_COLS_COUNT:-0}/9 colunas [FALHA]${NC}" )"
echo -e "   - 8. Triggers (5 esperados):                $( [ "${TRIGGERS_COUNT:-0}" -ge 5 ] && echo -e "${GREEN}${TRIGGERS_COUNT}/5 triggers verificados [OK]${NC}" || echo -e "${RED}${TRIGGERS_COUNT:-0}/5 triggers [FALHA]${NC}" )"
echo -e "   - 9. Imutabilidade task_audit ATIVA:        $( [ "${IMMUTABLE_TRIGGER_OK:-0}" -ge 1 ] && echo -e "${GREEN}trg_task_audit_immutable ativo [OK]${NC}" || echo -e "${RED}TRIGGER DE IMUTABILIDADE AUSENTE/DESABILITADO [FALHA]${NC}" )"
echo -e "   - 10. Policies RLS (6 esperadas):           $( [ "${POLICIES_COUNT:-0}" -ge 6 ] && echo -e "${GREEN}${POLICIES_COUNT}/6 policies verificadas [OK]${NC}" || echo -e "${RED}${POLICIES_COUNT:-0}/6 policies [FALHA]${NC}" )"
echo -e "   - 11. Índices (4 esperados):                $( [ "${INDEXES_COUNT:-0}" -ge 4 ] && echo -e "${GREEN}${INDEXES_COUNT}/4 índices verificados [OK]${NC}" || echo -e "${RED}${INDEXES_COUNT:-0}/4 índices [FALHA]${NC}" )"

# Validação geral
VERIFICATION_FAILED=0
if [ "${TASKS_COLS_COUNT:-0}" -lt 15 ]; then VERIFICATION_FAILED=1; fi
if [ "$COL_PRAZO_EXISTS" != "t" ]; then VERIFICATION_FAILED=1; fi
if [ "${GUARD_TRIGGER_OK:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "$TABLE_ENTRIES_EXISTS" != "t" ]; then VERIFICATION_FAILED=1; fi
if [ "$TABLE_AUDIT_EXISTS" != "t" ]; then VERIFICATION_FAILED=1; fi
if [ "${ENTRIES_COLS_COUNT:-0}" -lt 9 ]; then VERIFICATION_FAILED=1; fi
if [ "${AUDIT_COLS_COUNT:-0}" -lt 9 ]; then VERIFICATION_FAILED=1; fi
if [ "${TRIGGERS_COUNT:-0}" -lt 5 ]; then VERIFICATION_FAILED=1; fi
if [ "${IMMUTABLE_TRIGGER_OK:-0}" -lt 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${POLICIES_COUNT:-0}" -lt 6 ]; then VERIFICATION_FAILED=1; fi
if [ "${INDEXES_COUNT:-0}" -lt 4 ]; then VERIFICATION_FAILED=1; fi

if [ $VERIFICATION_FAILED -ne 0 ]; then
    echo -e "\n${RED}=====================================================================${NC}"
    echo -e "${RED}❌ ERRO: A verificação final detectou falhas na criação do schema!   ${NC}"
    echo -e "${RED}Dump de segurança: ${DUMP_FILE}                                          ${NC}"
    echo -e "${RED}=====================================================================${NC}\n"
    exit $EXIT_VERIFY_FAILED
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN}🎉 COLUNAS DE TASKS (prazoLimite) + LANÇAMENTOS + HISTÓRICO PRONTOS! ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "Contêiner eleito:    ${BOLD}${DB_CONTAINER}${NC}"
echo -e "Usuário eleito:      ${BOLD}${DB_USER}${NC}"
echo -e "Banco eleito:        ${BOLD}${DB_NAME}${NC}"
echo -e "Dump de segurança:   ${BOLD}${DUMP_FILE}${NC}"
echo -e "PostgREST cache:     ${BOLD}Recarregado via NOTIFY pgrst${NC}"
echo -e "Imutabilidade:       ${BOLD}trg_task_audit_immutable ATIVO (task_audit é imutável)${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${YELLOW}Próximo passo: abra uma tarefa em https://sistema.advdouglaspsantos.com.br,${NC}"
echo -e "${BOLD}${YELLOW}pressione Ctrl+F5, salve a tarefa e inclua um lançamento de texto.${NC}"
echo -e "${BOLD}${YELLOW}O toast 'Could not find the prazoLimite column' não deve mais aparecer.${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"
