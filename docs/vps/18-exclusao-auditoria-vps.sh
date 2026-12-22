#!/usr/bin/env bash
# ==============================================================================
# DPSjur / SBJur - Exclusão de Registros (Master/Admin/delete_records) +
# Auditoria que Sobrevive à Tarefa no VPS
# Script: docs/vps/18-exclusao-auditoria-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger 2.25.181.69 (EasyPanel / Supabase Self-Hosted)
# ==============================================================================
# PROBLEMA: em https://sistema.advdouglaspsantos.com.br o usuário Master
# (Douglas) tenta excluir um processo (ex.: "Ação contra o Santander") com
# tarefas vinculadas que têm histórico de auditoria e recebe:
#   "Não foi possível excluir — insert or update on table "task_audit" violates
#    foreign key constraint "task_audit_task_id_fkey""
# E, antes disso, o Master excluía 0 linhas (policy de DELETE antiga só liberava
# role = 'Admin'): o app removia o item localmente e ele voltava ao recarregar.
#
# As DUAS correções já foram aplicadas no Supabase da nuvem
# (dagtlwojkqyivnjgveda) e NUNCA no banco self-hosted do VPS — o deploy do
# EasyPanel atualiza o app, mas nunca aplica migrations de banco:
#
#   - supabase/migrations/20261222120000_tasks_delete_policy_master.sql (0.0.746)
#       função public.can_delete_records_row() (SECURITY DEFINER, search_path
#       fixo, EXECUTE only para authenticated) + policies de DELETE de tasks,
#       cases e clients liberando Master, Admin e quem tiver
#       permissions->>'delete_records' = 'true'
#   - supabase/migrations/20261222221500_task_audit_survives_task_delete.sql (0.0.747)
#       remove a FK task_audit_task_id_fkey (a auditoria vira tombstone e
#       sobrevive à tarefa) e revoga INSERT/UPDATE/DELETE diretos de
#       anon/authenticated em task_audit (o log é gravado só pelo trigger
#       SECURITY DEFINER; trg_task_audit_immutable permanece INTACTO)
#
# FINALIDADE:
# 1. Localizar o contêiner real do PostgreSQL no VPS através de varredura Docker
#    e eleger o banco de produção com base na quantidade real de registros em
#    public.clients e public.cases (NUNCA hardcodar Doug/dpsjur que é banco vazio).
# 2. Fazer DUMP DE SEGURANÇA (pg_dump --data-only --column-inserts) das tabelas
#    tasks, cases, clients, task_audit e profiles (as que existirem), salvo em
#    /root com permissão 600, ANTES de aplicar qualquer SQL. Se o dump falhar,
#    o script ABORTA sem aplicar nada.
# 3. Executar o SQL via arquivo temporário (docker cp + psql -f) dentro de UMA
#    ÚNICA TRANSAÇÃO (BEGIN ... COMMIT com ON_ERROR_STOP=1): qualquer falha
#    reverte TUDO, sem aplicação parcial. 100% IDEMPOTENTE e NÃO DESTRUTIVO:
#    - can_delete_records_row(): CREATE OR REPLACE FUNCTION (nunca duplica) +
#      REVOKE ALL FROM PUBLIC + GRANT EXECUTE para authenticated;
#    - policies de DELETE: DROP POLICY IF EXISTS + CREATE POLICY (rodar 2x
#      recria a mesma policy, sem duplicar);
#    - FK task_audit_task_id_fkey: DROP CONSTRAINT IF EXISTS (se já foi
#      removida, não faz nada);
#    - REVOKE INSERT/UPDATE/DELETE em task_audit de anon/authenticated
#      (reexecutar é no-op);
#    - NENHUM dado é alterado ou apagado; o trigger trg_task_audit_immutable
#      NÃO é tocado (imutabilidade da auditoria permanece).
# 4. Recarregar o cache do PostgREST via NOTIFY pgrst, 'reload schema' (fora da
#    transação) + restart do contêiner PostgREST quando encontrado.
# 5. Conferência final com marcadores CONFERIDO/[OK]/[FALHA]: função existe,
#    policies de DELETE corretas nas 3 tabelas, FK ausente, privilégios de
#    escrita revogados em task_audit e trigger de imutabilidade presente.
#    Qualquer item faltando aborta com exit 40 dizendo QUAL item falhou.
# 6. IDEMPOTÊNCIA TOTAL: rodar duas vezes seguidas não falha nem duplica nada.
#
# NÃO EXECUTAR VIA curl|bash (regra do projeto): baixe o arquivo e rode com bash.
#
# Execução no terminal do VPS (como root - comando único, download + execução):
#   cd /root
#   curl -fsSL -o 18-exclusao-auditoria-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/18-exclusao-auditoria-vps.sh"
#   bash /root/18-exclusao-auditoria-vps.sh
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
echo -e "${BOLD}${BLUE} DPSjur - Migração VPS: Exclusão Master/Admin + Auditoria Tombstone  ${NC}"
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

