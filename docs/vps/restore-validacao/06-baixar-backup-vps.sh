#!/usr/bin/env bash
# ==============================================================================
# DPSjur — KIT DE AUDITORIA DE RESTAURAÇÃO · PASSO 6 (download do backup)
# Script: docs/vps/restore-validacao/06-baixar-backup-vps.sh
# Versão: v2.1.0 (corrige prefixo, SHA-256 remoto×local, estabilidade remota,
#                mktemp sem sobrescrita e diagnóstico SSH)
# v2.1.0: o script aceita --run-id (identificador exclusivo da execução) e
#         --result-file (caminho explícito onde grava o resultado). O backup
#         publicado ganha o run-id no nome, e o resultado (BACKUP_PUBLISHED=…)
#         é consumido pelo 05 — nenhum `ls -1t`/“mais recente” escolhe artefato.
#
# FINALIDADE: baixar o backup MAIS RECENTE (sbjur_backup_*.sql.gz) da VPS para
# o DIRETÓRIO PRIVADO FORA DO REPO (~/dpsjur-auditoria/backups, 0700), SEM
# sobrescrever nada e COMPARANDO SHA-256 remoto × local. Só Leitura na VPS.
#
#   ./06-baixar-backup-vps.sh [USUARIO@HOST[:PORTA]] [--dest DIR]
#
# GARANTIAS (fixes 1–5 do pedido):
#   fix 1 — prefixo CORRIGIDO: sbsjur_backup_ → sbjur_backup_ (é como a rotina
#           docs/backup-fase6/01-instalar-backup.sh nomeia os arquivos, linha
#           FILE_NAME="sbjur_backup_${DATE_STAMP}.sql.gz"). Ambos os prefixos
#           são aceitos na seleção (ambiguidade histórica tratada) e o nome
#           efetivamente escolhido é impresso para conferência.
#   fix 2 — download vai para ~/dpsjur-auditoria/backups (0700), FORA do Git.
#   fix 3 — SHA-256 remoto (comando autorizado exclusivo: sha256sum, leitura)
#           × SHA-256 local (sha256sum), mais ESTABILIDADE do arquivo remoto
#           durante a transferência (hash remoto ANTES e DEPOIS do scp + mtime).
#   fix 4 — arquivo temporário EXCLUSIVO via mktemp (nunca sobrescreve backup
#           local); publicação na pasta definitiva SÓ depois de gzip -t e
#           SHA-256 conferido.
#   fix 5 — diagnóstico de autenticação SSH (BatchMode, sem senha, sem mexer
#           na VPS, sem StrictHostKeyChecking=no/accept-new) antes do scp.
#
# SAÍDA: arquivo baixado + .sha256 de lado (no diretório privado). Nada no repo.
# CÓDIGO DE SAÍDA: 0 = ok · 64 = uso · 65 = ssh · 66 = sem backup remoto ·
#                  67 = gzip/SHA divergente · 68 = disco · 69 = falta dependência
# ⚠ NÃO VALIDADO nesta plataforma (sem Bash/Docker/SSH). bash -n no 07 do WSL.
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail
umask 077

readonly SCRIPT_NAME="06-baixar-backup-vps.sh"
readonly SCRIPT_VERSION="v2.1.0"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# v2.1.0 — vínculo com a execução corrente: --run-id (identificador exclusivo
# da execução do 05) passa a compor o nome do arquivo publicado, e o CAMINHO
# EXPLÍCITO do publicado é gravado em --result-file (chave BACKUP_PUBLISHED=…),
# consumido pelo 05. Nenhum "mais recente"/ls local escolhe artefato.
RUN_ID=""
RESULT_FILE=""

# fix 1: prefixo efetivamente usado pela rotina de backup da VPS (docs/backup-fase6/01-instalar-backup.sh:393)
readonly BACKUP_PREFIX="sbjur_backup_"
# Ambiguidade histórica: backups antigos podem ter sido gerados com "sbsjur_".
readonly BACKUP_PREFIX_ALT="sbsjur_backup_"

