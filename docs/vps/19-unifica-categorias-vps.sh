#!/usr/bin/env bash
# ==============================================================================
# DPSjur / SBJur - Unificação de Categorias de Despesa (Tributos / Repasse)
# Script: docs/vps/19-unifica-categorias-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger 2.25.181.69 (EasyPanel / Supabase Self-Hosted)
# ==============================================================================
# CONTEXTO: o app unificou as categorias de despesa no Supabase da nuvem
# (commit 0.0.750, migration
# supabase/migrations/20261223030000_unify_expense_categories_tributos_repasse.sql),
# mas o banco self-hosted do VPS NUNCA recebeu migrations de banco (o deploy do
# EasyPanel atualiza só o app). Este script replica a migration no VPS:
#
#   1. public.transactions: qualquer categoria de despesa contendo "imposto"
#      (case-insensitive) passa a "Tributos"; qualquer categoria contendo
#      "repasse" passa a "Repasse ao cliente" (grafia canônica com minúscula
#      em "ao cliente"). Quando uma categoria contém os dois ("Repasse de
#      Impostos"), prevalece o repasse — mesma precedência da migration.
#   2. settings (config do escritório): o array "transactionCategories" é
#      canonicalizado — "Repasse ao Cliente" (maiúscula) e "Repasse ao cliente"
#      viram um único "Repasse ao cliente"; variantes de "Impostos e Tributos"/
#      "Impostos" são substituídas por "Tributos" (que passa a existir 1x).
#   3. NOTIFY pgrst, 'reload schema' ao final (mesmo mecanismo do script 15/18).
#
# NADA é apagado — só reclassificação/canonicalização de categoria. As
# contagens ANTES e DEPOIS são exibidas para conferência.
#
# FINALIDADE:
# 1. Localizar o contêiner real do PostgreSQL no VPS através de varredura Docker
#    e eleger o banco de produção com base na quantidade real de registros em
#    public.clients e public.cases (NUNCA hardcodar Doug/dpsjur que é banco vazio).
# 2. Fazer DUMP DE SEGURANÇA (pg_dump --data-only --column-inserts) das tabelas
#    transactions e settings, salvo em /root com permissão 600, ANTES de aplicar
#    qualquer SQL. Se o dump falhar, o script ABORTA sem aplicar nada.
# 3. Executar o SQL via arquivo temporário (docker cp + psql -f) dentro de UMA
#    ÚNICA TRANSAÇÃO (BEGIN ... COMMIT com ON_ERROR_STOP=1): qualquer falha
#    reverte TUDO, sem aplicação parcial. 100% IDEMPOTENTE e NÃO DESTRUTIVO:
#    rodar 2x não muda nada (os UPDATEs só casam linhas não canônicas, e o
#    UPDATE da settings só casa arrays que ainda tenham variantes).
# 4. Recarregar o cache do PostgREST via NOTIFY pgrst, 'reload schema' (fora da
#    transação) + restart do contêiner PostgREST quando encontrado.
# 5. Conferência final com marcadores CONFERIDO/[OK]/[FALHA]: nenhuma variante
#    de imposto/tributo restante em transactions, nenhuma variante de repasse
#    restante, nenhuma variante restante em settings."transactionCategories" e
#    nenhuma duplicata canônica dentro dos arrays. Qualquer item faltando
#    aborta com exit 40 dizendo QUAL item falhou.
# 6. IDEMPOTÊNCIA TOTAL: rodar duas vezes seguidas não falha nem duplica nada.
#
# NÃO EXECUTAR VIA curl|bash (regra do projeto): baixe o arquivo e rode com bash.
#
# Execução no terminal do VPS (como root - comando único, download + execução):
#   cd /root
#   curl -fsSL -o 19-unifica-categorias-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/19-unifica-categorias-vps.sh"
#   bash /root/19-unifica-categorias-vps.sh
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
echo -e "${BOLD}${BLUE} DPSjur - Migração VPS: Unificação de Categorias de Despesa          ${NC}"
echo -e "${BOLD}${BLUE} (Tributos / Repasse ao cliente) - Versão: ${SCRIPT_VERSION}              ${NC}"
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

# Pré-requisito: as tabelas envolvidas e suas colunas precisam existir.
TX_TABLE_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='transactions');")
TX_COL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='transactions' AND column_name='category');")
CFG_TABLE_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='settings');")
CFG_COL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='settings' AND column_name='transactionCategories');")