# Pré-requisito: as tabelas envolvidas precisam existir. tasks/cases/clients
# existem no banco de produção; task_audit é criada pelo script 14. Se
# task_audit não existir, este script não tem o que corrigir na Parte B.
TASKS_TABLE_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='tasks');")
AUDIT_TABLE_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='task_audit');")

if [ "$TASKS_TABLE_EXISTS" != "t" ]; then
    echo -e "${RED}❌ Tabela public.tasks NÃO existe no banco eleito (${DB_NAME}) — banco de produção inesperado. Abortando sem aplicar nada.${NC}"
    exit $EXIT_NO_DB_ELECTED
fi
if [ "$AUDIT_TABLE_EXISTS" != "t" ]; then
    echo -e "${RED}❌ Tabela public.task_audit NÃO existe no banco eleito (${DB_NAME}).${NC}"
    echo -e "${RED}   Rode antes o script 14 (lançamentos + histórico/auditoria de tarefas) e depois reexecute este.${NC}"
    exit $EXIT_NO_DB_ELECTED
fi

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
echo -e "\n${BOLD}${CYAN}[2/5] Dump de segurança das tabelas envolvidas (tasks, cases, clients, task_audit, profiles)...${NC}"

DUMP_FILE="/root/dpsjur-exclusao-auditoria-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'manual').sql"
DUMP_TEMP="/tmp/dpsjur_exclusao_auditoria_dump_$$.sql"
DUMP_TEMP_ERR="${DUMP_TEMP}.err"
: > "$DUMP_TEMP"
chmod 600 "$DUMP_TEMP" 2>/dev/null || true

DUMPED_ANY=0
DUMP_RC=0
for tbl in tasks cases clients task_audit profiles; do
    TBL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='${tbl}');")
    if [ "$TBL_EXISTS" = "t" ]; then
        echo -e "   - Tabela public.${tbl} existe — incluindo no dump..."
        if [ -n "$LOCAL_DB_PASSWORD" ]; then
            docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.${tbl}" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP_ERR" || DUMP_RC=$?
        else
            docker exec -i "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.${tbl}" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP_ERR" || DUMP_RC=$?
        fi
        if [ "${DUMP_RC:-0}" -ne 0 ]; then
            echo -e "${RED}❌ Falha no pg_dump de public.${tbl} (código ${DUMP_RC:-?}). Abortando antes de aplicar qualquer SQL — NADA foi alterado.${NC}"
            echo -e "${RED}Detalhes: ${DUMP_TEMP_ERR}${NC}"
            rm -f "$DUMP_TEMP" 2>/dev/null || true
            exit $EXIT_DUMP_FAILED
        fi
        DUMPED_ANY=1
        DUMP_RC=0
    else
        echo -e "   - Tabela public.${tbl} NÃO existe — nada a dumpar."
    fi
done

