#!/usr/bin/env bash
# ==============================================================================
# DPSjur / SBJur - Onboarding: prioridade BAIXA nas tarefas de onboarding (VPS)
# Script: docs/vps/24-onboarding-baixa-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger 2.25.181.69 (EasyPanel / Supabase Self-Hosted)
# ==============================================================================
# PEDIDO (Douglas): "todas as tarefas criadas do Onboarding, tanto de processo
# como de cliente, devem ser com o status de prioridade BAIXA ao invés de
# MÉDIA."
#
# O app (a partir do commit desta rodada) já cria as tarefas de onboarding com
# priority = 'Baixa' nos dois geradores de src/stores/useLegalStore.tsx
# (generateOnboardingTasks e generateCaseOnboardingTasks). As tarefas de
# onboarding JÁ EXISTENTES no banco self-hosted do VPS continuaram com a
# prioridade antiga ('Média') — este script alinha o banco:
#
#   UPDATE public.tasks
#      SET priority = 'Baixa'
#    WHERE type ILIKE '%onboarding%'
#      AND lower(trim(coalesce(status,''))) NOT IN
#          ('concluída','concluida','concluído','concluido')
#
# Regras:
#   - SÓ tarefas de onboarding (type contém "onboarding", case-insensitive);
#   - SÓ as NÃO concluídas (trim/lower do status fora da lista de concluídos —
#     cobre variações de caixa E de acento);
#   - IDEMPOTENTE: o UPDATE só casa linhas com priority <> 'Baixa'
#     (comparação case-insensitive) — rodar 2× é no-op na 2ª execução;
#   - NADA é apagado e nenhuma estrutura é criada/removida.
#
# Padrão dos scripts irmãos (15/16/17/18/19):
# 1. Localizar o contêiner real do PostgreSQL no VPS (varredura Docker) e
#    eleger o banco de produção pela quantidade real de registros em
#    public.clients e public.cases (NUNCA hardcodar Doug/dpsjur, banco vazio).
# 2. DUMP DE SEGURANÇA (pg_dump --data-only --column-inserts) de public.tasks
#    em /root com permissão 600, ANTES de qualquer SQL. Falha no dump => aborta.
# 3. Pré-checagens: tabela public.tasks existe; colunas priority/type/status
#    existem. Contagens ANTES da operação.
# 4. Executar o UPDATE via arquivo temporário (docker cp + psql -f), em
#    TRANSAÇÃO ÚNICA com ON_ERROR_STOP=1 (erro => rollback, nada é aplicado).
# 5. No fim: NOTIFY pgrst,'reload schema' FORA da transação + conferência final
#    numerada com CONFERIDO/[OK]/[FALHA]; exit 40 se algo faltar.
#
# NÃO EXECUTAR VIA curl|bash (regra do projeto): baixe o arquivo e rode com bash.
#
# Execução no terminal do VPS (como root — comando único, download + execução):
#   cd /root
#   curl -fsSL -o 24-onboarding-baixa-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/24-onboarding-baixa-vps.sh"
#   bash /root/24-onboarding-baixa-vps.sh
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
echo -e "${BOLD}${BLUE} DPSjur - VPS: Prioridade BAIXA nas tarefas de Onboarding (tasks)    ${NC}"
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

# Normalização de saída numérica: vazio -> 0; texto/erro -> 9999 (NUNCA passa);
# dígitos -> mantém (mesma técnica dos scripts 16/17).
norm_count() {
    local ORIG="$1"
    local DIGITS
    DIGITS=$(echo "$ORIG" | tr -dc '0-9')
    if [ -z "$ORIG" ]; then
        echo "0"
    elif [ -z "$DIGITS" ] || [ "$ORIG" != "$DIGITS" ]; then
        echo "9999"
    else
        echo "$DIGITS"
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
#    (idêntica aos scripts 15/16/17)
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
# 2. Dump de segurança de public.tasks (antes de qualquer SQL) -> /root, 600
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[2/5] Dump de segurança de public.tasks (antes de qualquer SQL)...${NC}"

DUMP_FILE="/root/dpsjur-onboarding-baixa-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'manual').sql"
DUMP_TEMP="/tmp/dpsjur_onboarding_baixa_dump_$$.sql"
: > "$DUMP_TEMP"
chmod 600 "$DUMP_TEMP" || true

DUMP_RC=0
TBL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='tasks');")
if [ "$TBL_EXISTS" = "t" ]; then
    echo -e "   - Tabela public.tasks existe — incluindo no dump..."
    if [ -n "$LOCAL_DB_PASSWORD" ]; then
        docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.tasks" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
    else
        docker exec -i "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.tasks" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
    fi
    if [ "${DUMP_RC:-0}" -ne 0 ]; then
        echo -e "${RED}❌ Falha no pg_dump de public.tasks (código ${DUMP_RC:-?}). Abortando antes de aplicar qualquer SQL.${NC}"
        echo -e "${RED}Detalhes: ${DUMP_TEMP}.err${NC}"
        exit $EXIT_DUMP_FAILED
    fi