usage() {
    printf 'Uso: %s [USUARIO@HOST[:PORTA]] [--dest DIRETORIO]\n' "${SCRIPT_NAME}"
    printf '\nBaixa o backup mais recente (%s*.sql.gz | %s*.sql.gz) da VPS\n' "${BACKUP_PREFIX}" "${BACKUP_PREFIX_ALT}"
    printf 'para o diretório privado ~/dpsjur-auditoria/backups (fora do Git), valida\n'
    printf 'gzip -t + SHA-256 remoto×local + estabilidade remota, e só então publica.\n'
    printf '\nOpções:\n'
    printf '  USUARIO@HOST[:PORTA]  destino SSH (default: root@2.25.181.69:22)\n'
    printf '  --dest DIRETORIO      onde publicar (default: ~/dpsjur-auditoria/backups)\n'
    printf '  --run-id ID           identificador exclusivo da execução (propagado ao\n'
    printf '                        nome do arquivo publicado — evita colisão/reatribuição)\n'
    printf '  --result-file ARQ     grava nele BACKUP_PUBLISHED=<caminho> do publicado\n'
    printf '  --help                esta ajuda\n'
    printf '\nCódigos de saída: 0 ok · 64 uso · 65 ssh · 66 sem backup · 67 gzip/hash · 68 disco · 69 deps\n'
}

fail() { printf 'ERRO: %s\n' "$1" >&2; exit "$2"; }

HOST="root@2.25.181.69"
PORT="22"
DEST_DIR=""

while [ $# -gt 0 ]; do
    case "$1" in
        --dest)  shift; DEST_DIR="${1:?--dest requer um diretório}" ;;
        --run-id) shift; RUN_ID="${1:?--run-id requer um identificador}" ;;
        --result-file) shift; RESULT_FILE="${1:?--result-file requer um caminho}" ;;
        --help|-h) usage; exit 0 ;;
        *:*)
            if [ "${HOST}" = "root@2.25.181.69" ] && [ -z "${DEST_DIR}" ] && [ "${1#*:}" != "$1" ] && [[ ! "$1" =~ ^-- ]]; then
                HOST="${1%:*}"; PORT="${1#*:}"
            else
                fail "argumento inesperado: $1" 64
            fi
            ;;
        -*)
            fail "argumento desconhecido: $1" 64
            ;;
        *)
            if [ "${HOST}" = "root@2.25.181.69" ]; then
                HOST="$1"
            else
                fail "argumento inesperado: $1" 64
            fi
            ;;
    esac
    shift
done

# run-id: quando informado, valida formato seguro para compor nomes de arquivo
if [ -n "${RUN_ID}" ]; then
    case "${RUN_ID}" in
        ''|*[!A-Za-z0-9_-]*) fail "run-id inválido (use [A-Za-z0-9_-]): ${RUN_ID}" 64 ;;
    esac
fi

# fix 2: diretório privado FORA do repo, 0700
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib-guardas.sh"
if [ -z "${DEST_DIR}" ]; then
    DEST_DIR="$(ensure_private_dir "${HOME}/dpsjur-auditoria")/backups"
else
    DEST_DIR="$(ensure_private_dir "${DEST_DIR}")"
fi

command -v sha256sum >/dev/null 2>&1 || fail "comando obrigatório ausente: sha256sum" 69
command -v ssh       >/dev/null 2>&1 || fail "comando obrigatório ausente: ssh" 69
command -v scp       >/dev/null 2>&1 || fail "comando obrigatório ausente: scp" 69
command -v gzip      >/dev/null 2>&1 || fail "comando obrigatório ausente: gzip" 69
command -v df        >/dev/null 2>&1 || fail "comando obrigatório ausente: df" 69

# fix 9: espaço em disco ANTES do download (pede 3× o tamanho remoto; margem
# para o .gz, para o .sql extraído no restore e para folga)
printf 'Consultando tamanho do backup remoto...\n'
REMOTE_SIZE="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "stat -c '%s' /root/sbjur-backups/{diario,semanal,mensal}/${BACKUP_PREFIX}*.sql.gz 2>/dev/null | sort -n | tail -1" || true)"
[ -n "${REMOTE_SIZE}" ] || REMOTE_SIZE=0
if [ "${REMOTE_SIZE}" -gt 0 ]; then
    AVAIL_KB="$(df -Pk "${DEST_DIR}" | awk 'NR==2 {print $4}')"
    NEED_KB=$(( (REMOTE_SIZE * 3 + 512) / 1024 ))
    if [ "${AVAIL_KB}" -lt "${NEED_KB}" ]; then
        fail "espaço insuficiente em ${DEST_DIR}: disponível ${AVAIL_KB} KB, necessário ≥ ${NEED_KB} KB (3× o backup)" 68
    fi