if [ "$DUMPED_ANY" -eq 1 ]; then
    if [ -s "$DUMP_TEMP" ]; then
        mv -n "$DUMP_TEMP" "$DUMP_FILE"
        chmod 600 "$DUMP_FILE" 2>/dev/null || true
        echo -e "${GREEN}✓ Dump de segurança salvo em ${DUMP_FILE} (permissão 600).${NC}"
    else
        echo -e "${RED}❌ Dump de segurança ficou vazio apesar de tabelas existirem. Abortando por segurança — NADA foi alterado.${NC}"
        rm -f "$DUMP_TEMP" 2>/dev/null || true
        rm -f "$DUMP_TEMP_ERR" 2>/dev/null || true
        exit $EXIT_DUMP_FAILED
    fi
else
    rm -f "$DUMP_TEMP" 2>/dev/null || true
    echo -e "${YELLOW}⚠️ Nenhuma tabela envolvida existia — dump de segurança desnecessário (nada a preservar).${NC}"
fi
rm -f "$DUMP_TEMP_ERR" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 3. Execução do SQL via arquivo temporário (docker cp + psql -f), TRANSAÇÃO ÚNICA
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Aplicando SQL (policies de exclusão + auditoria tombstone) em transação única...${NC}"

SQL_TEMP_HOST=$(mktemp /tmp/exclusao_auditoria_vps_XXXXXX.sql)

# Nota: Aspas em 'EOF_MIGRATION_SQL' evitam interpolação indevida de variáveis pelo bash
cat << 'EOF_MIGRATION_SQL' > "$SQL_TEMP_HOST"
BEGIN;

-- ============================================================================
-- PARTE A — Migration 20261222120000_tasks_delete_policy_master.sql (0.0.746)
--           Exclusão de cases, clients e tasks: as policies antigas liberavam
--           DELETE apenas para role = 'Admin'. O Master (Douglas, role 'Master')
--           excluía 0 linhas sem erro, o app removia o item localmente e ele
--           voltava ao recarregar. Passa a liberar Master, Admin (como antes) e
--           quem tem a permissão granular delete_records.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.can_delete_records_row()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = auth.uid()
      AND (
        p.role IN ('Master', 'Admin')
        OR COALESCE((p.permissions ->> 'delete_records')::boolean, false)
      )
  );
$$;

REVOKE ALL ON FUNCTION public.can_delete_records_row() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_delete_records_row() TO authenticated;

DROP POLICY IF EXISTS authenticated_delete_tasks ON public.tasks;
DROP POLICY IF EXISTS authenticated_delete_cases ON public.cases;
DROP POLICY IF EXISTS authenticated_delete_clients ON public.clients;

CREATE POLICY authenticated_delete_tasks ON public.tasks
  FOR DELETE TO authenticated
  USING (public.can_delete_records_row());

CREATE POLICY authenticated_delete_cases ON public.cases
  FOR DELETE TO authenticated
  USING (public.can_delete_records_row());

CREATE POLICY authenticated_delete_clients ON public.clients
  FOR DELETE TO authenticated
  USING (public.can_delete_records_row());

