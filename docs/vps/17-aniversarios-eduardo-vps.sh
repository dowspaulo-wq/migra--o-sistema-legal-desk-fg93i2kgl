#!/usr/bin/env bash
# ==============================================================================
# DPSjur / SBJur - Aniversários: Eduardo (hide_birthday + responsável) no VPS
# Script: docs/vps/17-aniversarios-eduardo-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger 2.25.181.69 (EasyPanel / Supabase Self-Hosted)
# ==============================================================================
# PROBLEMA: no Supabase da NUVEM (dagtlwojkqyivnjgveda) já foi aplicada e
# verificada uma operação em lote em 73 clientes de public.clients: o campo de
# ocultar aniversário no calendário (hide_birthday — ver migration
# 20260916202500_add_hide_birthday_to_clients.sql e o ClientDialog do app)
# foi marcado como true e o responsável ("responsibleId", coluna camelCase
# legada — SEMPRE aspas) foi alterado para o usuário Eduardo (perfil cujo
# e-mail contém "adveduardoaugustobarbosa"). O banco self-hosted do VPS é
# OUTRO banco (ids divergem) e precisa receber a MESMA operação.
#
# ESTRATÉGIA DE CORRESPONDÊNCIA (por NOME normalizado, nunca por uuid):
#   - uuids da nuvem NÃO servem no VPS. A correspondência é por nome:
#     lower + remove acentos (translate) + trim + espaços colapsados.
#   - Os 73 nomes exatos alterados na nuvem estão embutidos abaixo na tabela
#     temporária clientes_nomes (fonte: SELECT na nuvem, clientes com
#     hide_birthday = true OR responsibleId = Eduardo).
#   - VARIANTES DE GRAFIA (resolvidas/confirmadas — o usuário autorizou
#     explicitamente tratar grafias diferentes, SCHESMAN inclusa):
#       * "RONEGES VITALINO DA SILVA"  — grafia gravada no banco para ROGENES;
#       * "FABIO ALVIM FERREIRA"       — grafia gravada para FÁBIL ALVIM FERR.;
#       * sobrenomes extras: "BRUNO MARCOS DE SÁ DIAS", "JULLY FELIX VIEIRA",
#         "JUSSARA DA MOTTA COSTA GUALBERTO" (nuvem: JUSSARA DA MOTTA COSTA).
#   - Os 4 que NÃO existem na nuvem com essa grafia (SHESMAN/SCHESMAN MARTINS,
#     RODRIGO HIGINO DE SOUZA, DANIL MARTINS DA SILVA, TYRONE MIRANDA) entram
#     por correspondência PARCIAL de nome no SQL (prefixo LIKE do nome
#     normalizado — "levenshtein leve"/prefixo), porque o usuário confirmou
#     que existem no VPS com grafias diferentes.
#
# IMPORTANTE:
#   - O id do Eduardo é resolvido DENTRO do VPS por e-mail contendo
#     'adveduardoaugustobarbosa' (lower(email) LIKE). NUNCA hardcode de uuid —
#     ids divergem entre os bancos. É passado ao psql via -v eduardo_id=...
#   - Eduardo está INATIVO e o usuário está CIENTE e quer a atribuição mesmo
#     assim: NENHUM filtro por is_active/ativo (no perfil nem no cliente).
#
# OBS PARA O DOUGLAS: na nuvem, o cliente CONDOMINIO RESIDENCIAL ALBATROZ está
# com hide_birthday = true mas responsável ainda = Douglas. Este script aplica
# a regra do pedido (os 73 recebem hide_birthday = true E responsável Eduardo).
#
# FINALIDADE (padrão dos scripts 15 e 16):
# 1. Localizar o contêiner real do PostgreSQL no VPS (varredura Docker) e
#    eleger o banco de produção pela quantidade real de registros em
#    public.clients e public.cases (NUNCA hardcodar Doug/dpsjur, banco vazio).
# 2. DUMP DE SEGURANÇA (pg_dump --data-only --column-inserts) de public.clients
#    em /root com permissão 600, ANTES de qualquer SQL. Falha no dump => aborta.
# 3. Pré-checagens: coluna hide_birthday existe; perfil do Eduardo existe e é
#    ÚNICO por e-mail (aborta se 0 ou mais de 1). Contagens ANTES da operação.
# 4. Executar a operação via arquivo temporário (docker cp + psql -f), em
#    TRANSAÇÃO ÚNICA com ON_ERROR_STOP=1 (erro => rollback, nada é aplicado),
#    IDEMPOTENTE (rodar 2x atualiza os MESMOS clientes; UPDATE puro não
#    duplica) e não destrutiva. Marcadores PRE_/POST_ no log do psql permitem
#    provar que nenhum cliente fora do conjunto-alvo foi tocado.
# 5. No fim, imprimir: quantos clientes foram alterados, a LISTA dos nomes
#    alterados e os nomes ESPERADOS que NÃO foram encontrados no VPS (para o
#    Douglas conferir). Conferências numeradas com [OK]/[FALHA]; exit 40 se
#    algo faltar.
#
# NÃO EXECUTAR VIA curl|bash (regra do projeto): baixe o arquivo e rode com bash.
#
# Execução no terminal do VPS (como root — comando único, download + execução):
#   cd /root
#   curl -fsSL -o 17-aniversarios-eduardo-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/17-aniversarios-eduardo-vps.sh"
#   bash /root/17-aniversarios-eduardo-vps.sh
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
echo -e "${BOLD}${BLUE} DPSjur - VPS: Aniversários ocultos + responsável Eduardo (clients)  ${NC}"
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
# dígitos -> mantém (mesma técnica do script 16).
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
#    (idêntica aos scripts 15 e 16)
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
# 2. Dump de segurança de public.clients (antes de qualquer SQL) -> /root, 600
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[2/5] Dump de segurança de public.clients (antes de qualquer SQL)...${NC}"

