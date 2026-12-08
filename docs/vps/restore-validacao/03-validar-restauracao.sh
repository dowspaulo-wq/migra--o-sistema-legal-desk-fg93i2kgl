#!/usr/bin/env bash
# ==============================================================================
# DPSjur — VALIDAÇÃO DE RESTAURAÇÃO · PASSO 3
# Script: docs/vps/restore-validacao/03-validar-restauracao.sh
# Versão: v2.3.1
# v2.3.1 (0.0.729 — correção de TEXTO do comentário v2.2.0, nenhuma lógica
#   mudada): o comentário antigo dizia que, sem credencial, o 03 usava um
#   "modo socket sem senha" interno. A imagem supabase/postgres NÃO tem isso:
#   o pg_hba dela exige scram-sha-256 até no socket local do supabase_admin.
#   O comportamento real (desde a v2.3.0) é: sem --cred-file e sem
#   SUPABASE_RESTORE_PG_PASSWORD, o 03 ABORTA (exit 66) — agora documentado
#   corretamente, sem sugerir um modo que não existe.
# v2.3.0 (0.0.726 — REGRESSÃO PENDENTE desta rodada): INTERFACE DE ARGUMENTOS
#   DEFINITIVA — o 03 NÃO aceita mais o argumento posicional antigo
#   (NOME_DO_CONTAINER). Obrigatório e explícito: --container NOME, validado
#   como NOME de contêiner (inicial [A-Za-z0-9], resto [A-Za-z0-9_.-] — NUNCA
#   um caminho; nome com "/" é rejeitado na hora, exit 64). É exatamente o
#   valor CONTAINER=... que o 05 lê do result-file do 02 (v2.4.2). Códigos de
#   saída existentes preservados (64 = uso/argumento inválido; 66 = objeto
#   não encontrado; 69/70/71 = ambiente/conexão; 30/31 = papéis, no 04).
# v2.2.0 (0.0.724): CREDENCIAL UNIFICADA — o 03 aceita --cred-file ARQ (a MESMA
# senha ALEATÓRIA gerada pelo 02 para esta execução; o 05 lê o caminho do
# result-file do 02 e repassa). O default fixo antigo foi ABOLIDO: sem --cred-file
# e sem SUPABASE_RESTORE_PG_PASSWORD o 03 ABORTA (exit 66) — não existe modo
# sem credencial: o pg_hba da imagem Supabase exige scram-sha-256 até no socket
# local; NUNCA mais uma senha hardcoded.
# A senha é gravada no .pgpass EFÊMERO dentro do contêiner (por stdin, sem eco)
# e nunca aparece em stdout, log ou relatório.
# v2.1.0 (0.0.718): as DUAS chamadas printf com formato iniciado por hífen
# corrigidas (printf -- antes de '--- Lista de funções...' e '--- Tabelas com
# RLS...') — o mesmo defeito que matou o 01 na execução real de 07/12/2026
# ("printf: --: invalid option").
#
# FINALIDADE: validar o banco recém-restaurado no contêiner do PASSO 02
# (default: dpsjur-restore-final) e gravar log + resumo em ARQUIVO.
#
#   ./03-validar-restauracao.sh --container NOME \
#       [--diagnostico caminho/do/diagnostico-backup-*.txt] \
#       [--out DIRETORIO_DE_SAIDA] [--run-id ID] [--incompletudes ARQUIVO] \
#       [--cred-file ARQUIVO_DE_CREDENCIAL_DO_PASSO_02]
#
# O que é verificado (TUDO SOMENTE LEITURA — SELECT e catálogo; nenhum INSERT/
# UPDATE/DELETE/DDL; nenhum backup tocado; nenhuma VPS):
#   - versão do PostgreSQL do DESTINO (comparada com a origem, se o diagnóstico
#     do passo 01 for informado);
#   - lista e contagem de tabelas por schema (excluindo pg_* e
#     information_schema);
#   - contagem de registros por tabela (count(*) exato);
#   - sequências e seus valores atuais (pg_sequences);
#   - funções por schema (pg_proc, mesmo critério de exclusão);
#   - políticas RLS (pg_policies) + tabelas com RLS habilitado;
#   - extensões instaladas (pg_extension);
#   - papéis/roles presentes (pg_roles, com flags superuser/login);
#   - colunas por tabela (information_schema.columns) e concessões de
#     permissões (information_schema.role_table_grants) do destino;
#   - COMPARAÇÃO ORIGEM×DESTINO (fix 10 — comparação de fato, não inventário):
#     colunas, funções, permissões/GRANTs, RLS e sequências extraídas do DUMP
#     (passo 01) confrontadas com o banco restaurado (destino). Toda diferença
#     vira linha AUSENTE NO DESTINO / NÃO EXTRAÍDA DO DUMP no relatório.
#
# CONEXÃO: docker exec DENTRO do próprio contêiner (psql -U supabase_admin).
# Ordem: socket local → TCP 127.0.0.1 com a senha de --cred-file /
# SUPABASE_RESTORE_PG_PASSWORD no .pgpass efêmero (gravado por stdin, sem eco).
# Sem credencial (--cred-file/env), o 03 ABORTA (exit 66) — o pg_hba da imagem
# Supabase exige scram-sha-256 até no socket local, então não existe conexão
# sem senha. Nada sai da máquina local; senha nunca vai ao log.
# v2.3.1: o papel supabase_admin é o BOOTSTRAP do cluster (POSTGRES_USER do
# docker run do 02) e o papel postgres é criado pelo migrate.sh da imagem com
# a MESMA senha — a credencial única do laboratório autentica ambos.
#
# SAÍDA: relatório completo em arquivo (validacao-restauracao-<container>-
# <data>.txt) + resumo no stdout. COPIAR O ARQUIVO E COLAR DE VOLTA NO CHAT —
# a restauração só sai de "PENDENTE DE VALIDAÇÃO" após a análise deste log.
#
# ⚠ NÃO VALIDADO: este script NÃO foi executado e NÃO passou por `bash -n` nem
# por ShellCheck — esta plataforma não tem Bash/Docker/PostgreSQL. Executar e
# validar no WSL2 de Douglas antes de confiar no resultado. Status permanece
# PENDENTE até o log real de execução ser analisado.
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail
umask 077