if [ "$TX_TABLE_EXISTS" != "t" ] || [ "$TX_COL_EXISTS" != "t" ]; then
    echo -e "${RED}❌ Tabela public.transactions (coluna category) NÃO existe no banco eleito (${DB_NAME}) — banco de produção inesperado. Abortando sem aplicar nada.${NC}"
    exit $EXIT_NO_DB_ELECTED
fi
if [ "$CFG_TABLE_EXISTS" != "t" ] || [ "$CFG_COL_EXISTS" != "t" ]; then
    echo -e "${RED}❌ Tabela public.settings (coluna \"transactionCategories\") NÃO existe no banco eleito (${DB_NAME}).${NC}"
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

# Consultas de contagem (usadas ANTES e DEPOIS para conferência)
Q_TX_IMPOSTO="SELECT count(*) FROM public.transactions WHERE category IS NOT NULL AND lower(trim(category)) <> 'tributos' AND (lower(trim(category)) LIKE '%imposto%' OR lower(trim(category)) LIKE '%tribut%') AND lower(trim(category)) NOT LIKE '%repasse%';"
Q_TX_REPASSE="SELECT count(*) FROM public.transactions WHERE category IS NOT NULL AND lower(trim(category)) LIKE '%repasse%' AND lower(trim(category)) <> 'repasse ao cliente';"
Q_CFG_VARIANTES="SELECT count(*) FROM public.settings WHERE \"transactionCategories\" IS NOT NULL AND jsonb_typeof(\"transactionCategories\") = 'array' AND EXISTS (SELECT 1 FROM jsonb_array_elements_text(\"transactionCategories\") el WHERE lower(trim(el)) LIKE '%imposto%' OR (lower(trim(el)) LIKE '%tribut%' AND lower(trim(el)) <> 'tributos') OR (lower(trim(el)) LIKE '%repasse%' AND lower(trim(el)) <> 'repasse ao cliente'));"
Q_CFG_DUPLICADAS="SELECT count(*) FROM public.settings s WHERE s.\"transactionCategories\" IS NOT NULL AND jsonb_typeof(s.\"transactionCategories\") = 'array' AND ((SELECT count(*) FROM jsonb_array_elements_text(s.\"transactionCategories\") el WHERE lower(trim(el)) = 'tributos') > 1 OR (SELECT count(*) FROM jsonb_array_elements_text(s.\"transactionCategories\") el WHERE lower(trim(el)) = 'repasse ao cliente') > 1);"

# ------------------------------------------------------------------------------
# 2. Dump de segurança das tabelas envolvidas -> /root, chmod 600
#    + contagens ANTES (exibidas para conferência)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[2/5] Dump de segurança das tabelas envolvidas (transactions, settings)...${NC}"

DUMP_FILE="/root/dpsjur-unifica-categorias-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'manual').sql"
DUMP_TEMP="/tmp/dpsjur_unifica_categorias_dump_$$.sql"
DUMP_TEMP_ERR="${DUMP_TEMP}.err"
: > "$DUMP_TEMP"
chmod 600 "$DUMP_TEMP" 2>/dev/null || true

DUMPED_ANY=0
DUMP_RC=0
for tbl in transactions settings; do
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

# Contagens ANTES (exibidas; falha de leitura vira 0, nunca aborta aqui)
echo -e "\n${BOLD}${CYAN}Contagens ANTES da unificação:${NC}"
TOTAL_TX_ANTES=$(run_sql_query "SELECT count(*) FROM public.transactions;" || echo "0")
TOTAL_CFG_ANTES=$(run_sql_query "SELECT count(*) FROM public.settings;" || echo "0")
TX_IMPOSTO_ANTES=$(run_sql_query "$Q_TX_IMPOSTO" || echo "0")
TX_REPASSE_ANTES=$(run_sql_query "$Q_TX_REPASSE" || echo "0")
CFG_VARIANTES_ANTES=$(run_sql_query "$Q_CFG_VARIANTES" || echo "0")
CFG_DUPLICADAS_ANTES=$(run_sql_query "$Q_CFG_DUPLICADAS" || echo "0")
for v in "$TOTAL_TX_ANTES" "$TOTAL_CFG_ANTES" "$TX_IMPOSTO_ANTES" "$TX_REPASSE_ANTES" "$CFG_VARIANTES_ANTES" "$CFG_DUPLICADAS_ANTES"; do
    case "$v" in ''|*[!0-9]*) v=0 ;; esac