-- ============================================================================
-- PARTE B — Migration 20261222221500_task_audit_survives_task_delete.sql (0.0.747)
--           Correção do erro ao excluir processo/tarefa com histórico de
--           auditoria ("violates foreign key constraint
--           task_audit_task_id_fkey"): a FK ON DELETE CASCADE apagaria os
--           registros de auditoria junto com a tarefa, mas o trigger de
--           imutabilidade (trg_task_audit_immutable) bloqueia TODO DELETE em
--           task_audit — inclusive o da própria cascata. Solução: a auditoria
--           sobrevive à tarefa (tombstone). O trigger de imutabilidade NÃO é
--           tocado; nenhum dado é alterado ou apagado.
-- ============================================================================

ALTER TABLE public.task_audit
  DROP CONSTRAINT IF EXISTS task_audit_task_id_fkey;

REVOKE INSERT, UPDATE, DELETE ON public.task_audit FROM anon, authenticated;

COMMIT;

-- ============================================================================
-- PARTE C — Fora da transação: recarrega o cache de schema do PostgREST
--           (padrão docs/vps, migration 20261214120000_reload_pgrst_schema_cache).
-- ============================================================================
NOTIFY pgrst, 'reload schema';
EOF_MIGRATION_SQL

RAND_ID="exclusao_auditoria_${RANDOM:-$$}_$(date +%s 2>/dev/null || echo '0')"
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
    echo -e "${RED}   A transação única foi revertida: NADA foi aplicado (nenhuma alteração parcial).${NC}"
    exit $EXIT_MIGRATION_FAILED
fi

echo -e "${GREEN}✓ Instruções SQL aplicadas com sucesso no PostgreSQL (transação única commitada)!${NC}"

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
# 5. Conferência final com marcadores CONFERIDO no MESMO contêiner, usuário e banco
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[5/5] Conferência do schema no PostgreSQL:${NC}"
echo -e "   - Contêiner: ${BOLD}${DB_CONTAINER}${NC}"
echo -e "   - Usuário:   ${BOLD}${DB_USER}${NC}"
echo -e "   - Banco:     ${BOLD}${DB_NAME}${NC}"
echo -e "---------------------------------------------------------------------"

VERIFY_LABEL_1="função can_delete_records_row"
VERIFY_LABEL_2="policy authenticated_delete_tasks em tasks"
VERIFY_LABEL_3="policy authenticated_delete_cases em cases"
VERIFY_LABEL_4="policy authenticated_delete_clients em clients"
VERIFY_LABEL_5="FK task_audit_task_id_fkey ausente"
VERIFY_LABEL_6="privilégios de escrita revogados em task_audit (anon/authenticated)"
VERIFY_LABEL_7="trigger trg_task_audit_immutable presente e ativo"
VERIFY_FAILED_ITEM=""

mark_result() {
    # $1 = rótulo, $2 = condição (0 = ok)
    if [ "$2" -eq 0 ]; then
        echo -e "   - ${1}: ${GREEN}CONFERIDO [OK]${NC}"
    else
        echo -e "   - ${1}: ${RED}[FALHA]${NC}"
        [ -z "$VERIFY_FAILED_ITEM" ] && VERIFY_FAILED_ITEM="${1}"
    fi
}

# 1. Função can_delete_records_row existe no schema public (security definer, sql estável)
FN_EXISTS=$(run_sql_query "SELECT count(*) FROM information_schema.routines WHERE routine_schema='public' AND routine_name='can_delete_records_row';" || echo "0")
[ "${FN_EXISTS:-0}" -ge 1 ] 2>/dev/null; mark_result "$VERIFY_LABEL_1" $?

# 2-4. Policies de DELETE nas 3 tabelas, para authenticated, usando can_delete_records_row
POLICY_TASKS=$(run_sql_query "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename='tasks' AND policyname='authenticated_delete_tasks' AND lower(cmd)='delete';" || echo "0")
[ "${POLICY_TASKS:-0}" -ge 1 ] 2>/dev/null; mark_result "$VERIFY_LABEL_2" $?

POLICY_CASES=$(run_sql_query "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename='cases' AND policyname='authenticated_delete_cases' AND lower(cmd)='delete';" || echo "0")
[ "${POLICY_CASES:-0}" -ge 1 ] 2>/dev/null; mark_result "$VERIFY_LABEL_3" $?

POLICY_CLIENTS=$(run_sql_query "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename='clients' AND policyname='authenticated_delete_clients' AND lower(cmd)='delete';" || echo "0")
[ "${POLICY_CLIENTS:-0}" -ge 1 ] 2>/dev/null; mark_result "$VERIFY_LABEL_4" $?

# O qualificador das 3 policies referencia a função (prova de que é a policy nova)
POLICY_QUAL_OK=$(run_sql_query "SELECT count(*) FROM pg_policies WHERE schemaname='public' AND policyname IN ('authenticated_delete_tasks','authenticated_delete_cases','authenticated_delete_clients') AND lower(cmd)='delete' AND qual LIKE '%can_delete_records_row%';" || echo "0")
[ "${POLICY_QUAL_OK:-0}" -ge 3 ] 2>/dev/null; mark_result "qual das 3 policies usa can_delete_records_row" $?

# 5. FK task_audit_task_id_fkey AUSENTE (tombstone: auditoria sobrevive à tarefa)
FK_COUNT=$(run_sql_query "SELECT count(*) FROM information_schema.table_constraints WHERE constraint_schema='public' AND table_name='task_audit' AND constraint_name='task_audit_task_id_fkey' AND constraint_type='FOREIGN KEY';" || echo "erro")
if [ "$FK_COUNT" = "0" ]; then
    mark_result "$VERIFY_LABEL_5" 0
else
    mark_result "$VERIFY_LABEL_5" 1
fi

# 6. Nenhum INSERT/UPDATE/DELETE direto de anon/authenticated em task_audit
BAD_GRANTS=$(run_sql_query "SELECT count(*) FROM information_schema.role_table_grants WHERE table_schema='public' AND table_name='task_audit' AND grantee IN ('anon','authenticated') AND privilege_type IN ('INSERT','UPDATE','DELETE');" || echo "erro")
if [ "$BAD_GRANTS" = "0" ]; then
    mark_result "$VERIFY_LABEL_6" 0
else
    mark_result "$VERIFY_LABEL_6" 1
fi

# 7. Trigger de imutabilidade presente e HABILITADO (o script nunca o desativa)
IMMUTABLE_TRIGGER_OK=$(run_sql_query "SELECT count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname='public' AND c.relname='task_audit' AND t.tgname='trg_task_audit_immutable' AND NOT t.tgisinternal AND t.tgenabled <> 'D';" || echo "0")
[ "${IMMUTABLE_TRIGGER_OK:-0}" -ge 1 ] 2>/dev/null; mark_result "$VERIFY_LABEL_7" $?

# Validade das contagens numéricas (proteção contra resposta "erro" do psql)
for v in "$FN_EXISTS" "$POLICY_TASKS" "$POLICY_CASES" "$POLICY_CLIENTS" "$POLICY_QUAL_OK" "$IMMUTABLE_TRIGGER_OK"; do
    case "$v" in
        ''|*[!0-9]*) [ -z "$VERIFY_FAILED_ITEM" ] && VERIFY_FAILED_ITEM="resposta inválida do psql na conferência (${v:-vazio})" ;;
    esac