DUMP_FILE="/root/dpsjur-aniversarios-eduardo-backup-$(date +%Y%m%d-%H%M%S 2>/dev/null || echo 'manual').sql"
DUMP_TEMP="/tmp/dpsjur_aniversarios_eduardo_dump_$$.sql"
: > "$DUMP_TEMP"
chmod 600 "$DUMP_TEMP" || true

DUMP_RC=0
TBL_EXISTS=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" "SELECT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema='public' AND table_name='clients');")
if [ "$TBL_EXISTS" = "t" ]; then
    echo -e "   - Tabela public.clients existe — incluindo no dump..."
    if [ -n "$LOCAL_DB_PASSWORD" ]; then
        docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.clients" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
    else
        docker exec -i "$DB_CONTAINER" pg_dump -U "$DB_USER" -d "$DB_NAME" --table="public.clients" --data-only --column-inserts >> "$DUMP_TEMP" 2>>"$DUMP_TEMP.err" || DUMP_RC=$?
    fi
    if [ "${DUMP_RC:-0}" -ne 0 ]; then
        echo -e "${RED}❌ Falha no pg_dump de public.clients (código ${DUMP_RC:-?}). Abortando antes de aplicar qualquer SQL.${NC}"
        echo -e "${RED}Detalhes: ${DUMP_TEMP}.err${NC}"
        exit $EXIT_DUMP_FAILED
    fi
else
    echo -e "${RED}❌ Tabela public.clients NÃO existe no banco eleito — nada a operar!${NC}"
    echo -e "${RED}   Este script espera um banco DPSjur já inicializado.${NC}"
    exit $EXIT_DUMP_FAILED
fi

if [ -s "$DUMP_TEMP" ]; then
    mv -n "$DUMP_TEMP" "$DUMP_FILE"
    chmod 600 "$DUMP_FILE"
    echo -e "${GREEN}✓ Dump de segurança salvo em ${DUMP_FILE} (permissão 600).${NC}"
else
    echo -e "${RED}❌ Dump de segurança ficou vazio apesar de clients existir. Abortando por segurança.${NC}"
    rm -f "$DUMP_TEMP"
    exit $EXIT_DUMP_FAILED
fi
rm -f "$DUMP_TEMP.err" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 3. Pré-checagens (ANTES de mexer): Eduardo por e-mail, coluna hide_birthday
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Pré-checagens (Eduardo por e-mail, coluna hide_birthday)...${NC}"

COL_HIDE_EXISTS=$(run_sql_query "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='clients' AND column_name='hide_birthday');" || echo "erro")
if [ "$COL_HIDE_EXISTS" != "t" ]; then
    echo -e "${RED}❌ Coluna public.clients.hide_birthday não existe no VPS.${NC}"
    echo -e "${RED}   Aplique antes a migration da nuvem 20260916202500_add_hide_birthday_to_clients.sql${NC}"
    echo -e "${RED}   (ALTER TABLE public.clients ADD COLUMN IF NOT EXISTS hide_birthday BOOLEAN NOT NULL DEFAULT false;).${NC}"
    exit $EXIT_MIGRATION_FAILED
fi
echo -e "   - Coluna public.clients.hide_birthday: ${GREEN}EXISTE [OK]${NC}"

EDUARDO_COUNT=$(run_sql_query "SELECT count(*) FROM public.profiles WHERE lower(coalesce(email, '')) LIKE '%adveduardoaugustobarbosa%';" || echo "erro")
EDUARDO_COUNT=$(norm_count "$EDUARDO_COUNT")
if [ "$EDUARDO_COUNT" -eq 0 ]; then
    echo -e "${RED}❌ Nenhum perfil com e-mail contendo 'adveduardoaugustobarbosa' no VPS.${NC}"
    echo -e "${RED}   O responsável NÃO pode ser atribuído sem o perfil do Eduardo. Nada foi alterado.${NC}"
    exit $EXIT_MIGRATION_FAILED