done
echo -e "   - Lançamentos (transactions) no total:      ${BOLD}${TOTAL_TX_ANTES}${NC}"
echo -e "   - Lançamentos com variante de imposto:      ${BOLD}${TX_IMPOSTO_ANTES}${NC}  (passarão a \"Tributos\")"
echo -e "   - Lançamentos com variante de repasse:      ${BOLD}${TX_REPASSE_ANTES}${NC}  (passarão a \"Repasse ao cliente\")"
echo -e "   - Configurações (settings) no total:        ${BOLD}${TOTAL_CFG_ANTES}${NC}"
echo -e "   - Arrays transactionCategories com variantes: ${BOLD}${CFG_VARIANTES_ANTES}${NC}  (serão canonicalizados)"
echo -e "   - Arrays com duplicata canônica (Tributos/Repasse): ${BOLD}${CFG_DUPLICADAS_ANTES}${NC}"

# ------------------------------------------------------------------------------
# 3. Execução do SQL via arquivo temporário (docker cp + psql -f), TRANSAÇÃO ÚNICA
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Aplicando SQL de unificação de categorias em transação única...${NC}"

SQL_TEMP_HOST=$(mktemp /tmp/unifica_categorias_vps_XXXXXX.sql)

# Nota: Aspas em 'EOF_MIGRATION_SQL' evitam interpolação indevida de variáveis pelo bash
# SQL replicado da migration 20261223030000_unify_expense_categories_tributos_repasse.sql
cat << 'EOF_MIGRATION_SQL' > "$SQL_TEMP_HOST"
BEGIN;

-- ============================================================================
-- Migration 20261223030000_unify_expense_categories_tributos_repasse.sql (0.0.750)
-- Unificação de categorias de despesa (decisão do Douglas):
-- 1. "Impostos" / "Impostos e Tributos" / variações com "imposto" passam a ser "Tributos"
-- 2. Qualquer variação de "repasse ao cliente" passa a ser "Repasse ao cliente"
--    (grafia usada nas transações existentes)
-- Nenhum lançamento é apagado: só reclassificação de categoria.
-- Idempotente: rodar de novo não muda nada.
-- ============================================================================

-- 1) Transactions: impostos -> Tributos
UPDATE public.transactions
SET category = 'Tributos'
WHERE category IS NOT NULL
  AND lower(trim(category)) <> 'tributos'
  AND (lower(trim(category)) LIKE '%imposto%' OR lower(trim(category)) LIKE '%tribut%')
  AND NOT lower(trim(category)) LIKE '%repasse%';

-- 2) Transactions: variações de repasse -> "Repasse ao cliente"
UPDATE public.transactions
SET category = 'Repasse ao cliente'
WHERE category IS NOT NULL
  AND lower(trim(category)) <> 'repasse ao cliente'
  AND lower(trim(category)) LIKE '%repasse%';

-- 3) settings."transactionCategories": remove grafias duplicadas e variações,
--    garantindo "Repasse ao cliente" e "Tributos" presentes exatamente uma vez.
UPDATE public.settings
SET "transactionCategories" = (
  SELECT jsonb_agg(cat ORDER BY cat)
  FROM (
    WITH cleaned AS (
      SELECT
        jsonb_array_elements_text("transactionCategories") AS raw
    ),
    canonical AS (
      SELECT
        CASE
          WHEN lower(trim(raw)) LIKE '%repasse%' THEN 'Repasse ao cliente'
          WHEN lower(trim(raw)) LIKE '%imposto%' OR lower(trim(raw)) LIKE '%tribut%' THEN 'Tributos'
          ELSE raw
        END AS cat
      FROM cleaned
    )
    SELECT DISTINCT cat FROM canonical
  ) u
  WHERE cat IS NOT NULL AND trim(cat) <> ''
)
WHERE "transactionCategories" IS NOT NULL
  AND jsonb_typeof("transactionCategories") = 'array'
  AND EXISTS (
    SELECT 1
    FROM jsonb_array_elements_text("transactionCategories") el
    WHERE lower(trim(el)) LIKE '%imposto%'
       OR (lower(trim(el)) LIKE '%tribut%' AND lower(trim(el)) <> 'tributos')
       OR (lower(trim(el)) LIKE '%repasse%' AND lower(trim(el)) <> 'repasse ao cliente')
  );

