#!/usr/bin/env bash
# ==============================================================================
# DPSjur — VALIDAÇÃO DE RESTAURAÇÃO · PASSO 1
# Script: docs/vps/restore-validacao/01-diagnostico-backup.sh
# Versão: v2.0.0
# v2.0.0 (fix 10): acrescenta extração de FUNÇÕES, políticas RLS e SEQUÊNCIAS
# do dump (seções máquina --- FUNCOES-DUMP ---, --- RLS-DUMP --- e
# --- SEQUENCIAS-DUMP ---), confrontadas com o destino pelo 03. v1.1.0 já
# extraía COLUNAS (--- COLUNAS-DUMP ---) e PERMISSÕES (--- GRANTS-DUMP ---).
# v2.1.1 (0.0.717): printf com formato iniciado por hífen corrigido — os
# marcadores FIM-* passam o formato com printf -- (a execução real de
# 07/12/2026 morreu com "printf: --: invalid option", o que também impediu
# os marcadores FIM-* de sair no relatório e quebrou a extração do 03).
# v2.1.1: CONFIDENCIALIDADE — linhas CREATE ROLE/ALTER ROLE saem com a
# cláusula PASSWORD REDIGIDA; nenhuma credencial chega ao relatório.
#
# FINALIDADE: diagnóstico do arquivo de backup .sql.gz SEM abrir banco e SEM
# restaurar nada. O caminho do arquivo é recebido como $1.
#
#   ./01-diagnostico-backup.sh ./sbjur_backup_2026-11-11_030001.sql.gz
#   (a partir do diretório ATUAL que contém o .sql.gz — sem caminho fixo)
#
# O que é extraído (tudo via zcat/grep sobre o próprio .sql.gz):
#   - cabeçalho do pg_dump (versão do pg_dump e do servidor de origem —
#     confirma a versão REAL do PostgreSQL de origem);
#   - lista de CREATE EXTENSION;
#   - lista de papéis (CREATE ROLE / ALTER ROLE);
#   - donos (OWNER TO / ALTER ... OWNER) mais frequentes;
#   - presença do event trigger `pgrst_drop_watch` (a lição da Tentativa 2);
#   - contagem aproximada de CREATE TABLE / CREATE FUNCTION / CREATE POLICY;
#   - eventos de COPY (tabelas com dados).
#
# SAÍDA: relatório textual no stdout (e cópia em arquivo com data, ao lado do
# próprio .sql.gz) pronto para colar de volta no chat.
#
# ⚠ NÃO VALIDADO: este script NÃO foi executado e NÃO passou por `bash -n` nem
# por ShellCheck — esta plataforma não tem Bash. Executar e validar no WSL2 de
# Douglas (Docker Desktop) antes de confiar no resultado. Nenhum teste foi
# alegado como aprovado.
#
# RESTRIÇÕES ABSOLUTAS: nada na VPS; nada em banco de produção; nenhum contêiner
# existente é tocado; nenhum backup é apagado ou modificado; o script é SOMENTE
# LEITURA sobre o arquivo informado.
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail
umask 077

readonly SCRIPT_NAME="01-diagnostico-backup.sh"
# v2.1.2: a constante de versão estava defasada (v2.1.0) enquanto o cabeçalho já
# documentava v2.1.1 — o relatório do 01 imprimia a versão errada.
readonly SCRIPT_VERSION="v2.1.2"

usage() {
    printf 'Uso: %s CAMINHO_DO_BACKUP.sql.gz [--out DIRETORIO_DE_SAIDA] [--run-id ID]\n' "${SCRIPT_NAME}"
    printf '\nDiagnóstico SOMENTE LEITURA do .sql.gz (sem banco, sem restauração).\n'
    printf '  CAMINHO_DO_BACKUP.sql.gz   arquivo de backup (caminho relativo ou absoluto;\n'
    printf '                             ex.: ./sbjur_backup_2026-11-11_030001.sql.gz)\n'
    printf '  --out DIRETORIO            onde gravar o relatório (padrão: ao lado do .sql.gz)\n'
    printf '  --run-id ID                identificador exclusivo da execução (compõe o nome\n'
    printf '                             do relatório — evita colisão entre execuções)\n'
}