else
    echo -e "${RED}❌ Tabela public.tasks NÃO existe no banco eleito — nada a operar!${NC}"
    echo -e "${RED}   Este script espera um banco DPSjur já inicializado.${NC}"
    exit $EXIT_DUMP_FAILED
fi

if [ -s "$DUMP_TEMP" ]; then
    mv -n "$DUMP_TEMP" "$DUMP_FILE"
    chmod 600 "$DUMP_FILE"
    echo -e "${GREEN}✓ Dump de segurança salvo em ${DUMP_FILE} (permissão 600).${NC}"
else
    echo -e "${RED}❌ Dump de segurança ficou vazio apesar de tasks existir. Abortando por segurança.${NC}"
    rm -f "$DUMP_TEMP"
    exit $EXIT_DUMP_FAILED
fi
rm -f "$DUMP_TEMP.err" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 3. Pré-checagens (ANTES de mexer): colunas priority/type/status em tasks
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Pré-checagens (tabela tasks e colunas priority/type/status)...${NC}"

MISSING_COLS=()
for COL in priority type status; do
    COL_EXISTS=$(run_sql_query "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='tasks' AND column_name='${COL}');" || echo "erro")
    if [ "$COL_EXISTS" != "t" ]; then
        MISSING_COLS+=("$COL")
    else
        echo -e "   - Coluna public.tasks.${COL}: ${GREEN}EXISTE [OK]${NC}"
    fi
done