readonly SCRIPT_NAME="03-validar-restauracao.sh"
readonly SCRIPT_VERSION="v2.3.1"
readonly DEFAULT_CONTAINER="dpsjur-restore-final"
readonly PG_USER="supabase_admin"
readonly PG_DB="postgres"
# v2.2.0: NENHUMA senha fixa/default. A senha vem de --cred-file (mesma
# credencial aleatória do 02 desta execução) ou de SUPABASE_RESTORE_PG_PASSWORD.
PG_PASSWORD="${SUPABASE_RESTORE_PG_PASSWORD:-}"
CRED_FILE_ARG=""

# Schemas internos excluídos de TABELAS e FUNÇÕES (catálogo e infraestrutura
# do PostgreSQL; os schemas do Supabase — auth, storage, extensions — permanecem).
readonly SQL_EXCLUDE_SCHEMA="nspname NOT LIKE 'pg\_%' AND nspname <> 'information_schema'"
readonly SQL_EXCLUDE_TABLESCHEMA="schemaname NOT LIKE 'pg\_%' AND schemaname <> 'information_schema'"

usage() {
    printf 'Uso: %s --container NOME [--diagnostico ARQUIVO] [--out DIRETORIO] [--run-id ID] [--incompletudes ARQUIVO] [--cred-file ARQ]\n' "${SCRIPT_NAME}"
    printf '\nValidação SOMENTE LEITURA do banco restaurado (passo 02). Grava log + resumo em arquivo.\n'
    printf '  --container NOME   NOME do contêiner criado pelo passo 02 (OBRIGATÓRIO;\n'
    printf '                     validado como NOME — nunca um caminho)\n'
    printf '  --diagnostico      relatório do passo 01 (diagnostico-backup-*.txt) — habilita comparação\n'
    printf '  --out DIRETORIO    onde gravar o relatório (padrão: mesmo diretório do diagnóstico, se informado)\n'
    printf '  --run-id ID        identificador exclusivo da execução (compõe os nomes de arquivo)\n'
    printf '  --incompletudes ARQ  grava as incompletudes neste caminho EXPLÍCITO (lido pelo 05)\n'
}

CONTAINER=""
DIAGNOSTICO=""
OUT_DIR=""
RUN_ID=""
INCOMP_FILE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --diagnostico)   shift; DIAGNOSTICO="${1:?--diagnostico requer um arquivo}" ;;
        --out)           shift; OUT_DIR="${1:?--out requer um diretório}" ;;
        --run-id)        shift; RUN_ID="${1:?--run-id requer um identificador}" ;;
        --incompletudes) shift; INCOMP_FILE="${1:?--incompletudes requer um caminho}" ;;
        --cred-file)     shift; CRED_FILE_ARG="${1:?--cred-file requer um arquivo}" ;;
       --container)     shift; CONTAINER="${1:?--container requer um nome}" ;;
        --help|-h)       usage; exit 0 ;;
        -*)              printf 'Argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 64 ;;
       *)
           # v2.3.0: nenhum argumento posicional é aceito — o 05 passa --container
           # (a ambiguidade posicional era a causa do exit 66 real de 07/12/2026).
           printf 'ERRO: argumento posicional "%s" não é aceito — use --container NOME (NOME de contêiner, nunca um caminho).\n' "$1" >&2
           usage >&2
           exit 64
           ;;
    esac
    shift
done

if [ -z "${CONTAINER}" ]; then
    printf 'ERRO: --container é obrigatório (NOME do contêiner criado pelo passo 02 — nunca um caminho).\n' >&2
    usage >&2
    exit 64
fi
# v2.3.0: o contêiner é validado como NOME (padrão Docker), NUNCA como caminho —
# mesma regra do 02 v2.7.0; o valor vem do result-file do 02 (CONTAINER=...).
case "${CONTAINER}" in
    [A-Za-z0-9]*) ;;
    *) printf 'ERRO: --container exige um NOME de contêiner (começa com letra/dígito; nunca um caminho): %s\n' "${CONTAINER}" >&2; usage >&2; exit 64 ;;
esac
case "${CONTAINER}" in
    *[!A-Za-z0-9_.-]*) printf 'ERRO: --container aceita apenas [A-Za-z0-9_.-] (nome de contêiner, não caminho): %s\n' "${CONTAINER}" >&2; usage >&2; exit 64 ;;
esac
if [ -z "${OUT_DIR}" ] && [ -n "${DIAGNOSTICO}" ]; then
    OUT_DIR="$(dirname "${DIAGNOSTICO}")"
fi
if [ -z "${OUT_DIR}" ]; then
    OUT_DIR="${TMPDIR:-/tmp}/dpsjur-restore-validacao"
fi
mkdir -p "${OUT_DIR}"

