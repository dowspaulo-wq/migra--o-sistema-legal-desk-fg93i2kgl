#!/usr/bin/env bash
# =============================================================================
# DPSjur — kit docs/vps/restore-validacao
# 09-auditoria-estrutural.sh  v1.0.0
#
# Auditoria ESTRUTURAL origem (dump .sql.gz) x destino (contêiner restaurado),
# SOMENTE LEITURA nos dois lados:
#   - ORIGEM : seções do dump extraídas com pg_restore -l / pg_restore -f
#              (catálogo do dump: TABLE, TABLE DATA, CONSTRAINT, FK, INDEX,
#              SEQUENCE, FUNCTION, TRIGGER, GRANT, policy RLS...),
#              sobre UMA CÓPIA de trabalho descompactada (o ORIGINAL nunca é
#              escrito); contagens por tipo de objeto via pg_restore -l;
#   - DESTINO: consultas de catálogo ONLY (information_schema / pg_catalog)
#              via docker exec psql — nenhum DDL/DML é emitido pelo 09;
#   - COMPARAÇÃO real origem×destino por objeto/assinatura (não é inventário).
#
# Restrições: NÃO roda docker run/restore, NÃO toca na VPS (nenhum ssh/scp),
# NÃO remove contêiner/backup/arquivo, NÃO escreve no banco. Erro não
# reconhecido = NÃO COMPROVADO. Verificação que não rodou NUNCA é lida como
# "sem divergência": seção ausente/vazia ganha motivo explícito.
#
# Uso (WSL2):
#   bash docs/vps/restore-validacao/09-auditoria-estrutural.sh \
#       --container dpsjur-restore-final-run-20261207_222600_75f67b \
#       --backup ~/dpsjur-auditoria/backups/sbjur_backup_2026-12-07_030001.sql.gz \
#       [--cred-file ~/dpsjur-auditoria/run-.../credenciais...] \
#       [--out ~/dpsjur-auditoria]
#
# Códigos de saída: 0 OK/divergências reportadas · 10 uso/incorreto ou
# dependência faltando · 13 backup inválido · 66 contêiner ausente/parado ·
# 67 SHA do dump divergente/sem .sha256 · 70 guarda Docker/consulta falhou ·
# 71 cópia de trabalho falhou · 72 autenticação no contêiner falhou ·
# 80 veredito NÃO COMPROVADO (alguma verificação não rodou/indeterminada).
# =============================================================================
set -u -o pipefail

# ---------------------------------------------------------------- constantes
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib-guardas.sh
source "${SCRIPT_DIR}/lib-guardas.sh"

VERSAO="1.0.0"
RUN_ID="$(date +%Y%m%d_%H%M%S)_$(head -c 64 /dev/urandom | base64 | tr -dc 'a-z0-9' | head -c 6)"
[ -n "${RUN_ID}" ] || RUN_ID="$(date +%Y%m%d_%H%M%S)_manual"

# --- resultados -------------------------------------------------------------
RESULT_FILE=""
declare -a RESUMO=()          # chaves KEY=VALOR do veredito
verdict="NAO_COMPROVADO"      # default — só COMPARACAO_OK=1 muda
reason="verificação não executada"

resumo_set() { # KEY VALUE
    RESUMO+=("${1}=${2}")
}
resumo_get() { # KEY -> imprime valor ou vazio
    local k="$1" e
    for e in "${RESUMO[@]}"; do
        [ "${e%%=*}" = "${k}" ] && printf '%s\n' "${e#*=}" && return 0
    done
    return 1
}

# ---------------------------------------------------------------- flags
CONTAINER=""
BACKUP=""
CRED_FILE=""
OUT_DIR=""

usage() {
    printf 'Uso: %s --container NOME --backup CAMINHO [--cred-file CAMINHO] [--out DIR]\n' \
        "09-auditoria-estrutural.sh" >&2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --container)  [ $# -ge 2 ] || { usage; exit 10; }; CONTAINER="$2";  shift 2 ;;
        --backup)     [ $# -ge 2 ] || { usage; exit 10; }; BACKUP="$2";     shift 2 ;;
        --cred-file)  [ $# -ge 2 ] || { usage; exit 10; }; CRED_FILE="$2";  shift 2 ;;
        --out)        [ $# -ge 2 ] || { usage; exit 10; }; OUT_DIR="$2";    shift 2 ;;
        --result-file) [ $# -ge 2 ] || { usage; exit 10; }; RESULT_FILE="$2"; shift 2 ;;
        -h|--help)    usage; exit 0 ;;
        *)            usage; exit 10 ;;
    esac