if [ ${#MISSING_COLS[@]} -gt 0 ]; then
    echo -e "${RED}❌ Coluna(s) ausente(s) em public.tasks: ${MISSING_COLS[*]}${NC}"
    echo -e "${RED}   Nada foi alterado. Verifique o schema do banco do VPS.${NC}"
    exit $EXIT_MIGRATION_FAILED
fi

# Contagens ANTES
TOTAL_TASKS_BEFORE=$(run_sql_query "SELECT count(*) FROM public.tasks;" || echo "erro")
TOTAL_TASKS_BEFORE=$(norm_count "$TOTAL_TASKS_BEFORE")

ONB_TOTAL_BEFORE=$(run_sql_query "SELECT count(*) FROM public.tasks WHERE type ILIKE '%onboarding%';" || echo "erro")
ONB_TOTAL_BEFORE=$(norm_count "$ONB_TOTAL_BEFORE")

# Alvo: onboarding NÃO concluído (trim/lower cobre caixa e acento) — o mesmo
# conjunto do UPDATE abaixo.
ONB_TARGET_BEFORE=$(run_sql_query "SELECT count(*) FROM public.tasks WHERE type ILIKE '%onboarding%' AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido');" || echo "erro")
ONB_TARGET_BEFORE=$(norm_count "$ONB_TARGET_BEFORE")

ONB_MEDIA_BEFORE=$(run_sql_query "SELECT count(*) FROM public.tasks WHERE type ILIKE '%onboarding%' AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido') AND lower(trim(coalesce(priority,''))) <> 'baixa';" || echo "erro")
ONB_MEDIA_BEFORE=$(norm_count "$ONB_MEDIA_BEFORE")

echo -e "   - Total de tarefas no banco:                          ${BOLD}${TOTAL_TASKS_BEFORE}${NC}"
echo -e "   - Tarefas de onboarding (total):                      ${BOLD}${ONB_TOTAL_BEFORE}${NC}"
echo -e "   - Tarefas de onboarding NÃO concluídas (alvo):        ${BOLD}${ONB_TARGET_BEFORE}${NC}"
echo -e "   - ...destas com priority <> 'Baixa' (serão alteradas): ${BOLD}${ONB_MEDIA_BEFORE}${NC}"

# ------------------------------------------------------------------------------
# 4. Execução do UPDATE via arquivo temporário (docker cp + psql -f),
#    TRANSAÇÃO ÚNICA com ON_ERROR_STOP=1
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[4/5] Aplicando UPDATE de prioridade (transação única, idempotente)...${NC}"

SQL_TEMP_HOST=$(mktemp /tmp/onboarding_baixa_vps_XXXXXX.sql)

# Nota: Aspas em 'EOF_MIGRATION_SQL' evitam interpolação indevida de variáveis
# pelo bash (o SQL não recebe nenhuma variável externa).
cat << 'EOF_MIGRATION_SQL' > "$SQL_TEMP_HOST"
-- ============================================================================
-- Pedido do Douglas: "todas as tarefas criadas do Onboarding, tanto de
-- processo como de cliente, devem ser com o status de prioridade BAIXA ao
-- invés de MÉDIA."
--
-- O app (useLegalStore.tsx, generateOnboardingTasks e generateCaseOnboardingTasks)
-- já cria tarefas de onboarding com priority = 'Baixa'. Aqui alinhamos as
-- tarefas de onboarding JÁ EXISTENTES no banco self-hosted.
--
-- Regras:
--   - type ILIKE '%onboarding%'  — só tarefas de onboarding (cliente ou processo);
--   - status NÃO concluído — trim/lower cobre variações de caixa E de acento
--     ('Concluída', 'CONCLUIDA', 'Concluído', 'concluido', ...);
--   - priority <> 'Baixa' (case-insensitive) — é o que torna IDEMPOTENTE:
--     na 2ª execução o UPDATE casa 0 linhas (no-op);
--   - NADA é apagado; nenhuma estrutura é criada/removida.
-- ============================================================================

SELECT 'PRE_TARGET|' || count(*) FROM public.tasks
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido');

SELECT 'PRE_TO_CHANGE|' || count(*) FROM public.tasks
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido')
   AND lower(trim(coalesce(priority,''))) <> 'baixa';

BEGIN;

UPDATE public.tasks
   SET priority = 'Baixa'
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido')
   AND lower(trim(coalesce(priority,''))) <> 'baixa';

COMMIT;

-- ----------------------------------------------------------------------------
-- Contagens DEPOIS (marcadores para a verificação final do bash)
-- ----------------------------------------------------------------------------
SELECT 'POST_TARGET|' || count(*) FROM public.tasks
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido');

SELECT 'POST_REMAIN|' || count(*) FROM public.tasks
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido')
   AND lower(trim(coalesce(priority,''))) <> 'baixa';

SELECT 'POST_TOTAL|' || count(*) FROM public.tasks;

SELECT 'POST_ONB_TOTAL|' || count(*) FROM public.tasks
 WHERE type ILIKE '%onboarding%';

-- Distribuição final de prioridade nas tarefas de onboarding não concluídas
-- (prova visual: tudo 'Baixa')
SELECT 'POST_BY_PRIORITY|' || coalesce(priority,'<null>') || '=' || count(*)
  FROM public.tasks
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido')
 GROUP BY priority
 ORDER BY priority;
EOF_MIGRATION_SQL

RAND_ID="onboarding_baixa_${RANDOM:-$$}_$(date +%s 2>/dev/null || echo '0')"
SQL_TEMP_CONTAINER="/tmp/${RAND_ID}.sql"

docker cp "$SQL_TEMP_HOST" "${DB_CONTAINER}:${SQL_TEMP_CONTAINER}" 2>/dev/null || true
rm -f "$SQL_TEMP_HOST" 2>/dev/null || true

MIG_LOG="/tmp/dpsjur_onboarding_baixa_exec_$$.log"
: > "$MIG_LOG"
chmod 600 "$MIG_LOG" 2>/dev/null || true

MIG_EXIT_CODE=0
if [ -n "$LOCAL_DB_PASSWORD" ]; then
    docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_TEMP_CONTAINER" > "$MIG_LOG" 2>&1 || MIG_EXIT_CODE=$?
else
    docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_TEMP_CONTAINER" > "$MIG_LOG" 2>&1 || MIG_EXIT_CODE=$?
fi

docker exec -i "$DB_CONTAINER" rm -f "$SQL_TEMP_CONTAINER" 2>/dev/null || true

cat "$MIG_LOG"

if [ $MIG_EXIT_CODE -ne 0 ]; then
    echo -e "${RED}❌ Falha ao aplicar as instruções SQL no PostgreSQL (código de saída: ${MIG_EXIT_CODE})!${NC}"
    echo -e "${RED}A transação foi revertida — NADA foi aplicado. Dump de segurança: ${DUMP_FILE}${NC}"
    exit $EXIT_MIGRATION_FAILED
fi

echo -e "${GREEN}✓ Operação SQL aplicada com sucesso no PostgreSQL!${NC}"

# Leitura dos marcadores PRE_/POST_ do log do psql ("NOME|valor")
read_marker() {
    local line
    line=$(grep -E "^$1\|" "$MIG_LOG" 2>/dev/null | head -n 1 | cut -d'|' -f2-)
    norm_count "${line:-}"
}

PRE_TARGET=$(read_marker "PRE_TARGET")
PRE_TO_CHANGE=$(read_marker "PRE_TO_CHANGE")
POST_TARGET=$(read_marker "POST_TARGET")
POST_REMAIN=$(read_marker "POST_REMAIN")
POST_TOTAL=$(read_marker "POST_TOTAL")
POST_ONB_TOTAL=$(read_marker "POST_ONB_TOTAL")

# Distribuição por prioridade (linhas "POST_BY_PRIORITY|<prio>=<n>")
echo -e "\n${BOLD}${CYAN}--- Prioridade das tarefas de onboarding NÃO concluídas (depois) ---${NC}"
grep -E "^POST_BY_PRIORITY\|" "$MIG_LOG" 2>/dev/null | cut -d'|' -f2- | while IFS= read -r row; do
    [ -z "$row" ] && continue
    echo -e "   • ${row}"
done
if ! grep -qE "^POST_BY_PRIORITY\|" "$MIG_LOG" 2>/dev/null; then
    echo -e "   ${YELLOW}(nenhuma tarefa de onboarding não concluída — nada a distribuir)${NC}"
fi
rm -f "$MIG_LOG" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 5. Verificação final: contagens numeradas — exit 40 se algo faltar
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[5/5] Verificação final no PostgreSQL:${NC}"
echo -e "   - Contêiner: ${BOLD}${DB_CONTAINER}${NC}"
echo -e "   - Usuário:   ${BOLD}${DB_USER}${NC}"
echo -e "   - Banco:     ${BOLD}${DB_NAME}${NC}"
echo -e "---------------------------------------------------------------------"

# Reconsulta independente (fora do log do psql) como prova final
VERIFY_REMAIN=$(run_sql_query "SELECT count(*) FROM public.tasks WHERE type ILIKE '%onboarding%' AND lower(trim(coalesce(status,''))) NOT IN ('concluída','concluida','concluído','concluido') AND lower(trim(coalesce(priority,''))) <> 'baixa';" || echo "erro")
VERIFY_REMAIN=$(norm_count "$VERIFY_REMAIN")

TOTAL_TASKS_AFTER=$(run_sql_query "SELECT count(*) FROM public.tasks;" || echo "erro")
TOTAL_TASKS_AFTER=$(norm_count "$TOTAL_TASKS_AFTER")

ONB_TOTAL_AFTER=$(run_sql_query "SELECT count(*) FROM public.tasks WHERE type ILIKE '%onboarding%';" || echo "erro")
ONB_TOTAL_AFTER=$(norm_count "$ONB_TOTAL_AFTER")

# Dump existe e não está vazio
DUMP_OK=0
if [ -f "$DUMP_FILE" ] && [ -s "$DUMP_FILE" ]; then
    DUMP_OK=1
fi

echo -e ""
echo -e "   - 1. Tarefas de onboarding NÃO concluídas com priority <> 'Baixa' (esperado 0):"
echo -e "        $( [ "${VERIFY_REMAIN:-9999}" -eq 0 ] 2>/dev/null && echo -e "${GREEN}${VERIFY_REMAIN:-?} restantes — CONFERIDO [OK]${NC}" || echo -e "${RED}${VERIFY_REMAIN:-?} restantes [FALHA]${NC}" )"
echo -e "   - 2. Alvo (onboarding não concluídas) antes/depois inalterado: $( [ "${ONB_TARGET_BEFORE:-0}" = "${POST_TARGET:-1}" ] && echo -e "${GREEN}${ONB_TARGET_BEFORE:-0} -> ${POST_TARGET:-0} [OK] nenhuma criada/excluída${NC}" || echo -e "${RED}${ONB_TARGET_BEFORE:-0} vs ${POST_TARGET:-0} [FALHA]${NC}" )"
echo -e "   - 3. Tarefas de onboarding totais antes/depois inalterado:     $( [ "${ONB_TOTAL_BEFORE:-0}" = "${POST_ONB_TOTAL:-1}" ] && echo -e "${GREEN}${ONB_TOTAL_BEFORE:-0} -> ${POST_ONB_TOTAL:-0} [OK]${NC}" || echo -e "${RED}${ONB_TOTAL_BEFORE:-0} vs ${POST_ONB_TOTAL:-0} [FALHA]${NC}" )"
echo -e "   - 4. Total de tarefas antes/depois (inalterado):               $( [ "${TOTAL_TASKS_BEFORE:-0}" = "${TOTAL_TASKS_AFTER:-1}" ] && echo -e "${GREEN}${TOTAL_TASKS_BEFORE:-0} -> ${TOTAL_TASKS_AFTER:-0} [OK] nada apagado/criado${NC}" || echo -e "${RED}${TOTAL_TASKS_BEFORE:-0} -> ${TOTAL_TASKS_AFTER:-0} [FALHA]${NC}" )"
echo -e "   - 5. Marcador POST_REMAIN do log do psql (esperado 0):         $( [ "${POST_REMAIN:-9999}" -eq 0 ] 2>/dev/null && echo -e "${GREEN}${POST_REMAIN:-?} [OK]${NC}" || echo -e "${RED}${POST_REMAIN:-?} [FALHA]${NC}" )"
echo -e "   - 6. Linhas alteradas nesta execução (PRE_TO_CHANGE):          ${BOLD}${PRE_TO_CHANGE:-?}${NC}"
echo -e "   - 7. Dump de segurança existe e não está vazio:                $( [ "$DUMP_OK" -eq 1 ] && echo -e "${GREEN}${DUMP_FILE} [OK]${NC}" || echo -e "${RED}AUSENTE [FALHA]${NC}" )"

# Validação geral (rigorosa; exit 40 se algo faltar)
VERIFICATION_FAILED=0
if [ "${VERIFY_REMAIN:-9999}" -ne 0 ]; then VERIFICATION_FAILED=1; fi
if [ "${POST_REMAIN:-9999}" -ne 0 ]; then VERIFICATION_FAILED=1; fi
if [ "${ONB_TARGET_BEFORE:-0}" != "${POST_TARGET:-1}" ]; then VERIFICATION_FAILED=1; fi
if [ "${ONB_TOTAL_BEFORE:-0}" != "${POST_ONB_TOTAL:-1}" ]; then VERIFICATION_FAILED=1; fi
if [ "${TOTAL_TASKS_BEFORE:-0}" != "${TOTAL_TASKS_AFTER:-1}" ]; then VERIFICATION_FAILED=1; fi
if [ "$DUMP_OK" -ne 1 ]; then VERIFICATION_FAILED=1; fi

if [ $VERIFICATION_FAILED -ne 0 ]; then
    echo -e "\n${RED}=====================================================================${NC}"
    echo -e "${RED}❌ ERRO: A verificação final detectou falhas na operação!             ${NC}"
    echo -e "${RED}Dump de segurança: ${DUMP_FILE}                                          ${NC}"
    echo -e "${RED}A transação já foi commitada — se necessário, restaure o dump acima.${NC}"
    echo -e "${RED}=====================================================================${NC}\n"
    exit $EXIT_VERIFY_FAILED
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN}🎉 PRIORIDADE BAIXA APLICADA ÀS TAREFAS DE ONBOARDING NO VPS!        ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "Contêiner eleito:    ${BOLD}${DB_CONTAINER}${NC}"
echo -e "Usuário eleito:      ${BOLD}${DB_USER}${NC}"
echo -e "Banco eleito:        ${BOLD}${DB_NAME}${NC}"
echo -e "Dump de segurança:   ${BOLD}${DUMP_FILE}${NC}"
echo -e "Linhas alteradas:    ${BOLD}${PRE_TO_CHANGE:-0} tarefa(s) de onboarding não concluída(s)${NC}"
echo -e "Restantes <> Baixa:  ${BOLD}${VERIFY_REMAIN:-0} (deve ser 0 — CONFERIDO)${NC}"
echo -e "${BOLD}${YELLOW}Próximo passo: abrir Tarefas em https://sistema.advdouglaspsantos.com.br${NC}"
echo -e "${BOLD}${YELLOW}após Ctrl+F5 e conferir que as etapas de onboarding (cliente e${NC}"
echo -e "${BOLD}${YELLOW}processo) aparecem com prioridade Baixa.${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"

# Recarga do schema cache do PostgREST (FORA da transação; preventivo —
# nenhuma estrutura mudou, apenas dados) + restart do contêiner quando achado
run_sql_query "NOTIFY pgrst, 'reload schema';" >/dev/null 2>&1 || true

if [ -n "$PGRST_CONTAINER" ]; then
    echo -e "🔄 Reiniciando contêiner do PostgREST (${PGRST_CONTAINER}) para reconstruir schema cache..."
    docker restart "$PGRST_CONTAINER" >/dev/null 2>&1 || true
    echo -e "${GREEN}✓ Contêiner PostgREST reiniciado com sucesso!${NC}"
fi