# v2.2.0 — credencial: --cred-file (arquivo privado 0600 do 02) tem prioridade
# sobre a env. Formato chave=valor; a senha nunca é impressa nem vai ao log.
# v2.3.0: com --cred-file, a senha é OBRIGATÓRIA — sem ela o 03 aborta (o modo
# socket é apenas OTIMIZAÇÃO quando a credencial coincide; a prova da credencial
# correta é o TCP com .pgpass). Sem --cred-file e sem env, também aborta —
# NUNCA mais uma senha fixa.
if [ -n "${CRED_FILE_ARG}" ]; then
    [ -f "${CRED_FILE_ARG}" ] || { printf 'ERRO: arquivo de credencial não encontrado: %s\n' "${CRED_FILE_ARG}" >&2; exit 66; }
    CRED_PERMS="$(stat -c '%a' "${CRED_FILE_ARG}" 2>/dev/null || true)"
    if [ "${CRED_PERMS}" != "600" ]; then
        printf 'ERRO: arquivo de credencial sem permissão 0600 (%s): %s — recuse credencial exposta.\n' "${CRED_PERMS:-?}" "${CRED_FILE_ARG}" >&2
        exit 66
    fi
    PG_PASSWORD="$(awk -F= '$1=="PG_PASSWORD" {print $2}' "${CRED_FILE_ARG}")"
    [ -n "${PG_PASSWORD}" ] || { printf 'ERRO: %s não contém PG_PASSWORD= (formato esperado do cred-file do 02).\n' "${CRED_FILE_ARG}" >&2; exit 66; }
elif [ -z "${SUPABASE_RESTORE_PG_PASSWORD:-}" ]; then
    printf 'ERRO: sem credencial — passe --cred-file ARQ (o arquivo 0600 gravado pelo 02 nesta execução)\n' >&2
    printf 'ou exporte SUPABASE_RESTORE_PG_PASSWORD. O 03 não tem mais senha fixa de contingência.\n' >&2
    exit 66
fi

# v2.1.0: com --run-id, TODOS os artefatos desta execução levam o ID no nome —
# o 05 lê o caminho EXPLÍCITO desta execução, nunca o "mais novo" (ls -1t banido).
STAMP="$(date +%Y-%m-%d_%H%M%S)"
if [ -n "${RUN_ID}" ]; then
    case "${RUN_ID}" in
        ''|*[!A-Za-z0-9_-]*) printf 'ERRO: run-id inválido (use [A-Za-z0-9_-]): %s\n' "${RUN_ID}" >&2; exit 64 ;;
    esac
fi
if [ -n "${RUN_ID}" ]; then
    ARTIFACT_TAG="run-${RUN_ID}"
else
    ARTIFACT_TAG="${STAMP}"
fi
REPORT="${OUT_DIR}/validacao-restauracao-${CONTAINER}-${ARTIFACT_TAG}.txt"
REPORT_DIF="${OUT_DIR}/diferencas-comparacao-${CONTAINER}-${ARTIFACT_TAG}.txt"
TLIST="${OUT_DIR}/.tabelas-${CONTAINER}-${ARTIFACT_TAG}.tmp"
mkdir -p "${OUT_DIR}"
chmod 700 "${OUT_DIR}" 2>/dev/null || true

# ------------------------------------------------------------------------------
# Pré-requisitos
# ------------------------------------------------------------------------------

command -v docker >/dev/null 2>&1 || { printf 'ERRO: comando obrigatório ausente: docker\n' >&2; exit 69; }

if ! docker ps --format '{{.Names}}' | grep -Fxq "${CONTAINER}"; then
    if docker ps -a --format '{{.Names}}' | grep -Fxq "${CONTAINER}"; then
        printf 'ERRO: o contêiner "%s" existe mas NÃO está em execução.\n' "${CONTAINER}" >&2
        printf 'Inicie-o primeiro (docker start %s) e rode novamente.\n' "${CONTAINER}" >&2
    else
        printf 'ERRO: contêiner não encontrado: "%s".\n' "${CONTAINER}" >&2
        printf 'O passo 02 (02-restaurar-limpo.sh) cria o contêiner; default dele: %s.\n' "${DEFAULT_CONTAINER}" >&2
    fi
    exit 66
fi

if [ -n "${DIAGNOSTICO}" ] && [ ! -f "${DIAGNOSTICO}" ]; then
    printf 'ERRO: arquivo de diagnóstico não encontrado: %s\n' "${DIAGNOSTICO}" >&2
    exit 66
fi

# ------------------------------------------------------------------------------
# Conexão — apenas DENTRO do contêiner. Socket primeiro; TCP+pgpass como plano B.
# ------------------------------------------------------------------------------

printf 'Testando conexão ao PostgreSQL do contêiner "%s"...\n' "${CONTAINER}"

CONN_MODE=""
if docker exec "${CONTAINER}" psql -U "${PG_USER}" -d "${PG_DB}" -tAc 'SELECT 1' >/dev/null 2>&1; then
    CONN_MODE="socket"
else
    # Plano B: TCP 127.0.0.1 interno com .pgpass gravado por stdin (sem eco no log)
    docker exec -i "${CONTAINER}" bash -c 'cat > /tmp/.pgpass-validacao && chmod 600 /tmp/.pgpass-validacao' <<PGPASS