fi
if [ "$EDUARDO_COUNT" -gt 1 ]; then
    echo -e "${RED}❌ Mais de um perfil (${EDUARDO_COUNT}) com e-mail contendo 'adveduardoaugustobarbosa' — ambíguo. Abortando.${NC}"
    exit $EXIT_MIGRATION_FAILED
fi
EDUARDO_ID=$(run_sql_query "SELECT id FROM public.profiles WHERE lower(coalesce(email, '')) LIKE '%adveduardoaugustobarbosa%' LIMIT 1;")
EDUARDO_PROFILE=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" \
  "SELECT coalesce(name, '') || ' | ' || coalesce(email, '') || ' | ativo: ' || coalesce(\"is_active\"::text, 'null') FROM public.profiles WHERE id = '${EDUARDO_ID}';")
echo -e "   - Eduardo resolvido NO VPS: ${GREEN}${EDUARDO_PROFILE:-n/d} (id ${EDUARDO_ID})${NC}"
echo -e "   - Nota: ${YELLOW}Eduardo pode estar INATIVO — atribuição feita assim mesmo (decisão do usuário, sem filtro is_active).${NC}"

TOTAL_BEFORE=$(run_sql_query "SELECT count(*) FROM public.clients;" || echo "erro")
TOTAL_BEFORE=$(norm_count "$TOTAL_BEFORE")

# ------------------------------------------------------------------------------
# 4. Execução da operação SQL via arquivo temporário (docker cp + psql -f)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[4/5] Aplicando operação em lote (73 nomes exatos + 4 por correspondência parcial)...${NC}"

SQL_TEMP_HOST=$(mktemp /tmp/aniversarios_eduardo_vps_XXXXXX.sql)