BACKUP_FILE=""
OUT_DIR=""
RUN_ID=""

while [ $# -gt 0 ]; do
    case "$1" in
        --out)    shift; OUT_DIR="${1:?--out requer um diretório}" ;;
        --run-id) shift; RUN_ID="${1:?--run-id requer um identificador}" ;;
        --help|-h) usage; exit 0 ;;
        -*)       printf 'Argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 64 ;;
        *)
            if [ -z "${BACKUP_FILE}" ]; then
                BACKUP_FILE="$1"
            else
                printf 'Argumento inesperado: %s\n' "$1" >&2; usage >&2; exit 64
            fi
            ;;
    esac
    shift
done

if [ -z "${BACKUP_FILE}" ]; then
    printf 'ERRO: informe o caminho do .sql.gz como primeiro argumento.\n' >&2
    usage >&2
    exit 64
fi
# run-id: quando informado, valida formato seguro para compor nomes de arquivo
if [ -n "${RUN_ID}" ]; then
    case "${RUN_ID}" in
        ''|*[!A-Za-z0-9_-]*) printf 'ERRO: run-id inválido (use [A-Za-z0-9_-]): %s\n' "${RUN_ID}" >&2; exit 64 ;;
    esac
fi

if [ ! -f "${BACKUP_FILE}" ]; then
    printf 'ERRO: arquivo não encontrado: %s\n' "${BACKUP_FILE}" >&2
    exit 66
fi

# Resolve caminho absoluto e diretório de saída
BACKUP_ABS="$(cd "$(dirname "${BACKUP_FILE}")" && pwd)/$(basename "${BACKUP_FILE}")"
if [ -z "${OUT_DIR}" ]; then
    OUT_DIR="$(dirname "${BACKUP_ABS}")"
fi
mkdir -p "${OUT_DIR}"

STAMP="$(date +%Y-%m-%d_%H%M%S)"
# v2.1.0: com --run-id, o relatório (e os temporários) levam o ID da execução no
# nome — o 05 lê o caminho EXPLÍCITO desta execução, nunca o "mais novo".
if [ -n "${RUN_ID}" ]; then
    ARTIFACT_TAG="run-${RUN_ID}"
else
    ARTIFACT_TAG="${STAMP}"
fi
REPORT="${OUT_DIR}/diagnostico-backup-${ARTIFACT_TAG}.txt"
COL_TMP="${OUT_DIR}/.colunas-dump-${ARTIFACT_TAG}.tmp"
GRANT_TMP="${OUT_DIR}/.grants-dump-${ARTIFACT_TAG}.tmp"
trap 'rm -f "${COL_TMP}" "${GRANT_TMP}"' EXIT

# ------------------------------------------------------------------------------
# Coleta — TODA leitura é sobre o arquivo local informado. Nada é enviado a
# nenhum host externo.
# ------------------------------------------------------------------------------