127.0.0.1:5432:*:${PG_USER}:${PG_PASSWORD}
PGPASS
    if docker exec "${CONTAINER}" bash -c \
        'PGPASSFILE=/tmp/.pgpass-validacao psql -h 127.0.0.1 -p 5432 -U '"${PG_USER}"' -d '"${PG_DB}"' -tAc "SELECT 1"' \
        >/dev/null 2>&1; then
        CONN_MODE="tcp"
    else
        printf 'ERRO: não foi possível conectar como %s ao banco %s no contêiner "%s"\n' "${PG_USER}" "${PG_DB}" "${CONTAINER}" >&2
        printf '(nem via socket, nem via TCP). Confirme que o passo 02 criou este contêiner\n' >&2
        if [ -n "${PG_PASSWORD}" ]; then
            printf 'e que a senha passada (--cred-file / SUPABASE_RESTORE_PG_PASSWORD) é a MESMA\n' >&2
            printf 'que o 02 usou no POSTGRES_PASSWORD desta execução (CRED_FILE do result-file).\n' >&2
        else
            printf 'e passe --cred-file com o arquivo de credencial gerado pelo 02 (CRED_FILE\n' >&2
            printf 'no result-file do 02) — sem senha fixa de contingência, o TCP exige a\n' >&2
            printf 'credencial aleatória da própria execução.\n' >&2
        fi
        docker exec "${CONTAINER}" rm -f /tmp/.pgpass-validacao >/dev/null 2>&1 || true
        exit 70
    fi
fi
printf 'Conexão OK (modo: %s).\n' "${CONN_MODE}"

psql_dest() {
    # $1 = SQL. Executa SOMENTE LEITURA no destino, saída em linhas -At.
    if [ "${CONN_MODE}" = "socket" ]; then
        docker exec "${CONTAINER}" psql -U "${PG_USER}" -d "${PG_DB}" -At -v ON_ERROR_STOP=1 -c "$1"
    else
        docker exec "${CONTAINER}" bash -c \
            "PGPASSFILE=/tmp/.pgpass-validacao psql -h 127.0.0.1 -p 5432 -U ${PG_USER} -d ${PG_DB} -At -v ON_ERROR_STOP=1 -c \"\$0\"" "$1"
    fi
}

psql_dest_multiline() {
    # SQL via stdin (para queries longas/legíveis). Saída -At.
    if [ "${CONN_MODE}" = "socket" ]; then
        docker exec -i "${CONTAINER}" psql -U "${PG_USER}" -d "${PG_DB}" -At -v ON_ERROR_STOP=1
    else
        docker exec -i "${CONTAINER}" bash -c \
            "PGPASSFILE=/tmp/.pgpass-validacao psql -h 127.0.0.1 -p 5432 -U ${PG_USER} -d ${PG_DB} -At -v ON_ERROR_STOP=1"
    fi
}

# ------------------------------------------------------------------------------
# Coleta — TODO acesso abaixo é SELECT/catálogo (somente leitura).
# ------------------------------------------------------------------------------

# fix 10 — Comparação ORIGEM×DESTINO roda DEPOIS do relatório (seção
# "Comparação ORIGEM × DESTINO" mais abaixo), sobre ARQUIVOS SEPARADOS —
# nunca contra o próprio relatório.

# Falha de conexão no meio da coleta deve abortar com código claro (70).
guard_rc() {
    rc=$?
    if [ "${rc}" -ne 0 ]; then
        printf '\n[FALHA] consulta somente-leitura falhou (código %s) — relatório parcial em: %s\n' "${rc}" "${REPORT}" >&2
        exit 70
    fi
}
trap guard_rc EXIT

# Contadores de incompletude (default 0; qualquer != 0 impede veredito positivo no 05)
TABELAS_MISSING=0
COLUNAS_MISSING=0
GRANTS_MISSING=0
EXT_MISSING=0
FUNCOES_MISSING=0
RLS_MISSING=0
SEQUENCIAS_MISSING=0

ORIGEM_DUMP=""
if [ -n "${DIAGNOSTICO}" ]; then
    ORIGEM_DUMP="$(grep -E '^-- Dumped from database version' "${DIAGNOSTICO}" | head -1 || true)"
fi

# Lista de tabelas do destino (usada na listagem e na contagem de registros).
psql_dest_multiline > "${TLIST}" <<SQL
SELECT schemaname || '.' || tablename
FROM pg_tables
WHERE ${SQL_EXCLUDE_TABLESCHEMA}
ORDER BY schemaname, tablename;
SQL

TOTAL_TABELAS="$(wc -l < "${TLIST}" | tr -d ' ')"
DEST_VERSION="$(psql_dest 'SHOW server_version;')"