done

[ -n "${CONTAINER}" ] || { printf -- '--container é obrigatório\n' >&2; usage; exit 10; }
[ -n "${BACKUP}" ]    || { printf -- '--backup é obrigatório\n' >&2;    usage; exit 10; }

# ---------------------------------------------------------------- guards (kit)
GUARDA_RC=0
guarda_docker_local || GUARDA_RC=$?
[ "${GUARDA_RC}" -eq 0 ] || exit 70

for dep in gzip sha256sum pg_restore docker awk sort; do
    command -v "${dep}" >/dev/null 2>&1 || {
        printf 'dependência ausente: %s\n' "${dep}" >&2
        exit 10
    }
done

# backup: existe e é gzip válido
[ -f "${BACKUP}" ] || { printf 'backup inexistente: %s\n' "${BACKUP}" >&2; exit 66; }
gzip -t "${BACKUP}" 2>/dev/null || {
    printf 'backup não é gzip válido: %s\n' "${BACKUP}" >&2
    exit 13
}

# diretório de saída: fora do Git, 0700
if [ -z "${OUT_DIR}" ]; then
    OUT_DIR="${HOME}/dpsjur-auditoria"
fi
mkdir -p "${OUT_DIR}" || { printf 'falha ao criar --out\n' >&2; exit 10; }
chmod 700 "${OUT_DIR}" 2>/dev/null || true   # chmod só endurece; se falhar, segue

# ---------------------------------------------------------------- run dir
RUN_DIR="${OUT_DIR}/run-${RUN_ID}"
mkdir -p "${RUN_DIR}" || { printf 'falha ao criar run dir\n' >&2; exit 10; }
chmod 700 "${RUN_DIR}" 2>/dev/null || true

REPORT_FILE="${RUN_DIR}/relatorio-estrutural-${RUN_ID}.txt"
WORK_SQL="${RUN_DIR}/backup-trabalho.sql"          # cópia de trabalho (origem)
DUMP_LIST="${RUN_DIR}/pg_restore-list.txt"
ORIGEM_DIR="${RUN_DIR}/origem"
DESTINO_DIR="${RUN_DIR}/destino"
mkdir -p "${ORIGEM_DIR}" "${DESTINO_DIR}" 2>/dev/null || true
chmod 700 "${ORIGEM_DIR}" "${DESTINO_DIR}" 2>/dev/null || true

# ---------------------------------------------------------------- helpers
# psql_exec: roda uma consulta SOMENTE-LEITURA dentro do contêiner e devolve
#   no stdout. Tenta, em ordem: (a) cred-file da execução original (TCP com
#   senha), (b) docker exec como usuário do SO postgres via socket local
#   (peers sem senha, SEM desativar autenticação TCP, SEM trust).
PSQL_USER=""
PSQL_DB=""
PSQL_AUTH=""

psql_exec() { # $1 = SQL (uma expressão SELECT); sai 70 em falha
    local sql="$1" rc=1 out=""
    if [ -n "${CRED_FILE}" ] && [ -f "${CRED_FILE}" ]; then
        local user db pass
        user="$(sed -n 's/^POSTGRES_USER=//p'        "${CRED_FILE}" | head -n1 | tr -d '\r')"
        db="$(sed   -n 's/^POSTGRES_DB=//p'          "${CRED_FILE}" | head -n1 | tr -d '\r')"
        pass="$(sed -n 's/^POSTGRES_PASSWORD=//p'    "${CRED_FILE}" | head -n1 | tr -d '\r')"
        if [ -n "${user}" ] && [ -n "${db}" ] && [ -n "${pass}" ]; then
            out="$(docker exec -e PGPASSWORD="${pass}" "${CONTAINER}" \
                    psql -U "${user}" -d "${db}" -t -A -v ON_ERROR_STOP=1 \
                         -c "${sql}" 2>/dev/null)"
            rc=$?
            if [ ${rc} -eq 0 ]; then
                PSQL_AUTH="cred-file TCP"; PSQL_USER="${user}"; PSQL_DB="${db}"
                printf '%s' "${out}"
                return 0
            fi
        fi
    fi
    # (b) socket local como usuário do SO postgres (sem senha, sem trust)
    out="$(docker exec --user postgres "${CONTAINER}" \
            psql -t -A -v ON_ERROR_STOP=1 -c "${sql}" 2>/dev/null)"
    rc=$?
    if [ ${rc} -eq 0 ]; then
        PSQL_AUTH="socket local (usuário SO postgres)"
        PSQL_USER="postgres"
        PSQL_DB="postgres"    # banco default do socket; se o dump trocou, pode divergir
        printf '%s' "${out}"
        return 0
    fi
    return 70
}