# Nota: Aspas em 'EOF_MIGRATION_SQL' evitam interpolação indevida de variáveis
# pelo bash — o id do Eduardo é injetado via psql -v (variável :'eduardo_id').
cat << 'EOF_MIGRATION_SQL' > "$SQL_TEMP_HOST"
-- ============================================================================
-- A operação replica o que já foi aplicado e verificado no Supabase da NUVEM:
--   UPDATE public.clients SET hide_birthday = true, "responsibleId" = Eduardo
-- A correspondência é por NOME NORMALIZADO (lower + sem acentos + trim +
-- espaços colapsados), NUNCA por uuid (ids divergem entre nuvem e VPS).
-- O id do Eduardo vem de :'eduardo_id' (psql -v), resolvido por e-mail ANTES.
-- IDEMPOTENTE: reexecutar atualiza os MESMOS clientes (UPDATE puro).
-- Estrutura:
--   pg_temp.fn_norm_nome(p)  — normalização de nome (IMMUTABLE, em pg_temp);
--   clientes_nomes           — os 73 nomes exatos alterados na nuvem (temp);
--   v_alvo                   — VIEW temp com o conjunto-alvo completo
--                              (exatos + variante Gualberto + 4 parciais);
--   marcadores PRE_/POST_    — contagens para a prova de "nada mais foi tocado".
-- Obs: tabelas/VIEW temporárias são de SESSÃO (sem ON COMMIT DROP, que com
-- autocommit descartaria a tabela antes do uso) e morrem no fim do psql.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.fn_norm_nome(p text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT regexp_replace(
           trim(translate(lower(coalesce(p, '')),
             'áàâãäéèêëíìîïóòôõöúùûüçñ',
             'aaaaaeeeeiiiiooooouuuucn')),
           '\s+', ' ', 'g');
$$;

CREATE TEMP TABLE clientes_nomes (nome_nuvem text NOT NULL);

INSERT INTO clientes_nomes (nome_nuvem) VALUES
  ('ALEXANDRE AUGUSTO DE SÁ DIAS'),
  ('ANDREAS CLAUDIO BREDT'),
  ('BRENO AUGUSTO PINHEIRO MACIEL'),
  ('BRUNO MARCOS DE SÁ DIAS'),
  ('BRUNO SGROMO VIEIRA'),
  ('CARLO DESUMMA SGROMO'),
  ('CARLOS LUCIO ROMANO NETO'),
  ('CÉLIO ALUISIO LIMA CAMPOS'),
  ('CLEBER PEREIRA MARTINS'),
  ('CONDOMINIO RESIDENCIAL ALBATROZ'),
  ('DAYANA JULIANA SANTOS VIANA RODRIGUES'),
  ('DENISE REGINA FARIA XAVIER'),
  ('ELAINE MENDES LOIOLA'),
  ('EMANOEL DA SILVA ALVES DE OLIVEIRA'),
  ('ESPÓLIO VANDEIR RODRIGUES FERREIRA'),
  ('FABIO ALVIM FERREIRA'),
  ('FABIO SAMPAIO ALVES SOARES'),
  ('FÁBIO VELOSO TOLENTINO ALVIM'),
  ('FERNANDA ANTONIO RAMALHO FERNANDES'),
  ('FREDERICO BRUNO NEVES DE ARAUJO'),
  ('GABRIEL LÁZARO GONÇALVES DA SILVA'),
  ('GABRIELA DE OLIVEIRA TOLENTINO'),
  ('GUILHERME APARECIDO BATISTA'),
  ('GUSTAVO FERREIRA GOSLING'),
  ('GUSTAVO MENDES LOIOLA'),
  ('HEDIO RODRIGUES DE ARAUJO'),
  ('ISABELA FERNANDES MOL ROCHA'),
  ('JOAO VITOR SILVA DE CARVALHO'),
  ('JOSE EDGAR PROCOPIO DE ANDRADE NETO'),
  ('JOSE JANUARIO PINTO NETO'),
  ('JOSE VEIGA CRESPO'),
  ('JULIANA MARIA DA CRUZ PEREIRA'),
  ('JULLY FELIX VIEIRA'),
  ('JUSSARA DA MOTTA COSTA'),
  ('KARINE CANDIDO JARDIM'),
  ('LIDIANE SARAIVA SANTOS'),
  ('LORRANA CAMILA OZOLIO BAHIENSE CAMINHAS'),
  ('LORRAYNNE KAROLLYNE MAIA AUTRAN'),
  ('LUANA VELOSO TOLENTINO ALVIM'),
  ('LUCAS BLEME POLICARPO'),
  ('LUCAS GABRIEL NUNES MUNIZ'),
  ('LUIZ EDUARDO SALES DE SOUZA'),
  ('LUIZ OTÁVIO OLIVEIRA SILVA'),
  ('MARIA ALICE CANDIDA MIRANDA COSTA'),
  ('MARIA DE FATIMA XAVIER MARTINS DE AQUINO'),
  ('MARIA HELENA BARBOSA'),
  ('MARIA JULIANA DE ANDRADE MAZZONI'),
  ('MATEUS DUARTE DE FREITAS'),
  ('MICHAEL STARLEY DA FONSECA'),
  ('NAIARA GONCALVES DA SILVA'),
  ('PATRÍCIA SILVA MARIA'),
  ('PAULA VELOSO FERNANDES DE TOLENTINO'),
  ('PEDRO BERNARDES SILVA FILHO'),
  ('RAFAEL DE SOUSA LIMA'),
  ('RAFAEL DO NASCIMENTO GUEDES E SILVA'),
  ('RAFAELA RODRIGUES DA SILVA'),
  ('RENATO ALVES VALADARES'),
  ('RICARDO AUGUSTO DE SOUZA FIGUEIREDO'),
  ('RONEGES VITALINO DA SILVA'),
  ('ROSELYS VELLOSO DE CASTILHO'),
  ('SAMUEL MARTINS KANNO'),
  ('SARA CHRISTINA DA SILVA LEMOS'),
  ('SILVESTRE DIAS'),
  ('SIVANILDE GOMES DOS SANTOS'),
  ('TATHIANA ANDREIA MARTINS MESSIAS GUALBERTO'),
  ('THIAGO JOSE DA ROCHA RIBEIRO'),
  ('TYRONE MIRANDA SANTOS'),
  ('VANESSA FERREIRA CAMPOS SERRANO'),
  ('VARLEINE MOREIRA PINTO'),
  ('VINICIUS MELO PEDROSA'),
  ('VIVIANE XAVIER MARTINS MEDEIROS'),
  ('WTEMBERG MARQUES DE OLIVEIRA'),
  ('YASMIM DIAS DE OLIVEIRA');

-- Conjunto-alvo completo: os 73 exatos + a variante de sobrenome confirmada
-- (JUSSARA ... GUALBERTO) + os 4 só existentes no VPS com grafias diferentes
-- (correspondência por PREFIXO do nome normalizado — "levenshtein leve").
-- Sem filtro por is_active/ativo em perfil nem em cliente.
CREATE TEMP VIEW v_alvo AS
  SELECT c.id, c.name, c.hide_birthday, c."responsibleId"
    FROM public.clients c
   WHERE EXISTS (
           SELECT 1 FROM clientes_nomes n
            WHERE pg_temp.fn_norm_nome(n.nome_nuvem) = pg_temp.fn_norm_nome(c.name)
         )
      OR pg_temp.fn_norm_nome(c.name) = 'jussara da motta costa gualberto'
      OR pg_temp.fn_norm_nome(c.name) LIKE 'shesman%'
      OR pg_temp.fn_norm_nome(c.name) LIKE 'schesman%'
      OR pg_temp.fn_norm_nome(c.name) LIKE 'rodrigo higino%'
      OR pg_temp.fn_norm_nome(c.name) LIKE 'danil martins%'
      OR pg_temp.fn_norm_nome(c.name) LIKE 'tyrone miranda%';

-- ----------------------------------------------------------------------------
-- Contagens ANTES (marcadores para a verificação final do bash)
-- ----------------------------------------------------------------------------
SELECT 'PRE_TARGET|' || count(*) FROM v_alvo;
SELECT 'PRE_EDU_OTHER|' || count(*) FROM public.clients
 WHERE "responsibleId" = :'eduardo_id'::uuid
   AND id NOT IN (SELECT id FROM v_alvo);

BEGIN;

-- ----------------------------------------------------------------------------
-- UPDATE 1 — correspondência EXATA por nome normalizado (73 esperados) +
-- variante "JUSSARA DA MOTTA COSTA GUALBERTO" (sobrenome extra confirmado).
-- ----------------------------------------------------------------------------
UPDATE public.clients c
   SET hide_birthday = true,
       "responsibleId" = :'eduardo_id'::uuid
 WHERE EXISTS (
         SELECT 1 FROM clientes_nomes n
          WHERE pg_temp.fn_norm_nome(n.nome_nuvem) = pg_temp.fn_norm_nome(c.name)
       )
    OR pg_temp.fn_norm_nome(c.name) = 'jussara da motta costa gualberto';

-- ----------------------------------------------------------------------------
-- UPDATE 2 — correspondência PARCIAL para os 4 nomes que não existem na nuvem
-- com essa grafia (usuário confirmou que existem no VPS com grafias diferentes
-- e autorizou explicitamente tratar grafias diferentes — SCHESMAN inclusa).
-- Guard hide_birthday = false: só alcança quem o UPDATE 1 ainda não pegou —
-- é isso que mantém a reexecução IDEMPOTENTE e nunca amplia o conjunto.
-- ----------------------------------------------------------------------------
UPDATE public.clients c
   SET hide_birthday = true,
       "responsibleId" = :'eduardo_id'::uuid
 WHERE c.hide_birthday = false
   AND (
        pg_temp.fn_norm_nome(c.name) LIKE 'shesman%'
     OR pg_temp.fn_norm_nome(c.name) LIKE 'schesman%'
     OR pg_temp.fn_norm_nome(c.name) LIKE 'rodrigo higino%'
     OR pg_temp.fn_norm_nome(c.name) LIKE 'danil martins%'
     OR pg_temp.fn_norm_nome(c.name) LIKE 'tyrone miranda%'
   );

COMMIT;

-- ----------------------------------------------------------------------------
-- Contagens DEPOIS (marcadores)
-- ----------------------------------------------------------------------------
SELECT 'POST_TARGET|' || count(*) FROM v_alvo;
SELECT 'POST_CHANGED|' || count(*) FROM v_alvo
 WHERE hide_birthday = true
   AND "responsibleId" = :'eduardo_id'::uuid;
SELECT 'POST_EDU_OTHER|' || count(*) FROM public.clients
 WHERE "responsibleId" = :'eduardo_id'::uuid
   AND id NOT IN (SELECT id FROM v_alvo);
SELECT 'POST_TOTAL|' || count(*) FROM public.clients;
EOF_MIGRATION_SQL

RAND_ID="aniversarios_eduardo_${RANDOM:-$$}_$(date +%s 2>/dev/null || echo '0')"
SQL_TEMP_CONTAINER="/tmp/${RAND_ID}.sql"

docker cp "$SQL_TEMP_HOST" "${DB_CONTAINER}:${SQL_TEMP_CONTAINER}" 2>/dev/null || true
rm -f "$SQL_TEMP_HOST" 2>/dev/null || true

MIG_LOG="/tmp/dpsjur_aniversarios_eduardo_exec_$$.log"
: > "$MIG_LOG"
chmod 600 "$MIG_LOG" 2>/dev/null || true

MIG_EXIT_CODE=0
if [ -n "$LOCAL_DB_PASSWORD" ]; then
    docker exec -i -e PGPASSWORD="$LOCAL_DB_PASSWORD" "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -v eduardo_id="$EDUARDO_ID" -f "$SQL_TEMP_CONTAINER" > "$MIG_LOG" 2>&1 || MIG_EXIT_CODE=$?
else
    docker exec -i "$DB_CONTAINER" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -v eduardo_id="$EDUARDO_ID" -f "$SQL_TEMP_CONTAINER" > "$MIG_LOG" 2>&1 || MIG_EXIT_CODE=$?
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
PRE_EDU_OTHER=$(read_marker "PRE_EDU_OTHER")
POST_TARGET=$(read_marker "POST_TARGET")
POST_CHANGED=$(read_marker "POST_CHANGED")
POST_EDU_OTHER=$(read_marker "POST_EDU_OTHER")
POST_TOTAL=$(read_marker "POST_TOTAL")
rm -f "$MIG_LOG" 2>/dev/null || true

# ------------------------------------------------------------------------------
# 5. Verificação final: contagens numeradas, lista de nomes alterados e não
#    encontrados — exit 40 se algo faltar
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[5/5] Verificação final no PostgreSQL:${NC}"
echo -e "   - Contêiner: ${BOLD}${DB_CONTAINER}${NC}"
echo -e "   - Usuário:   ${BOLD}${DB_USER}${NC}"
echo -e "   - Banco:     ${BOLD}${DB_NAME}${NC}"
echo -e "---------------------------------------------------------------------"

# Conjunto de nomes esperados (os 73 da nuvem) para o relatório de não encontrados
EXPECTED_LIST=(
  'ALEXANDRE AUGUSTO DE SÁ DIAS' 'ANDREAS CLAUDIO BREDT' 'BRENO AUGUSTO PINHEIRO MACIEL'
  'BRUNO MARCOS DE SÁ DIAS' 'BRUNO SGROMO VIEIRA' 'CARLO DESUMMA SGROMO'
  'CARLOS LUCIO ROMANO NETO' 'CÉLIO ALUISIO LIMA CAMPOS' 'CLEBER PEREIRA MARTINS'
  'CONDOMINIO RESIDENCIAL ALBATROZ' 'DAYANA JULIANA SANTOS VIANA RODRIGUES'
  'DENISE REGINA FARIA XAVIER' 'ELAINE MENDES LOIOLA' 'EMANOEL DA SILVA ALVES DE OLIVEIRA'
  'ESPÓLIO VANDEIR RODRIGUES FERREIRA' 'FABIO ALVIM FERREIRA' 'FABIO SAMPAIO ALVES SOARES'
  'FÁBIO VELOSO TOLENTINO ALVIM' 'FERNANDA ANTONIO RAMALHO FERNANDES'
  'FREDERICO BRUNO NEVES DE ARAUJO' 'GABRIEL LÁZARO GONÇALVES DA SILVA'
  'GABRIELA DE OLIVEIRA TOLENTINO' 'GUILHERME APARECIDO BATISTA' 'GUSTAVO FERREIRA GOSLING'
  'GUSTAVO MENDES LOIOLA' 'HEDIO RODRIGUES DE ARAUJO' 'ISABELA FERNANDES MOL ROCHA'
  'JOAO VITOR SILVA DE CARVALHO' 'JOSE EDGAR PROCOPIO DE ANDRADE NETO'
  'JOSE JANUARIO PINTO NETO' 'JOSE VEIGA CRESPO' 'JULIANA MARIA DA CRUZ PEREIRA'
  'JULLY FELIX VIEIRA' 'JUSSARA DA MOTTA COSTA' 'KARINE CANDIDO JARDIM'
  'LIDIANE SARAIVA SANTOS' 'LORRANA CAMILA OZOLIO BAHIENSE CAMINHAS'
  'LORRAYNNE KAROLLYNE MAIA AUTRAN' 'LUANA VELOSO TOLENTINO ALVIM' 'LUCAS BLEME POLICARPO'
  'LUCAS GABRIEL NUNES MUNIZ' 'LUIZ EDUARDO SALES DE SOUZA' 'LUIZ OTÁVIO OLIVEIRA SILVA'
  'MARIA ALICE CANDIDA MIRANDA COSTA' 'MARIA DE FATIMA XAVIER MARTINS DE AQUINO'
  'MARIA HELENA BARBOSA' 'MARIA JULIANA DE ANDRADE MAZZONI' 'MATEUS DUARTE DE FREITAS'
  'MICHAEL STARLEY DA FONSECA' 'NAIARA GONCALVES DA SILVA' 'PATRÍCIA SILVA MARIA'
  'PAULA VELOSO FERNANDES DE TOLENTINO' 'PEDRO BERNARDES SILVA FILHO' 'RAFAEL DE SOUSA LIMA'
  'RAFAEL DO NASCIMENTO GUEDES E SILVA' 'RAFAELA RODRIGUES DA SILVA' 'RENATO ALVES VALADARES'
  'RICARDO AUGUSTO DE SOUZA FIGUEIREDO' 'RONEGES VITALINO DA SILVA' 'ROSELYS VELLOSO DE CASTILHO'
  'SAMUEL MARTINS KANNO' 'SARA CHRISTINA DA SILVA LEMOS' 'SILVESTRE DIAS'
  'SIVANILDE GOMES DOS SANTOS' 'TATHIANA ANDREIA MARTINS MESSIAS GUALBERTO'
  'THIAGO JOSE DA ROCHA RIBEIRO' 'TYRONE MIRANDA SANTOS' 'VANESSA FERREIRA CAMPOS SERRANO'
  'VARLEINE MOREIRA PINTO' 'VINICIUS MELO PEDROSA' 'VIVIANE XAVIER MARTINS MEDEIROS'
  'WTEMBERG MARQUES DE OLIVEIRA' 'YASMIM DIAS DE OLIVEIRA'
)

echo -e "\n${BOLD}${CYAN}--- Clientes ALTERADOS no VPS (hide_birthday = true + responsável Eduardo) ---${NC}"
run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" \
  "SELECT '   • ' || name FROM public.clients WHERE hide_birthday = true AND \"responsibleId\" = '${EDUARDO_ID}'::uuid ORDER BY name;" || true
ALTERED_LISTED=$(run_sql_query "SELECT count(*) FROM public.clients WHERE hide_birthday = true AND \"responsibleId\" = '${EDUARDO_ID}'::uuid;" || echo "erro")
ALTERED_LISTED=$(norm_count "$ALTERED_LISTED")

echo -e "\n${BOLD}${CYAN}--- Nomes esperados NÃO encontrados no VPS (conferir manualmente) ---${NC}"
NOT_FOUND=()
FOUND_COUNT=0
for NOME in "${EXPECTED_LIST[@]}"; do
    # normaliza do lado do bash: lower + transliteração de acentos + espaços
    NORM=$(echo "$NOME" | tr '[:upper:]' '[:lower:]' | iconv -f utf-8 -t ascii//TRANSLIT 2>/dev/null | tr -s ' ' | sed 's/^ //; s/ $//')
    [ -z "$NORM" ] && NORM=$(echo "$NOME" | tr '[:upper:]' '[:lower:]')
    SAFE=$(echo "$NORM" | sed "s/'/''/g")
    PREFIX8=$(echo "$SAFE" | cut -c1-8)
    # casamento: exato OU prefixo de 8 caracteres (mesma estratégia parcial do SQL)
    CNT=$(run_container_psql "$DB_CONTAINER" "$DB_USER" "$LOCAL_DB_PASSWORD" "$DB_NAME" \
      "SELECT count(*) FROM public.clients WHERE regexp_replace(trim(translate(lower(coalesce(name,'')), 'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn')), '\s+', ' ', 'g') = '${SAFE}' OR regexp_replace(trim(translate(lower(coalesce(name,'')), 'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn')), '\s+', ' ', 'g') LIKE '${PREFIX8}%';")
    CNT=$(norm_count "$CNT")
    if [ "$CNT" -ge 1 ]; then
        FOUND_COUNT=$((FOUND_COUNT+1))
    else
        NOT_FOUND+=("$NOME")
    fi
done

if [ ${#NOT_FOUND[@]} -eq 0 ]; then
    echo -e "   ${GREEN}Nenhum — todos os 73 nomes esperados foram encontrados no VPS.${NC}"
else
    for nf in "${NOT_FOUND[@]}"; do
        echo -e "   ${YELLOW}⚠ NÃO ENCONTRADO: ${nf}${NC}"
    done
    echo -e "   ${YELLOW}(${#NOT_FOUND[@]} nome(s) da nuvem sem casamento no VPS — conferir grafia com o Douglas.${NC}"
    echo -e "   ${YELLOW}Os 4 nomes só existentes no VPS (SHESMAN/SCHESMAN MARTINS, RODRIGO HIGINO${NC}"
    echo -e "   ${YELLOW}DE SOUZA, DANIL MARTINS DA SILVA, TYRONE MIRANDA) foram tratados por${NC}"
    echo -e "   ${YELLOW}correspondência parcial e não aparecem nesta lista.)${NC}"
fi

# Conferências numeradas
echo -e ""
echo -e "   - 1. Perfil do Eduardo único (por e-mail):        $( [ "${EDUARDO_COUNT:-0}" -eq 1 ] && echo -e "${GREEN}único [OK]${NC}" || echo -e "${RED}${EDUARDO_COUNT:-?} perfis [FALHA]${NC}" )"
echo -e "   - 2. Clientes no conjunto-alvo (PRE/POST iguais): $( [ "${PRE_TARGET:-0}" -ge 1 ] && [ "${PRE_TARGET:-0}" = "${POST_TARGET:-1}" ] && echo -e "${GREEN}${PRE_TARGET:-0} = ${POST_TARGET:-0} [OK]${NC}" || echo -e "${RED}${PRE_TARGET:-0} vs ${POST_TARGET:-0} [FALHA]${NC}" )"
echo -e "   - 3. Clientes do alvo alterados (todos):          $( [ "${POST_CHANGED:-0}" -ge 1 ] && [ "${POST_CHANGED:-0}" = "${POST_TARGET:-1}" ] && echo -e "${GREEN}${POST_CHANGED:-0}/${POST_TARGET:-0} [OK]${NC}" || echo -e "${RED}${POST_CHANGED:-0}/${POST_TARGET:-0} [FALHA]${NC}" )"
echo -e "   - 4. Total de clientes antes/depois (inalterado): $( [ "${TOTAL_BEFORE:-0}" = "${POST_TOTAL:-1}" ] && echo -e "${GREEN}${TOTAL_BEFORE:-0} -> ${POST_TOTAL:-0} [OK] nenhuma linha criada/excluída${NC}" || echo -e "${RED}${TOTAL_BEFORE:-0} -> ${POST_TOTAL:-0} [FALHA]${NC}" )"
echo -e "   - 5. Clientes do Eduardo FORA do alvo (PRE=POST): $( [ "${PRE_EDU_OTHER:-9999}" = "${POST_EDU_OTHER:-9998}" ] && echo -e "${GREEN}${PRE_EDU_OTHER:-0} = ${POST_EDU_OTHER:-0} [OK] nenhuma outra linha tocada${NC}" || echo -e "${RED}${PRE_EDU_OTHER:-?} vs ${POST_EDU_OTHER:-?} [FALHA]${NC}" )"
echo -e "   - 6. Total alterado (esperado >= 73):             $( [ "${POST_CHANGED:-0}" -ge 73 ] && echo -e "${GREEN}${POST_CHANGED:-0} clientes [OK]${NC}" || echo -e "${RED}${POST_CHANGED:-0} clientes [FALHA]${NC}" )"
echo -e "   - 7. Nomes esperados encontrados (exato/parcial): $( [ "${FOUND_COUNT:-0}" -eq 73 ] && echo -e "${GREEN}${FOUND_COUNT}/73 [OK]${NC}" || echo -e "${YELLOW}${FOUND_COUNT}/73 (ver lista de não encontrados acima)${NC}" )"
echo -e "   - 8. Clientes listados como alterados:            ${BOLD}${ALTERED_LISTED:-?}${NC}"

# Validação geral (rigorosa; exit 40 se algo faltar)
VERIFICATION_FAILED=0
if [ "${EDUARDO_COUNT:-0}" -ne 1 ]; then VERIFICATION_FAILED=1; fi
if [ "${PRE_TARGET:-0}" -lt 1 ] || [ "${PRE_TARGET:-0}" != "${POST_TARGET:-1}" ]; then VERIFICATION_FAILED=1; fi
if [ "${POST_CHANGED:-0}" -lt 1 ] || [ "${POST_CHANGED:-0}" != "${POST_TARGET:-1}" ]; then VERIFICATION_FAILED=1; fi
if [ "${TOTAL_BEFORE:-0}" != "${POST_TOTAL:-1}" ]; then VERIFICATION_FAILED=1; fi
if [ "${PRE_EDU_OTHER:-9999}" != "${POST_EDU_OTHER:-9998}" ]; then VERIFICATION_FAILED=1; fi
if [ "${POST_CHANGED:-0}" -lt 73 ]; then VERIFICATION_FAILED=1; fi

if [ $VERIFICATION_FAILED -ne 0 ]; then
    echo -e "\n${RED}=====================================================================${NC}"
    echo -e "${RED}❌ ERRO: A verificação final detectou falhas na operação!             ${NC}"
    echo -e "${RED}Dump de segurança: ${DUMP_FILE}                                          ${NC}"
    echo -e "${RED}A transação já foi commitada — se necessário, restaure o dump acima.${NC}"
    echo -e "${RED}=====================================================================${NC}\n"
    exit $EXIT_VERIFY_FAILED
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN}🎉 ANIVERSÁRIOS OCULTOS + RESPONSÁVEL EDUARDO APLICADOS NO VPS!      ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e "Contêiner eleito:    ${BOLD}${DB_CONTAINER}${NC}"
echo -e "Usuário eleito:      ${BOLD}${DB_USER}${NC}"
echo -e "Banco eleito:        ${BOLD}${DB_NAME}${NC}"
echo -e "Dump de segurança:   ${BOLD}${DUMP_FILE}${NC}"
echo -e "Clientes alterados:  ${BOLD}${POST_CHANGED:-0} (73 nomes exatos + até 4 por correspondência parcial)${NC}"
echo -e "Não encontrados:     ${BOLD}${#NOT_FOUND[@]} nome(s) — ver lista acima para conferência${NC}"
echo -e "${BOLD}${YELLOW}Nota: Eduardo está INATIVO e recebeu a atribuição mesmo assim —${NC}"
echo -e "${BOLD}${YELLOW}decisão consciente do usuário (sem filtro por is_active).${NC}"
echo -e "${BOLD}${YELLOW}Próximo passo: abrir a Agenda em https://sistema.advdouglaspsantos.com.br${NC}"
echo -e "${BOLD}${YELLOW}e conferir que os aniversários desses clientes não aparecem e que o${NC}"
echo -e "${BOLD}${YELLOW}responsável deles é Eduardo.${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"

# Recarga do schema cache do PostgREST (padrão dos scripts 15/16; aqui só
# preventivo — nenhuma estrutura mudou, apenas dados)
run_sql_query "NOTIFY pgrst, 'reload schema';" >/dev/null 2>&1 || true

if [ -n "$PGRST_CONTAINER" ]; then
    echo -e "🔄 Reiniciando contêiner do PostgREST (${PGRST_CONTAINER}) para reconstruir schema cache..."
    docker restart "$PGRST_CONTAINER" >/dev/null 2>&1 || true
    echo -e "${GREEN}✓ Contêiner PostgREST reiniciado com sucesso!${NC}"
fi