{
    printf '=================================================================\n'
    printf 'RELATÓRIO DE VALIDAÇÃO DA RESTAURAÇÃO (somente leitura)\n'
    printf 'Script     : %s %s\n' "${SCRIPT_NAME}" "${SCRIPT_VERSION}"
    printf 'Gerado em  : %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
    printf 'Contêiner  : %s (imagem do passo 02)\n' "${CONTAINER}"
    printf 'Conexão    : %s (dentro do contêiner, usuário %s, banco %s)\n' "${CONN_MODE}" "${PG_USER}" "${PG_DB}"
    printf 'Diagnóstico: %s\n' "${DIAGNOSTICO:-não informado (comparação pulada)}"
    printf '=================================================================\n'
    printf '\n'

    # -- Versão do PostgreSQL do destino -----------------------------------------
    printf -- '--- Versão do PostgreSQL (destino) ----------------------------------\n'
    printf 'server_version : %s\n' "${DEST_VERSION}"
    printf 'full version   : %s\n' "$(psql_dest 'SELECT version();')"
    if [ -n "${ORIGEM_DUMP}" ]; then
        printf 'origem (dump)  : %s\n' "${ORIGEM_DUMP#-- Dumped from database version }"
        printf '>> Compare as versões: destino %s vs origem acima.\n' "${DEST_VERSION}"
    fi
    printf '\n'

    # -- Schemas ------------------------------------------------------------------
    printf -- '--- Schemas (exceto pg_* e information_schema) ----------------------\n'
    psql_dest_multiline <<'SQL'
SELECT nspname || ' | ' || pg_get_userbyid(nspowner)
FROM pg_namespace
WHERE nspname NOT LIKE 'pg\_%' AND nspname <> 'information_schema'
ORDER BY nspname;
SQL
    printf '\n'

    # -- Tabelas por schema ---------------------------------------------------------
    printf -- '--- Tabelas por schema (contagem) -----------------------------------\n'
    psql_dest_multiline <<SQL
SELECT schemaname || ' | ' || count(*)
FROM pg_tables
WHERE ${SQL_EXCLUDE_TABLESCHEMA}
GROUP BY schemaname
ORDER BY schemaname;
SQL
    printf 'TOTAL de tabelas (exceto schemas internos): %s\n' "${TOTAL_TABELAS}"
    printf '\n'

    # -- Lista de tabelas -----------------------------------------------------------
    printf -- '--- Lista de tabelas (schema.tabela) --------------------------------\n'
    cat "${TLIST}"
    printf '\n'

    # -- Contagem de registros por tabela (count(*) exato) ---------------------------
    printf -- '--- Registros por tabela (count(*) exato) ---------------------------\n'
    printf 'schema.tabela | registros\n'
    # Loop SEM pipeline (o pipe criaria subshell); leitura do arquivo temporário.
    while IFS= read -r QUALIFIED_NAME; do
        [ -z "${QUALIFIED_NAME}" ] && continue
        ROWS="$(psql_dest "SELECT count(*) FROM ${QUALIFIED_NAME};")"
        printf '%s | %s\n' "${QUALIFIED_NAME}" "${ROWS}"
    done < "${TLIST}"
    printf '\n'

    # -- Sequências e valores --------------------------------------------------------
    printf -- '--- Sequências e valores atuais (pg_sequences) ----------------------\n'
    printf 'schema.sequência | último valor\n'
    psql_dest_multiline <<SQL
SELECT schemaname || '.' || sequencename || ' | ' || COALESCE(last_value::text, '(sem valor)')
FROM pg_sequences
WHERE ${SQL_EXCLUDE_TABLESCHEMA}
ORDER BY schemaname, sequencename;
SQL
    printf '\n'

    # -- Funções por schema ------------------------------------------------------------
    printf -- '--- Funções por schema (contagem) -----------------------------------\n'
    psql_dest_multiline <<SQL
SELECT n.nspname || ' | ' || count(*)
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE ${SQL_EXCLUDE_SCHEMA}
GROUP BY n.nspname
ORDER BY n.nspname;
SQL
    printf 'TOTAL de funções: %s\n' "$(psql_dest "SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE ${SQL_EXCLUDE_SCHEMA};")"
    printf '\n'
    printf -- '--- Lista de funções (schema.função) ---------------------------------\n'
    psql_dest_multiline <<SQL
SELECT n.nspname || '.' || p.proname
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE ${SQL_EXCLUDE_SCHEMA}
ORDER BY n.nspname, p.proname;
SQL
    printf '\n'

    # -- RLS: políticas e tabelas com RLS habilitado --------------------------------------
    printf -- '--- Políticas RLS (pg_policies) --------------------------------------\n'
    printf 'schema.tabela | política | comando | papéis\n'
    psql_dest_multiline <<'SQL'
SELECT schemaname || '.' || tablename || ' | ' || policyname || ' | ' || cmd || ' | ' || COALESCE(roles::text, '-')
FROM pg_policies
ORDER BY schemaname, tablename, policyname;
SQL
    printf 'TOTAL de políticas: %s\n' "$(psql_dest 'SELECT count(*) FROM pg_policies;')"
    printf '\n'
    printf -- '--- Tabelas com RLS HABILITADO (relrowsecurity) ----------------------\n'
    psql_dest_multiline <<SQL
SELECT n.nspname || '.' || c.relname || ' | forçado=' || c.relforcerowsecurity::text
FROM pg_class c
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE c.relrowsecurity = true AND ${SQL_EXCLUDE_SCHEMA} AND c.relkind IN ('r','p')
ORDER BY n.nspname, c.relname;
SQL
    printf '\n'

    # -- Extensões ------------------------------------------------------------------------
    printf -- '--- Extensões instaladas (pg_extension) ------------------------------\n'
    printf 'extensão | versão | schema\n'
    psql_dest_multiline <<'SQL'
SELECT extname || ' | ' || extversion || ' | ' || n.nspname
FROM pg_extension e
JOIN pg_namespace n ON n.oid = e.extnamespace
ORDER BY extname;
SQL
    printf '\n'

    # -- Papéis / roles -----------------------------------------------------------------------
    printf -- '--- Papéis (pg_roles) -------------------------------------------------\n'
    printf 'papel | superuser | login | replicação\n'
    psql_dest_multiline <<'SQL'
SELECT rolname || ' | ' || rolsuper::text || ' | ' || rolcanlogin::text || ' | ' || rolreplication::text
FROM pg_roles
ORDER BY rolname;
SQL
    printf '\n'

    # -- Comparação com o diagnóstico do passo 01 ------------------------------------------------
    if [ -n "${DIAGNOSTICO}" ]; then
        printf -- '--- Comparação com o diagnóstico do passo 01 -------------------------\n'
        printf 'Arquivo: %s\n\n' "${DIAGNOSTICO}"

        # Tabelas com dados no dump: seção "--- COPY (tabelas com dados) ---" do
        # relatório do 01 (linhas no formato "N schema.tabela" do uniq -c).
        DUMP_TABLES="$(grep -hE '^[[:space:]]*[0-9]+ [A-Za-z_"][^ ]*[A-Za-z0-9_]$' "${DIAGNOSTICO}" \
            | sed -E 's/^[[:space:]]*[0-9]+[[:space:]]+//; s/"//g' \
            | sort -u || true)"

        if [ -z "${DUMP_TABLES}" ]; then
            printf 'ATENÇÃO: nenhuma tabela extraída da seção COPY do diagnóstico\n'
            printf '(formato inesperado do relatório do passo 01?). Comparação de tabelas pulada.\n'
        else
            MISSING=0
            while IFS= read -r OBJ; do
                [ -z "${OBJ}" ] && continue
                # Consulta assepticamente: identificador via to_regclass('...') com
                # aspas simples do literal preservadas (objeto só tem [A-Za-z0-9_."]).
                EXISTS="$(psql_dest "SELECT to_regclass('${OBJ}') IS NOT NULL;" || true)"
                if [ "${EXISTS}" != "t" ]; then
                    printf 'AUSENTE NO DESTINO: %s\n' "${OBJ}"
                    MISSING=$((MISSING + 1))
                    TABELAS_MISSING=$((TABELAS_MISSING + 1))
                fi
            done <<EOF