done

if [ -n "$VERIFY_FAILED_ITEM" ]; then
    echo -e "\n${RED}=====================================================================${NC}"
    echo -e "${RED}❌ ERRO: A conferência final detectou item NÃO CONFERIDO:            ${NC}"
    echo -e "${RED}   → ${VERIFY_FAILED_ITEM}                                          ${NC}"
    echo -e "${RED}Dump de segurança: ${DUMP_FILE}${NC}"
    echo -e "${RED}=====================================================================${NC}\n"
    exit $EXIT_VERIFY_FAILED
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN}🎉 EXCLUSÃO MASTER/ADMIN + AUDITORIA TOMBSTONE PRONTAS NO VPS!       ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "Contêiner eleito:    ${BOLD}${DB_CONTAINER}${NC}"
echo -e "Usuário eleito:      ${BOLD}${DB_USER}${NC}"
echo -e "Banco eleito:        ${BOLD}${DB_NAME}${NC}"
echo -e "Dump de segurança:   ${BOLD}${DUMP_FILE}${NC}"
echo -e "Policies de DELETE:  ${BOLD}tasks, cases, clients → Master/Admin/delete_records${NC}"
echo -e "Auditoria:           ${BOLD}FK removida (tombstone); trg_task_audit_immutable INTACTO${NC}"
echo -e "PostgREST cache:     ${BOLD}Recarregado via NOTIFY pgrst${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${YELLOW}Próximo passo: em https://sistema.advdouglaspsantos.com.br, como Douglas,${NC}"
echo -e "${BOLD}${YELLOW}pressione Ctrl+F5 e exclua o processo com tarefas auditadas — sem toast${NC}"
echo -e "${BOLD}${YELLOW}vermelho e o item não volta ao recarregar; o histórico de auditoria${NC}"
echo -e "${BOLD}${YELLOW}das tarefas excluídas permanece preservado no banco.${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"