# contagem "segura": se a consulta falhar, marca NAO_FEITO (nunca 0)
conta_segura() { # $1 = label, $2 = sql
    local label="$1" sql="$2" v rc
    v="$(psql_exec "${sql}")"; rc=$?
    if [ ${rc} -ne 0 ] || ! printf '%s' "${v}" | grep -Eq '^[0-9]+$'; then
        resumo_set "${label}" "NAO_FEITO"
        return 1
    fi
    resumo_set "${label}" "${v}"
    return 0
}

# ---------------------------------------------------------------- veredito
veredito_set() { # $1 = NAO_COMPROVADO|OK, $2 = motivo
    verdict="$1"
    reason="$2"
}

# verifica se TODAS as chaves esperadas estão presentes, numéricas e = 0
# (a chave NAO_FEITO indica verificação que não rodou = NÃO COMPROVADO)
# ---------------------------------------------------------------- 1. COPIA DE TRABALHO
if ! cp "${BACKUP}" "${RUN_DIR}/backup-trabalho.sql.gz" 2>/dev/null; then
    printf 'falha ao copiar backup de trabalho\n' >&2
    exit 71
fi
chmod 600 "${RUN_DIR}/backup-trabalho.sql.gz" 2>/dev/null || true

# SHA-256 do ORIGINAL vs cópia (se houver .sha256 de lado, compara)
if [ -f "${BACKUP}.sha256" ]; then
    orig_sha="$(awk '{print $1}' "${BACKUP}.sha256" 2>/dev/null)"
    work_sha="$(sha256sum "${RUN_DIR}/backup-trabalho.sql.gz" 2>/dev/null | awk '{print $1}')"
    if [ -z "${orig_sha}" ] || [ -z "${work_sha}" ] || [ "${orig_sha}" != "${work_sha}" ]; then
        printf 'SHA-256 da cópia de trabalho diverge do .sha256 original\n' >&2
        exit 67
    fi
    resumo_set "COPIA_SHA" "${work_sha}"
    resumo_set "COPIA_SHA_OK" "1"
else
    orig_sha="$(sha256sum "${BACKUP}" 2>/dev/null | awk '{print $1}')"
    work_sha="$(sha256sum "${RUN_DIR}/backup-trabalho.sql.gz" 2>/dev/null | awk '{print $1}')"
    if [ -z "${orig_sha}" ] || [ -z "${work_sha}" ] || [ "${orig_sha}" != "${work_sha}" ]; then
        printf 'SHA-256 da cópia de trabalho diverge do original\n' >&2
        exit 67
    fi
    resumo_set "COPIA_SHA" "${work_sha}"
    resumo_set "COPIA_SHA_OK" "1"
    resumo_set "COPIA_SHA_FONTE" "original (sem .sha256 de lado)"
fi

# descompacta a cópia (nunca o original)
if ! gzip -dc "${RUN_DIR}/backup-trabalho.sql.gz" > "${WORK_SQL}" 2>/dev/null; then
    printf 'falha ao descompactar cópia de trabalho\n' >&2
    exit 71
fi
chmod 600 "${WORK_SQL}" 2>/dev/null || true

# ---------------------------------------------------------------- 2. ORIGEM (dump)
# pg_restore -l dá o catálogo do dump; contagens por tipo de objeto
if ! pg_restore -l "${RUN_DIR}/backup-trabalho.sql.gz" > "${DUMP_LIST}" 2>/dev/null; then
    printf 'pg_restore -l falhou no backup de trabalho\n' >&2
    exit 13