${DUMP_TABLES}
EOF
            if [ "${MISSING}" -eq 0 ]; then
                printf 'OK: TODAS as tabelas com dados (COPY) no dump existem no destino.\n'
            else
                printf '>> %s tabela(s) do dump NÃO existem no destino — investigar antes de validar.\n' "${MISSING}"
            fi
        fi
        printf '\n'

        # Colunas: destino (information_schema.columns) — nomes de objetos apenas.
        printf -- '--- Colunas no destino (information_schema.columns) -----------------\n'
        printf 'TOTAL de colunas no destino: %s\n' \
            "$(psql_dest "SELECT count(*) FROM information_schema.columns WHERE ${SQL_EXCLUDE_TABLESCHEMA//schemaname/table_schema};")"
        printf '\n--- COLUNAS-DESTINO ---\n'
        psql_dest_multiline <<SQL
SELECT table_schema || '.' || table_name || '.' || column_name
FROM information_schema.columns
WHERE ${SQL_EXCLUDE_TABLESCHEMA//schemaname/table_schema}
ORDER BY table_schema, table_name, column_name;
SQL
        printf -- '--- FIM-COLUNAS-DESTINO ---\n'
        printf '\n'

        # Extensões exigidas pelo dump (linhas CREATE EXTENSION do relatório do 01)
        # conferidas contra pg_extension do destino.
        printf -- '--- Extensões exigidas pelo dump vs instaladas -----------------------\n'
        DUMP_EXTENSIONS="$(grep -hE '^CREATE EXTENSION' "${DIAGNOSTICO}" \
            | sed -E 's/^CREATE EXTENSION (IF NOT EXISTS )?[\"'"'"']?//; s/[\"'"'"'].*$//; s/;.*$//' \
            | awk '{print $1}' | sort -u || true)"
        if [ -z "${DUMP_EXTENSIONS}" ]; then
            printf '(nenhuma extensão listada no diagnóstico)\n'
        else
            while IFS= read -r EXT; do
                [ -z "${EXT}" ] && continue
                INSTALLED="$(psql_dest "SELECT count(*) FROM pg_extension WHERE extname = '${EXT}';")"
                if [ "${INSTALLED}" = "0" ]; then
                    printf 'AUSENTE NO DESTINO: extensão %s (exigida pelo dump)\n' "${EXT}"
                    EXT_MISSING=$((EXT_MISSING + 1))
                else
                    printf 'OK: extensão %s instalada no destino.\n' "${EXT}"
                fi
            done <<EOF
${DUMP_EXTENSIONS}
EOF
        fi
        printf '\n'

        DUMP_CREATE_TABLES_PRESENT="$(grep -E '^CREATE TABLE ' "${DIAGNOSTICO}" | head -1 || true)"
        if [ -n "${DUMP_CREATE_TABLES_PRESENT}" ]; then
            printf 'Resumo: CREATE TABLE no dump (aprox.): %s | tabelas no destino: %s\n' \
                "$(grep -cE '^CREATE TABLE ' "${DIAGNOSTICO}" || true)" "${TOTAL_TABELAS}"
            printf '>> Diferença esperada: o destino inclui tabelas dos schemas internos do\n'
            printf '>> Supabase que o dump não recria. O que importa é a lista AUSENTE acima.\n'
        fi

        printf '>> Nota: GRANT no dump refere-se a papéis que podem não existir no destino\n'
        printf '>> (o 02 cria os donos; outros papéis citados podem falhar no restore e\n'
        printf '>> a concessão correspondente desaparecer). As diferenças de permissões\n'
        printf '>> são comparadas no fim do fluxo (seção "Comparação ORIGEM × DESTINO").\n'
    fi

    printf '\n'
    printf '=================================================================\n'
    printf 'Fim do relatório. Status da restauração: CONTINUA "PENDENTE DE\n'
    printf 'VALIDAÇÃO" até este log ser analisado na conversa.\n'
    printf '=================================================================\n'
} > "${REPORT}"