COMMIT;

-- ============================================================================
-- Fora da transação: recarrega o cache de schema do PostgREST
-- (padrão docs/vps, migration 20261214120000_reload_pgrst_schema_cache).
-- ============================================================================
NOTIFY pgrst, 'reload schema';
EOF_MIGRATION_SQL

RAND_ID="unifica_categorias_${RANDOM:-$$}_$(date +%s 2>/dev/null || echo '0')"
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
# 4. Contagens DEPOIS + Recarregar PostgREST (NOTIFY pgrst + restart container)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[4/5] Contagens DEPOIS da unificação + recarregando PostgREST...${NC}"

TOTAL_TX_DEPOIS=$(run_sql_query "SELECT count(*) FROM public.transactions;" || echo "0")
TX_IMPOSTO_DEPOIS=$(run_sql_query "$Q_TX_IMPOSTO" || echo "0")
TX_REPASSE_DEPOIS=$(run_sql_query "$Q_TX_REPASSE" || echo "0")
CFG_VARIANTES_DEPOIS=$(run_sql_query "$Q_CFG_VARIANTES" || echo "0")
CFG_DUPLICADAS_DEPOIS=$(run_sql_query "$Q_CFG_DUPLICADAS" || echo "0")
TRIBUTOS_DEPOIS=$(run_sql_query "SELECT count(*) FROM public.transactions WHERE category IS NOT NULL AND lower(trim(category)) = 'tributos';" || echo "0")
REPASSE_DEPOIS=$(run_sql_query "SELECT count(*) FROM public.transactions WHERE category IS NOT NULL AND lower(trim(category)) = 'repasse ao cliente';" || echo "0")
for v in "$TOTAL_TX_DEPOIS" "$TX_IMPOSTO_DEPOIS" "$TX_REPASSE_DEPOIS" "$CFG_VARIANTES_DEPOIS" "$CFG_DUPLICADAS_DEPOIS" "$TRIBUTOS_DEPOIS" "$REPASSE_DEPOIS"; do
    case "$v" in ''|*[!0-9]*) v=0 ;; esac
done

echo -e "   - Lançamentos no total (antes → depois):    ${BOLD}${TOTAL_TX_ANTES} → ${TOTAL_TX_DEPOIS}${NC}  (nenhum é apagado)"
echo -e "   - Variante de imposto restante:             ${BOLD}${TX_IMPOSTO_DEPOIS}${NC}  (antes: ${TX_IMPOSTO_ANTES})"
echo -e "   - Variante de repasse restante:             ${BOLD}${TX_REPASSE_DEPOIS}${NC}  (antes: ${TX_REPASSE_ANTES})"
echo -e "   - Lançamentos como \"Tributos\":              ${BOLD}${TRIBUTOS_DEPOIS}${NC}"
echo -e "   - Lançamentos como \"Repasse ao cliente\":    ${BOLD}${REPASSE_DEPOIS}${NC}"
echo -e "   - Arrays transactionCategories com variantes: ${BOLD}${CFG_VARIANTES_DEPOIS}${NC}  (antes: ${CFG_VARIANTES_ANTES})"
echo -e "   - Arrays com duplicata canônica:            ${BOLD}${CFG_DUPLICADAS_DEPOIS}${NC}  (antes: ${CFG_DUPLICADAS_ANTES})"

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
echo -e "\n${BOLD}${CYAN}[5/5] Conferência do banco no PostgreSQL:${NC}"
echo -e "   - Contêiner: ${BOLD}${DB_CONTAINER}${NC}"
echo -e "   - Usuário:   ${BOLD}${DB_USER}${NC}"
echo -e "   - Banco:     ${BOLD}${DB_NAME}${NC}"
echo -e "---------------------------------------------------------------------"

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

# Validade das contagens numéricas (proteção contra resposta "erro" do psql)
for v in "$TX_IMPOSTO_DEPOIS" "$TX_REPASSE_DEPOIS" "$CFG_VARIANTES_DEPOIS" "$CFG_DUPLICADAS_DEPOIS"; do
    case "$v" in
        ''|*[!0-9]*) [ -z "$VERIFY_FAILED_ITEM" ] && VERIFY_FAILED_ITEM="resposta inválida do psql na conferência (${v:-vazio})" ;;
    esac
done