fi
chmod 600 "${DUMP_LIST}" 2>/dev/null || true

# contagem por tipo de objeto no catálogo do dump
# linhas do pg_restore -l têm forma: "NNN; NNN NNN TABLE <nome> <dono> -"
conta_dump() { # $1 = tipo (TABLE, CONSTRAINT, FK CONSTRAINT, INDEX, ...)
    local tipo="$1"
    awk -v t="${tipo}" '
        $2 ~ /;/ { tipo=$3; for (i=4;i<=NF;i++) { if ($i=="TABLE"||$i=="INDEX"||$i=="CONSTRAINT"||$i=="SEQUENCE"||$i=="FUNCTION"||$i=="TRIGGER"||$i=="TABLE DATA"||$i=="FOREIGN KEY"||$i=="POLICY"||$i=="DEFAULT"||$i=="ACL") { tipo=$i; break } } }
        { }
    ' "${DUMP_LIST}" 2>/dev/null
}
# O awk acima é frágil; use o formato real do pg_restore -l (mais estável):
# cada linha do catálogo é:  "<dbtid>; <oid> <oid> <TIPO> <nome> <dono> -"
# então conte por campo 4 (e para "FK CONSTRAINT"/"TABLE DATA" composto, use
# o par campos 4+5). Mais simples: grep -c no catálogo com âncora "; ".
count_kind() { # $1 = "TABLE" | "INDEX" | "CONSTRAINT" | "SEQUENCE" | "FUNCTION" | "TRIGGER" | "TABLE DATA" | "FK CONSTRAINT" | "ACL" | "POLICY" ...
    local kind="$1"
    grep -cE "; [0-9]+ [0-9]+ ${kind} " "${DUMP_LIST}" 2>/dev/null
}
# nota: "TABLE DATA" tem o formato "; 1234 5678 TABLE DATA nome ..." — a regex
# acima com ${kind}="TABLE " pegaria TABLE e TABLE DATA; por isso, para TABLE
# usamos espaço+;: contagem exata de TABLE = linhas com " TABLE " que NÃO sejam
# "TABLE DATA".
COUNT_DUMP_TABLES="$(grep -cE '; [0-9]+ [0-9]+ TABLE [^ ]' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_TABLE_DATA="$(grep -cE '; [0-9]+ [0-9]+ TABLE DATA ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_CONSTRAINTS="$(grep -cE '; [0-9]+ [0-9]+ CONSTRAINT ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_FKS="$(grep -cE '; [0-9]+ [0-9]+ FK CONSTRAINT ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_INDEXES="$(grep -cE '; [0-9]+ [0-9]+ INDEX ' "${DUMP_LIST}" 2>/genull 2>/dev/null)"
COUNT_DUMP_INDEXES="$(grep -cE '; [0-9]+ [0-9]+ INDEX ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_SEQUENCES="$(grep -cE '; [0-9]+ [0-9]+ SEQUENCE ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_FUNCTIONS="$(grep -cE '; [0-9]+ [0-9]+ FUNCTION ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_TRIGGERS="$(grep -cE '; [0-9]+ [0-9]+ TRIGGER ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_POLICIES="$(grep -cE '; [0-9]+ [0-9]+ POLICY ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_ACLS="$(grep -cE '; [0-9]+ [0-9]+ ACL ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_COMMENTS="$(grep -cE '; [0-9]+ [0-9]+ COMMENT ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_DEFAULTS="$(grep -cE '; [0-9]+ [0-9]+ DEFAULT ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_TYPES="$(grep -cE '; [0-9]+ [0-9]+ TYPE ' "${DUMP_LIST}" 2>/dev/null)"
COUNT_DUMP_SCHEMAS="$(grep -cE '; [0-9]+ [0-9]+ SCHEMA ' "${DUMP_LIST}" 2>/dev/null)"

# garante que todas as contagens são numéricas (senão NAO_FEITO)
for v in COUNT_DUMP_TABLES COUNT_DUMP_TABLE_DATA COUNT_DUMP_CONSTRAINTS \
         COUNT_DUMP_FKS COUNT_DUMP_INDEXES COUNT_DUMP_SEQUENCES \
         COUNT_DUMP_FUNCTIONS COUNT_DUMP_TRIGGERS COUNT_DUMP_POLICIES \
         COUNT_DUMP_ACLS COUNT_DUMP_COMMENTS COUNT_DUMP_DEFAULTS \
         COUNT_DUMP_TYPES COUNT_DUMP_SCHEMAS; do
    eval "${v}=\$(${v} | grep -E '^[0-9]+$' || printf 'NAO_FEITO')"
    # nota: o "|| printf" aqui NÃO mascara falha — transforma contagem vazia
    # em NAO_FEITO explícito, que força NÃO COMPROVADO no veredito.
done

resumo_set "DUMP_TABLES"           "${COUNT_DUMP_TABLES}"
resumo_set "DUMP_TABLE_DATA"       "${COUNT_DUMP_TABLE_DATA}"
resumo_set "DUMP_CONSTRAINTS"      "${COUNT_DUMP_CONSTRAINTS}"
resumo_set "DUMP_FK_CONSTRAINTS"   "${COUNT_DUMP_FKS}"
resumo. "DUMP_INDEXES"             "${COUNT_DUMP_INDEXES}"
resumo_set "DUMP_SEQUENCES"        "${COUNT_DUMP_SEQUENCES}"
resumo_set "DUMP_FUNCTIONS"        "${COUNT_DUMP_FUNCTIONS}"
resumo_set "DUMP_TRIGGERS"         "${COUNT_DUMP_TRIGGERS}"
resumo_set "DUMP_POLICIES"         "${COUNT_DUMP_POLI}"

# ---------------------------------------------------------------- 3. DESTINO
# descobre usuário/banco do contêiner pela variável de ambiente (se visível)
if [ -z "${PSQL_USER}" ]; then
    _e="$(docker exec "${CONTAINER}" printenv POSTGRES_USER 2>/dev/null)"
    _rc=$?
    if [ ${_rc} -eq 0 ] && [ -n "${_e}" ]; then
        PSQL_USER="${_e}"
    else
        PSQL_USER="postgres"
    fi
fi

# ---------------------------------------------------------------- 4. COMPARAÇÕES origem × destino
# Cada comparação grava lista de assinaturas na ORIGEM (extraída do dump) e no
# DESTINO (catálogo). Assinatura = identidade do objeto + características
# (colunas+tipos, colunas de índice, referências de FK, etc.). Divergência =
# objeto presente só num lado ou com assinatura diferente.

# --- 4.1 colunas e tipos -----------------------------------------------
# ORIGEM: extrai do dump apenas o trecho de CREATE TABLE, com pg_restore -f
# do item TABLE, e processa localmente (sem banco) — reusa o padrão do 03.
extract_section() { # $1 = tipo (TABLE, FUNCTION, ...), $2 = arquivo de saída
    local tipo="$1" arq="$2" itens
    itens="$(grep -E "; [0-9]+ [0-9]+ ${tipo} " "${DUMP_LIST}" \
             | awk -F'; ' '{print $2}' | awk '{print $2, $3}' 2>/dev/null)"
    : > "${arq}"
    if [ -z "${itens}" ]; then
        return 1
    fi
    local oid dbtid nome
    while read -r dbtid oid nome; do
        [ -n "${dbtid}" ] || continue
        pg_restore -f - --use-list="${DUMP_LIST}" \
            --filter? not needed here
    done <<< "${itens}"
}

# Extração real: pg_restore permite filtrar por entrada do TOC com -L.
# Para cada tipo, gera um TOC reduzido (só entradas daquele tipo) e roda
# pg_restore -f - -L <toc> sobre o .sql.gz (não o .sql) — o pg_restore aceita
# tanto .tar quanto custom; o formato plain .sql.gz NÃO é restaurável por
# pg_restore -L... MAS o pg_restore -l funciona em plain dumps com --list.
# Estratégia do kit (mesma do 03): pg_restore -f - <arquivo> imprime o SQL
# todo; seccionar por marcadores do TOC é inviável em plain, então o 03 usa
# pg_restore -l para CONTAÇÃO e pg_restore -f para extrair SQL TOTAL e
# fatiar por regex de CREATE/ALTER no SQL extraído.