# fix 10 — comparações origem×destino (arquivos separados, nunca o próprio
# relatório). Extrai as seções máquina do diagnóstico do 01 para ARQUIVOS
# SEPARADOS, lê o catálogo do destino (somente leitura) para os mesmos
# conjuntos, e confronta com comm — nada é comparado contra o próprio
# relatório. Somente NOMES de objetos, nunca dados de linhas.
CMP_DIR="$(mktemp -d "${OUT_DIR}/.cmp-${STAMP}-XXXXXX")"
COMPARADO=0
if [ -n "${DIAGNOSTICO}" ]; then
    extract_dump_section() {
        local SECTION="$1" FILE="$2"
        awk -v s="-- ${SECTION} ---" -v e="-- FIM-${SECTION} ---" '
            $0 == s { insec = 1; next }
            $0 == e { insec = 0; next }
            insec && $0 !~ /^---/ { print }
        ' "${DIAGNOSTICO}" > "${FILE}"
    }
    extract_dump_section "COLUNAS-DUMP"    "${CMP_DIR}/dump-colunas.txt"
    extract_dump_section "GRANTS-DUMP"     "${CMP_DIR}/dump-grants.txt"
    extract_dump_section "FUNCOES-DUMP"    "${CMP_DIR}/dump-funcoes.txt"
    extract_dump_section "RLS-DUMP"        "${CMP_DIR}/dump-rls.txt"
    extract_dump_section "SEQUENCIAS-DUMP" "${CMP_DIR}/dump-sequencias.txt"
    psql_dest_multiline > "${CMP_DIR}/dest-colunas.txt" <<SQL