# 1. Nenhuma transação com variante de imposto/tributo não canônica restante
if [ "$TX_IMPOSTO_DEPOIS" = "0" ]; then
    mark_result "nenhum lançamento com variante de imposto/tributo restante (restantes: ${TX_IMPOSTO_DEPOIS})" 0
else
    mark_result "nenhum lançamento com variante de imposto/tributo restante (restantes: ${TX_IMPOSTO_DEPOIS})" 1
fi

# 2. Nenhuma transação com variante de repasse não canônica restante
if [ "$TX_REPASSE_DEPOIS" = "0" ]; then
    mark_result "nenhum lançamento com variante de repasse restante (restantes: ${TX_REPASSE_DEPOIS})" 0
else
    mark_result "nenhum lançamento com variante de repasse restante (restantes: ${TX_REPASSE_DEPOIS})" 1
fi

# 3. Nenhuma settings com variante antiga em "transactionCategories"
if [ "$CFG_VARIANTES_DEPOIS" = "0" ]; then
    mark_result "nenhuma settings com variante em transactionCategories (restantes: ${CFG_VARIANTES_DEPOIS})" 0
else
    mark_result "nenhuma settings com variante em transactionCategories (restantes: ${CFG_VARIANTES_DEPOIS})" 1
fi

# 4. Nenhuma settings com duplicata canônica ("Tributos" ou "Repasse ao cliente" 2+ vezes)
if [ "$CFG_DUPLICADAS_DEPOIS" = "0" ]; then
    mark_result "nenhuma duplicata canônica em transactionCategories (Tributos/Repasse 1x cada)" 0
else
    mark_result "nenhuma duplicata canônica em transactionCategories (Tributos/Repasse 1x cada)" 1
fi

# 5. Nenhum lançamento foi apagado (total de transactions preservado)
if [ "$TOTAL_TX_DEPOIS" = "$TOTAL_TX_ANTES" ] && [ "$TOTAL_TX_DEPOIS" -ge 0 ] 2>/dev/null; then
    mark_result "nenhum lançamento apagado (total transactions ${TOTAL_TX_ANTES} → ${TOTAL_TX_DEPOIS})" 0
else
    mark_result "nenhum lançamento apagado (total transactions ${TOTAL_TX_ANTES} → ${TOTAL_TX_DEPOIS})" 1
fi

if [ -n "$VERIFY_FAILED_ITEM" ]; then
    echo -e "\n${RED}=====================================================================${NC}"
    echo -e "${RED}❌ ERRO: A conferência final detectou item NÃO CONFERIDO:            ${NC}"
    echo -e "${RED}   → ${VERIFY_FAILED_ITEM}                                          ${NC}"
    echo -e "${RED}Dump de segurança: ${DUMP_FILE}${NC}"
    echo -e "${RED}=====================================================================${NC}\n"
    exit $EXIT_VERIFY_FAILED
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN}🎉 UNIFICAÇÃO DE CATEGORIAS DE DESPESA PRONTA NO VPS!                ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "Contêiner eleito:    ${BOLD}${DB_CONTAINER}${NC}"
echo -e "Usuário eleito:      ${BOLD}${DB_USER}${NC}"
echo -e "Banco eleito:        ${BOLD}${DB_NAME}${NC}"
echo -e "Dump de segurança:   ${BOLD}${DUMP_FILE}${NC}"
echo -e "Lançamentos:         ${BOLD}variante de imposto → \"Tributos\"; variante de repasse → \"Repasse ao cliente\" (NADA apagado)${NC}"
echo -e "Settings:            ${BOLD}transactionCategories canonicalizado (\"Repasse ao cliente\" 1x, \"Tributos\" 1x)${NC}"
echo -e "PostgREST cache:     ${BOLD}Recarregado via NOTIFY pgrst${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${YELLOW}Próximo passo: em https://sistema.advdouglaspsantos.com.br, no${NC}"
echo -e "${BOLD}${YELLOW}Financeiro → aba Despesas, pressione Ctrl+F5 e confira: o dropdown${NC}"
echo -e "${BOLD}${YELLOW}de categorias não mostra mais duplicata, o card Custos Mensais e o${NC}"
echo -e "${BOLD}${YELLOW}gráfico contam apenas despesas (sem o repasse ao cliente, que aparece${NC}"
echo -e "${BOLD}${YELLOW}com selo \"não é custo\").${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"