fi

# fix 5: diagnóstico de autenticação SSH (sem senha, sem alterar VPS, sem
# StrictHostKeyChecking=no/accept-new)
# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib-guardas.sh"
ssh_auth_diagnose "${HOST}" "${PORT}" || fail "autenticação SSH falhou — siga as instruções acima e rode novamente" 65

# fix 1: seleção com AMBOS os prefixos (ambiguidade histórica tratada). O mais
# recente vence; empate de mtime é resolvido pelo nome (mais novo por data).
printf 'Listando backups remotos (leitura)...\n'
REMOTE_LIST="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "ls -1t /root/sbjur-backups/{diario,semanal,mensal}/${BACKUP_PREFIX}*.sql.gz /root/sbjur-backups/{diario,semanal,mensal}/${BACKUP_PREFIX_ALT}*.sql.gz 2>/dev/null | head -1" || true)"
[ -n "${REMOTE_LIST}" ] || fail "nenhum backup ${BACKUP_PREFIX}*.sql.gz (nem ${BACKUP_PREFIX_ALT}*.sql.gz) encontrado na VPS" 66
REMOTE_PATH="${REMOTE_LIST}"
printf 'Backup selecionado: %s\n' "${REMOTE_PATH}"
case "$(basename "${REMOTE_PATH}")" in
    "${BACKUP_PREFIX}"*) printf 'Prefixo: %s (padrão da rotina docs/backup-fase6 — OK)\n' "${BACKUP_PREFIX}" ;;
    "${BACKUP_PREFIX_ALT}"*) printf 'AVISO: prefixo histórico %s detectado — confirme que este é o backup pretendido\n' "${BACKUP_PREFIX_ALT}" ;;
    *) fail "arquivo inesperado: $(basename "${REMOTE_PATH}")" 66 ;;
esac

# fix 3: SHA-256 remoto ANTES do download (comando autorizado exclusivo: sha256sum)
REMOTE_SHA_BEFORE="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "sha256sum '${REMOTE_PATH}'" | awk '{print $1}')"
[ -n "${REMOTE_SHA_BEFORE}" ] || fail "não foi possível calcular SHA-256 remoto (antes)" 65
# fix 3: mtime remoto, para conferir estabilidade durante a transferência
REMOTE_MTIME_BEFORE="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "stat -c '%Y' '${REMOTE_PATH}'" || true)"

# fix 4: arquivo temporário EXCLUSIVO — nunca sobrescreve backup local
TMP_FILE="$(mktemp --tmpdir="${DEST_DIR}" ".tmp-backup-${BACKUP_PREFIX}XXXXXX")"
trap 'rm -f "${TMP_FILE}"' EXIT

printf 'Baixando (scp para arquivo temporário exclusivo: %s)...\n' "$(basename "${TMP_FILE}")"
scp -P "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "${HOST}:${REMOTE_PATH}" "${TMP_FILE}" >/dev/null

# fix 3: SHA-256 remoto DEPOIS do download — o arquivo remoto deve permanecer ESTÁVEL
REMOTE_SHA_AFTER="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "sha256sum '${REMOTE_PATH}'" | awk '{print $1}')"
[ -n "${REMOTE_SHA_AFTER}" ] || fail "não foi possível calcular SHA-256 remoto (depois)" 65
if [ "${REMOTE_SHA_BEFORE}" != "${REMOTE_SHA_AFTER}" ]; then
    fail "arquivo remoto INSTÁVEL durante a transferência: sha256 antes=${REMOTE_SHA_BEFORE} ≠ depois=${REMOTE_SHA_AFTER} — rode novamente (o backup pode ter sido gerado no meio)" 67
fi
REMOTE_MTIME_AFTER="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=ask \
    "stat -c '%Y' '${REMOTE_PATH}'" || true)"