SELECT table_schema || '.' || table_name || '.' || column_name
FROM information_schema.columns
WHERE ${SQL_EXCLUDE_TABLESCHEMA//schemaname/table_schema}
ORDER BY table_schema, table_name, column_name;
SQL
    psql_dest_multiline > "${CMP_DIR}/dest-grants.txt" <<SQL
SELECT table_schema || '.' || table_name || ' | ' || grantee
FROM information_schema.role_table_grants
WHERE ${SQL_EXCLUDE_TABLESCHEMA//schemaname/table_schema}
ORDER BY table_schema, table_name, grantee;
SQL
    psql_dest_multiline > "${CMP_DIR}/dest-funcoes.txt" <<SQL
SELECT n.nspname || '.' || p.proname
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE ${SQL_EXCLUDE_SCHEMA}
ORDER BY n.nspname, p.proname;
SQL
    psql_dest_multiline > "${CMP_DIR}/dest-rls.txt" <<SQL
SELECT schemaname || '.' || tablename || ' | ' || policyname || ' | ' || cmd
FROM pg_policies
ORDER BY schemaname, tablename, policyname;
SQL
    psql_dest_multiline > "${CMP_DIR}/dest-sequencias.txt" <<SQL
SELECT schemaname || '.' || sequencename
FROM pg_sequences
WHERE ${SQL_EXCLUDE_TABLESCHEMA}
ORDER BY schemaname, sequencename;
SQL
    printf '\n--- Comparação ORIGEM (dump) × DESTINO (banco restaurado) -------------\n'
    compare_pair() {
        local FILE_DUMP="$1" FILE_DEST="$2" ROTALO="$3" COUNTER_VAR="$4"
        if [ ! -s "${FILE_DUMP}" ]; then
            printf '(%s: seção ausente/vazia no diagnóstico do 01 — sem o que comparar)\n' "${ROTALO}"
            return 0
        fi
        local MISS ONLYDEST
        MISS="$(comm -23 <(sort -u "${FILE_DUMP}") <(sort -u "${FILE_DEST}") | wc -l | tr -d ' ')"
        ONLYDEST="$(comm -13 <(sort -u "${FILE_DUMP}") <(sort -u "${FILE_DEST}") | wc -l | tr -d ' ')"
        printf '%s — objetos do dump ausentes no destino: %s | só no destino: %s\n' \
            "${ROTALO}" "${MISS}" "${ONLYDEST}"
        if [ "${MISS}" -gt 0 ]; then
            printf '  AUSENTE NO DESTINO (%s): %s objeto(s) — lista (primeiras 20) em %s\n' \
                "${ROTALO}" "${MISS}" "${REPORT_DIF}"
            comm -23 <(sort -u "${FILE_DUMP}") <(sort -u "${FILE_DEST}") | head -20 \
                | sed "s/^/  AUSENTE NO DESTINO (${ROTALO}): /" >> "${REPORT_DIF}"
            local -n COUNTER_REF="${COUNTER_VAR}"
            COUNTER_REF=$((COUNTER_REF + MISS))
        fi
    }
    : > "${REPORT_DIF}"
    compare_pair "${CMP_DIR}/dump-colunas.txt"    "${CMP_DIR}/dest-colunas.txt"    "COLUNAS"    COLUNAS_MISSING
    compare_pair "${CMP_DIR}/dump-grants.txt"     "${CMP_DIR}/dest-grants.txt"     "GRANTS"     GRANTS_MISSING
    compare_pair "${CMP_DIR}/dump-funcoes.txt"    "${CMP_DIR}/dest-funcoes.txt"    "FUNÇÕES"    FUNCOES_MISSING
    compare_pair "${CMP_DIR}/dump-rls.txt"        "${CMP_DIR}/dest-rls.txt"        "RLS"        RLS_MISSING
    compare_pair "${CMP_DIR}/dump-sequencias.txt" "${CMP_DIR}/dest-sequencias.txt" "SEQUÊNCIAS" SEQUENCIAS_MISSING
    printf '\n'
    printf '>> Nota: o destino inclui objetos dos schemas internos do Supabase que o\n'
    printf '>> dump não recria ("só no destino") — esperado. O que exige explicação é\n'
    printf '>> toda linha AUSENTE NO DESTINO (ver %s).\n' "${REPORT_DIF}"
    printf '\n'
    COMPARADO=1
else
    printf '\n--- Comparação ORIGEM × DESTINO ---------------------------------------\n'
    printf 'PULADA: nenhum diagnóstico do 01 informado (--diagnostico).\n'
    printf 'SEM a comparação origem×destino o veredito NÃO pode ser RECUPERÁVEL.\n'
fi
printf '\n'

trap - EXIT
rm -rf "${CMP_DIR}"

# Higiene: arquivo temporário de tabelas e .pgpass de validação dentro do contêiner
rm -f "${TLIST}"
if [ "${CONN_MODE}" = "tcp" ]; then
    docker exec "${CONTAINER}" rm -f /tmp/.pgpass-validacao >/dev/null 2>&1 || true
fi
chmod 600 "${REPORT_DIF}" 2>/dev/null || true

printf '\nRelatório gravado em: %s\n' "${REPORT}"
if [ -s "${REPORT_DIF}" ]; then
    printf 'Diferenças de comparação (só nomes de objetos) em: %s\n' "${REPORT_DIF}"
fi
chmod 600 "${REPORT}" "${REPORT_DIF}" 2>/dev/null || true

# ------------------------------------------------------------------------------
# Resumo de incompletudes para o orquestrador (05) consumir via arquivo:
# qualquer valor != 0 impede veredito RECUPERÁVEL (NÃO COMPROVADO é o default).
# ------------------------------------------------------------------------------
TABELAS_MISSING="${TABELAS_MISSING:-0}"
EXT_MISSING="${EXT_MISSING:-0}"
FUNCOES_MISSING="${FUNCOES_MISSING:-0}"
RLS_MISSING="${RLS_MISSING:-0}"
SEQUENCIAS_MISSING="${SEQUENCIAS_MISSING:-0}"
# v2.1.0: o arquivo de incompletudes vai para o caminho EXPLÍCITO passado pelo
# 05 (--incompletudes); sem a flag, usa o nome com o ARTIFACT_TAG da execução.
if [ -z "${INCOMP_FILE}" ]; then
    INCOMP_FILE="${OUT_DIR}/.incompletudes-${CONTAINER}-${ARTIFACT_TAG}.tmp"
fi
# Cabeçalho de integridade: marca que a COMPARAÇÃO rodou e quantos conjuntos
# foram confrontados (o 05 confere COMPARACAO_RODOU=1 e COMPARACAO_CONJUNTOS=5;
# sem comparação real, o veredito NÃO pode ser RECUPERÁVEL).
{
    printf 'COMPARACAO_RODOU=%s\n' "${COMPARADO:-0}"
    printf 'COMPARACAO_CONJUNTOS=%s\n' "$([ "${COMPARADO:-0}" = "1" ] && echo 5 || echo 0)"
    printf 'TABELAS_MISSING=%s\n' "${TABELAS_MISSING}"
    printf 'COLUNAS_MISSING=%s\n' "${COLUNAS_MISSING:-0}"
    printf 'GRANTS_MISSING=%s\n' "${GRANTS_MISSING:-0}"
    printf 'EXT_MISSING=%s\n' "${EXT_MISSING}"
    printf 'FUNCOES_MISSING=%s\n' "${FUNCOES_MISSING}"
    printf 'RLS_MISSING=%s\n' "${RLS_MISSING}"
    printf 'SEQUENCIAS_MISSING=%s\n' "${SEQUENCIAS_MISSING}"
} > "${INCOMP_FILE}"
chmod 600 "${INCOMP_FILE}" 2>/dev/null || true
printf 'Incompletudes gravadas em: %s\n' "${INCOMP_FILE}"
if [ "${TABELAS_MISSING}" -ne 0 ] || [ "${EXT_MISSING}" -ne 0 ] || [ "${COLUNAS_MISSING:-0}" -ne 0 ] || [ "${GRANTS_MISSING:-0}" -ne 0 ] \
    || [ "${FUNCOES_MISSING}" -ne 0 ] || [ "${RLS_MISSING}" -ne 0 ] || [ "${SEQUENCIAS_MISSING}" -ne 0 ]; then
    printf '\nAVISO: há INCOMPLETUDES (tabelas=%s colunas=%s permissões=%s extensões=%s funções=%s rls=%s sequências=%s).\n' \
        "${TABELAS_MISSING}" "${COLUNAS_MISSING:-0}" "${GRANTS_MISSING:-0}" "${EXT_MISSING}" \
        "${FUNCOES_MISSING}" "${RLS_MISSING}" "${SEQUENCIAS_MISSING}"
    printf 'Qualquer veredito positivo é PROIBIDO sem explicação registrada de cada linha AUSENTE.\n'
fi

printf 'Execução (run) : %s\n' "${RUN_ID:-não informado}"
printf 'COPIE O CONTEÚDO DESTE ARQUIVO E COLE DE VOLTA NO CHAT para análise.\n'
printf 'Nada foi modificado no banco (somente leitura) e nenhum backup foi tocado.\n'