{
    printf '=================================================================\n'
    printf 'RELATÓRIO DE DIAGNÓSTICO DO BACKUP (somente leitura)\n'
    printf 'Script   : %s %s\n' "${SCRIPT_NAME}" "${SCRIPT_VERSION}"
    printf 'Gerado em: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
    printf 'Arquivo  : %s\n' "${BACKUP_ABS}"
    printf 'Tamanho  : %s bytes\n' "$(wc -c < "${BACKUP_ABS}")"
    printf 'MD5      : %s\n' "$(md5sum "${BACKUP_ABS}" | awk '{print $1}')"
    printf '=================================================================\n'
    printf '\n'

    # -- Integridade GZIP -------------------------------------------------------
    printf -- '--- Integridade GZIP ------------------------------------------------\n'
    if gzip -t "${BACKUP_ABS}" 2>/dev/null; then
        printf 'OK: o arquivo é um gzip válido.\n'
    else
        printf 'ATENÇÃO: gzip -t indicou problema no arquivo (verificar antes de seguir).\n'
    fi
    printf '\n'

    # -- Cabeçalho do pg_dump (versões) -----------------------------------------
    printf -- '--- Cabeçalho do pg_dump (versões de origem) ------------------------\n'
    zcat "${BACKUP_ABS}" | grep -E '^-- Dumped from database version' || true
    zcat "${BACKUP_ABS}" | grep -E '^-- Dumped by pg_dump version'   || true
    printf '\n'
    printf '>> A linha "Dumped from database version" confirma a versão REAL do\n'
    printf '>> PostgreSQL de ORIGEM. Compare com a versão do contêiner de teste\n'
    printf '>> (15.8.1.085 = PostgreSQL 15.8) antes de restaurar.\n'
    printf '\n'

    # -- Extensões exigidas -------------------------------------------------------
    printf -- '--- CREATE EXTENSION (extensões exigidas pelo dump) -----------------\n'
    zcat "${BACKUP_ABS}" | grep -E '^CREATE EXTENSION' || printf '(nenhuma)\n'
    printf '\n'
    printf '>> Observação conhecida: pg_net pode aparecer aqui e NÃO existir numa\n'
    printf '>> imagem supabase/postgres de restauração sem preparo (falha da\n'
    printf '>> Tentativa 1). O passo 02 prepara as extensões antes do restore.\n'
    printf '\n'

    # -- Papéis --------------------------------------------------------------------
    printf -- '--- Papéis (CREATE ROLE / ALTER ROLE) -------------------------------\n'
    # v2.1.1: a cláusula PASSWORD é redigida antes de imprimir — o dump pode
    # conter ALTER/CREATE ROLE ... PASSWORD '...' e isso NUNCA vai ao relatório.
    zcat "${BACKUP_ABS}" | grep -E '^(CREATE ROLE|ALTER ROLE)' | sort -u \
        | sed -E "s/(PASSWORD[[:space:]]+')([^']*)(')/\1[REDACTED]\3/Ig" \
        || printf '(nenhum)\n'
    printf '\n'
    printf '>> Papéis citados no dump (apenas nomes):\n'
    zcat "${BACKUP_ABS}" | grep -oE '^CREATE ROLE [^;]+' | awk '{print $3}' | sort -u || true
    printf '\n'

    # -- Donos mais frequentes ------------------------------------------------------
    printf -- '--- Donos mais frequentes (OWNER TO / ALTER ... OWNER) --------------\n'
    zcat "${BACKUP_ABS}" | grep -oE 'OWNER TO [A-Za-z_][A-Za-z0-9_]*' | sort | uniq -c | sort -rn || true
    printf '\n'
    printf '>> DONOS ÚNICOS (preencha SUPABASE_RESTORE_OWNERS no passo 02 com estes nomes,\n'
    printf '>> separados por espaço; supabase_admin e postgres já são criados):\n'
    zcat "${BACKUP_ABS}" | grep -oE 'OWNER TO [A-Za-z_][A-Za-z0-9_]*' | awk '{print $3}' | sort -u | tr '\n' ' ' || true
    printf '\n\n'

    # -- pgrst_drop_watch -------------------------------------------------------------
    printf -- '--- Event trigger pgrst_drop_watch ----------------------------------\n'
    if zcat "${BACKUP_ABS}" | grep -q 'pgrst_drop_watch'; then
        printf 'PRESENTE: o dump contém o event trigger pgrst_drop_watch (pertence a\n'
        printf 'supabase_admin — restaurar como postgres produz "must be owner of event\n'
        printf 'trigger pgrst_drop_watch", a falha da Tentativa 2).\n'
    else
        printf 'AUSENTE: o dump não menciona pgrst_drop_watch.\n'
    fi
    printf '\n'

    # -- Contagens aproximadas -------------------------------------------------------
    printf -- '--- Contagens aproximadas de DDL ------------------------------------\n'
    printf 'CREATE TABLE    : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE TABLE ' || true)"
    printf 'CREATE FUNCTION : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE (OR REPLACE )?FUNCTION ' || true)"
    printf 'CREATE POLICY   : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE POLICY ' || true)"
    printf 'CREATE INDEX    : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE (UNIQUE )?INDEX ' || true)"
    printf 'CREATE SEQUENCE : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE SEQUENCE ' || true)"
    printf 'CREATE TRIGGER  : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE TRIGGER ' || true)"
    printf 'CREATE VIEW     : %s\n' "$(zcat "${BACKUP_ABS}" | grep -cE '^CREATE (MATERIALIZED )?VIEW ' || true)"
    printf '\n'

    # -- Colunas por tabela (das seções CREATE TABLE) ---------------------------------
    # Duas saídas: resumo "schema.tabela | colunas" e seção MÁQUINA
    # --- COLUNAS-DUMP --- com "schema.tabela.coluna" (consumida pelo 05).
    printf -- '--- Colunas por tabela (CREATE TABLE) -------------------------------\n'
    zcat "${BACKUP_ABS}" | awk '
        /^CREATE TABLE /{ t=$3; gsub(/"/,"",t); sub(/;$/,"",t); intab=1; n[t]=0; next }
        intab && /^\);/{ intab=0; next }
        intab {
            line=$0; sub(/^[[:space:]]+/, "", line)
            if (line ~ /^(CONSTRAINT|PRIMARY|FOREIGN|UNIQUE|CHECK|EXCLUDE)/) next
            split(line, a, /[ \t]+/); col=a[1]; gsub(/"/, "", col)
            if (col != "") { n[t]++; printf "COL|%s.%s\n", t, col }
            next
        }
        END { for (k in n) printf "CNT|%s|%d\n", k, n[k] }
    ' > "${COL_TMP}" || true
    grep '^CNT|' "${COL_TMP}" | sort | sed 's/^CNT|//; s/|/ | /' || true
    printf 'TOTAL de tabelas com colunas extraídas : %s\n' "$(grep -c '^CNT|' "${COL_TMP}" || true)"
    printf 'TOTAL de colunas extraídas             : %s\n' "$(grep -c '^COL|' "${COL_TMP}" || true)"
    printf '\n--- COLUNAS-DUMP ---\n'
    grep '^COL|' "${COL_TMP}" | sed 's/^COL|//' | sort || true
    printf -- '--- FIM-COLUNAS-DUMP ---\n'
    printf '\n'

    # -- Permissões (GRANT ... ON TABLE) ----------------------------------------------
    # Seção MÁQUINA --- GRANTS-DUMP --- com "schema.tabela|papel" (consumida pelo 05).
    printf -- '--- Permissões (GRANT ... ON TABLE) ----------------------------------\n'
    zcat "${BACKUP_ABS}" | grep -E '^GRANT .* ON TABLE ' | awk '
    {
        match($0, / ON TABLE /)
        head = substr($0, 1, RSTART - 1)   # "GRANT SELECT, INSERT"
        rest = substr($0, RSTART + RLENGTH)
        sub(/^GRANT[[:space:]]+/, "", head)
        privs = head
        objs = rest; roles = ""
        if (match(rest, / TO /)) {
            objs = substr(rest, 1, RSTART - 1)
            roles = substr(rest, RSTART + RLENGTH)
            sub(/;.*/, "", roles)
        }
        sub(/;.*/, "", objs); gsub(/"/, "", objs)
        n = split(objs, ol, /[[:space:]]*,[[:space:]]*/)
        r = split(roles, rl, /[[:space:]]*,[[:space:]]*/)
        for (i = 1; i <= n; i++) for (j = 1; j <= r; j++) print ol[i] "|" rl[j] "|" privs
    }' | sort -u > "${GRANT_TMP}" || true
    printf 'Total de concessões (tabela × papel × privilégios): %s\n' "$(wc -l < "${GRANT_TMP}" | tr -d ' ')"
    printf 'Tabelas com GRANT no dump: %s\n' "$(cut -d'|' -f1 "${GRANT_TMP}" | sort -u | wc -l | tr -d ' ')"
    printf '\n--- GRANTS-DUMP ---\n'
    cut -d'|' -f1,2 "${GRANT_TMP}" | sort -u || true
    printf -- '--- FIM-GRANTS-DUMP ---\n'
    printf '\n'
    printf '>> As concessões completas (com privilégios) ficam neste relatório apenas\n'
    printf '>> como contagens; a seção máquina acima lista SOMENTE tabela e papel —\n'
    printf '>> nenhum dado de linha ou credencial é extraído.\n'
    printf '\n'

    # -- funções extraídas do dump ---------------------------------------------------
    # fix 10: seção máquina --- FUNCOES-DUMP --- (schema.função) confrontada com
    # o destino pelo 03.
    printf -- '--- FUNCOES-DUMP -----------------------------------------------------\n'
    zcat "${BACKUP_ABS}" | grep -oE '^CREATE (OR REPLACE )?FUNCTION [A-Za-z_"][^ (]+' \
        | sed -E 's/^CREATE (OR REPLACE )?FUNCTION //; s/"//g' | sort -u || true
    printf -- '--- FIM-FUNCOES-DUMP ---\n'
    printf '\n'

    # -- RLS: políticas extraídas do dump --------------------------------------------
    # fix 10: seção máquina --- RLS-DUMP --- (schema.tabela | política | comando)
    # confrontada com o destino pelo 03.
    printf -- '--- RLS-DUMP ---------------------------------------------------------\n'
    # v2.1.2: o awk anterior usava "print t", mas t nunca era impresso com o nome
    # do campo ON quando o dump usa aspas no nome da política — o resultado era
    # vazio; além disso $(i) confunde campo com comando. Reescrito para extrair
    # nome/tabela/comando de forma direta (mesmo formato esperado pelo 03).
    zcat "${BACKUP_ABS}" | grep -E '^CREATE POLICY ' | awk '
        {
            name = $3
            t = ""
            cmd = ""
            for (i = 4; i <= NF; i++) {
                if ($i == "ON" && i < NF) { t = $(i+1); continue }
                if ($i == "FOR" && i < NF) { cmd = $(i+1); continue }
            }
            gsub(/"/, "", name); gsub(/"/, "", t)
            if (t != "") print t " | " name " | " (cmd == "" ? "-" : cmd)
        }
    ' | sort -u || true
    printf -- '--- FIM-RLS-DUMP ---\n'
    printf '\n'

    # -- sequências extraídas do dump ---------------------------------------------------
    # fix 10: seção máquina --- SEQUENCIAS-DUMP --- (schema.sequência) confrontada
    # com o destino pelo 03.
    printf -- '--- SEQUENCIAS-DUMP --------------------------------------------------\n'
    zcat "${BACKUP_ABS}" | grep -oE '^CREATE SEQUENCE [A-Za-z_"][^ ;]+' \
        | sed -E 's/^CREATE SEQUENCE //; s/"//g' | sort -u || true
    printf -- '--- FIM-SEQUENCIAS-DUMP ---\n'
    printf '\n'

    # -- COPY (tabelas com dados) -------------------------------------------------------
    printf -- '--- COPY (tabelas com dados) ----------------------------------------\n'
    zcat "${BACKUP_ABS}" | grep -oE '^COPY [A-Za-z_"][^ ]+' | sed 's/^COPY //' | sort | uniq -c | sort -rn || true
    printf '\n'
    printf '>> Fim do relatório. Cole este arquivo de volta no chat.\n'
} > "${REPORT}" 2> >(tee "${REPORT}.stderr" >&2)

printf '\nRelatório gravado em: %s\n' "${REPORT}"
printf 'Se houve avisos, veja também: %s.stderr\n' "${REPORT}"
printf 'COPIE O CONTEÚDO DESTE ARQUIVO E COLE DE VOLTA NO CHAT.\n'