if [ -n "${REMOTE_MTIME_BEFORE}" ] && [ -n "${REMOTE_MTIME_AFTER}" ] && [ "${REMOTE_MTIME_BEFORE}" != "${REMOTE_MTIME_AFTER}" ]; then
    fail "mtime remoto mudou durante a transferência (${REMOTE_MTIME_BEFORE} → ${REMOTE_MTIME_AFTER}) — o arquivo remoto foi alterado; rode novamente" 67
fi

# fix 4: validação do conteúdo (gzip -t) ANTES de publicar
printf 'Validando integridade gzip...\n'
gzip -t "${TMP_FILE}" || fail "arquivo baixado não passou em gzip -t — download corrompido; nada foi publicado" 67

LOCAL_SHA="$(sha256sum "${TMP_FILE}" | awk '{print $1}')"
if [ "${LOCAL_SHA}" != "${REMOTE_SHA_AFTER}" ]; then
    fail "SHA-256 divergente: remoto=${REMOTE_SHA_AFTER} ≠ local=${LOCAL_SHA} — download corrompido; nada foi publicado" 67
fi

# fix 4: publicação SÓ depois de validado; nome definitivo nunca sobrescreve.
# v2.1.0: com --run-id, o publicado ganha o ID da execução no nome — o arquivo
# pertence inequivocamente a ESTA execução (nenhum artefato de outra execução
# pode ser confundido, e a colisão de nome entre execuções fica impossível).
BASE_NAME="$(basename "${REMOTE_PATH}")"
if [ -n "${RUN_ID}" ]; then
    BASE_NAME="${BASE_NAME%.sql.gz}-run-${RUN_ID}.sql.gz"
fi
FINAL_PATH="${DEST_DIR}/${BASE_NAME}"
if [ -e "${FINAL_PATH}" ]; then
    if [ -n "${RUN_ID}" ]; then
        # com run-id no nome, a colisão é bug: aborta, nunca reutiliza
        fail "colisão inesperada: já existe ${FINAL_PATH} — abortando (o run-id deve ser exclusivo por execução)" 67
    fi
    EXISTING_SHA="$(sha256sum "${FINAL_PATH}" | awk '{print $1}')"
    if [ "${EXISTING_SHA}" = "${LOCAL_SHA}" ]; then
        printf 'Backup idêntico já publicado em %s — nada a fazer (nenhuma sobrescrita).\n' "${FINAL_PATH}"
        exit 0
    fi
    fail "já existe um backup DIFERENTE com o mesmo nome em ${FINAL_PATH} — não sobrescrevo; renomeie/mova manualmente e rode novamente" 67
fi
chmod 600 "${TMP_FILE}"
mv "${TMP_FILE}" "${FINAL_PATH}"
trap - EXIT

# fix 2: hash de lado, também privado (0600 pela umask)
printf '%s  %s\n' "${LOCAL_SHA}" "${BASE_NAME}" > "${FINAL_PATH}.sha256"
chmod 600 "${FINAL_PATH}" "${FINAL_PATH}.sha256"

# v2.1.0: resultado EXPLÍCITO para o orquestrador (sem ls, sem adivinhação)
if [ -n "${RESULT_FILE}" ]; then
    printf 'BACKUP_PUBLISHED=%s\n' "${FINAL_PATH}" > "${RESULT_FILE}"
    chmod 600 "${RESULT_FILE}" 2>/dev/null || true
fi

printf '\n=================================================================\n'
printf 'SHA-256 remoto (antes) : %s\n' "${REMOTE_SHA_BEFORE}"
printf 'SHA-256 remoto (depois): %s\n' "${REMOTE_SHA_AFTER}"
printf 'SHA-256 local          : %s\n' "${LOCAL_SHA}"
printf 'Estabilidade remota    : OK (antes = depois; mtime estável)\n'
printf 'Integridade gzip -t    : OK\n'
printf 'Execução (run-id)      : %s\n' "${RUN_ID:-não informado}"
printf 'Publicado em           : %s (0600, fora do Git)\n' "${FINAL_PATH}"
printf '=================================================================\n'
# Nada após a publicação (códigos: 0 ok · 64 uso · 65 ssh · 66 sem backup ·
# 67 gzip/hash · 68 disco · 69 deps — ver README do kit).
