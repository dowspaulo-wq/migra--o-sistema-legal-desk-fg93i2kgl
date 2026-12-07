#!/usr/bin/env bash
# ==============================================================================
# DPSjur — VALIDAÇÃO DE RESTAURAÇÃO · PASSO 6 (DOWNLOAD SÓ-LEITURA DA VPS)
# Script: docs/vps/restore-validacao/06-baixar-backup-vps.sh
# Versão: v1.0.0
#
# FINALIDADE: baixar da VPS o backup MAIS RECENTE (ou um específico) de
# /root/sbjur-backups/{diario,semanal,mensal} usando ssh+scp padrão do Ubuntu,
# com a CHAVE do usuário — NUNCA senha embutida, NUNCA credencial versionada.
#
# GARANTIA SÓ-LEITURA NA VPS (contrato deste script):
#   - o ÚNICO comando remoto executado é um `ls -1` para listar candidatos;
#   - o download é feito com `scp` (que lê o arquivo remoto e escreve APENAS
#     no diretório local informado);
#   - NENHUM rm/mv/chmod/INSERT/UPDATE/DELETE ou qualquer outro comando de
#     escrita é executado na VPS por este script.
#
# O SHA-256 é calculado LOCALMENTE, no arquivo já baixado (nunca remotamente —
# menos comandos remotos, e a prova local é a que vale).
#
# Uso (DENTRO do WSL2, no diretório de trabalho do usuário):
#   bash ./06-baixar-backup-vps.sh --host USUARIO@HOST [--port N] \
#        [--periodo diario|semanal|mensal] [--out DIR] [--file NOME]
#
#   Exemplos:
#     bash ./06-baixar-backup-vps.sh --host root@2.25.181.69
#     bash ./06-baixar-backup-vps.sh --host root@2.25.181.69 --periodo semanal --out ~/restauracao
#
# Códigos de saída:
#   0  ok · 64 uso incorreto · 65 host ausente · 66 arquivo não encontrado ·
#   69 comando ausente (ssh/scp) · 70 SSH/listagem falhou · 71 download falhou
#
# ⚠ NÃO VALIDADO: este script NÃO foi executado e NÃO passou por `bash -n`
# — a plataforma não executa Bash. Primeiro uso real é na máquina do usuário.
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail
umask 077

readonly SCRIPT_NAME="06-baixar-backup-vps.sh"
readonly SCRIPT_VERSION="v1.0.0"
readonly REMOTE_BASE="/root/sbjur-backups"
readonly BACKUP_PREFIX="sbsjur_backup_"

usage() {
    printf 'Uso: %s --host USUARIO@HOST [--port N] [--periodo diario|semanal|mensal] [--out DIR] [--file NOME]\n' "${SCRIPT_NAME}"
    printf '\nBaixa da VPS o backup mais recente (ou --file NOME) via scp, SOMENTE LEITURA.\n'
    printf '  --host USUARIO@HOST  obrigatório (ex.: root@2.25.181.69)\n'
    printf '  --port N             porta SSH (default: 22)\n'
    printf '  --periodo P          subpasta na VPS: diario (default) | semanal | mensal\n'
    printf '  --out DIR            diretório local de destino (default: diretório atual)\n'
    printf '  --file NOME          nome exato do arquivo (default: o MAIS RECENTE)\n'
    printf '\nNenhum comando de escrita é executado na VPS. Nenhuma credencial é armazenada.\n'
}

die() { # $1=código  rest=mensagem
    local CODE="$1"; shift
    printf 'ERRO: %s\n' "$*" >&2
    exit "${CODE}"
}

HOST=""
PORT="22"
PERIODO="diario"
OUT_DIR="."
FILE_NAME=""

while [ $# -gt 0 ]; do
    case "$1" in
        --host)    shift; HOST="${1:?--host requer USUARIO@HOST}" ;;
        --port)    shift; PORT="${1:?--port requer um número}" ;;
        --periodo) shift; PERIODO="${1:?--periodo requer diario|semanal|mensal}" ;;
        --out)     shift; OUT_DIR="${1:?--out requer um diretório}" ;;
        --file)    shift; FILE_NAME="${1:?--file requer um nome}" ;;
        --help|-h) usage; exit 0 ;;
        *)         printf 'Argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 64 ;;
    esac
    shift
done

[ -n "${HOST}" ] || { printf 'ERRO: --host USUARIO@HOST é obrigatório.\n' >&2; usage >&2; exit 65; }
case "${PERIODO}" in
    diario|semanal|mensal) ;;
    *) die 64 "período inválido: ${PERIODO} (use diario|semanal|mensal)" ;;
esac
command -v ssh >/dev/null 2>&1 || die 69 "comando obrigatório ausente: ssh"
command -v scp >/dev/null 2>&1 || die 69 "comando obrigatório ausente: scp"
mkdir -p "${OUT_DIR}"

REMOTE_PATH="${REMOTE_BASE}/${PERIODO}"

# ------------------------------------------------------------------------------
# [1/3] Listar candidatos (ÚNICO comando remoto — somente leitura)
# ------------------------------------------------------------------------------
printf '[1/3] Listando backups em %s:%s (somente leitura)...\n' "${HOST}" "${REMOTE_PATH}"
set +o errexit
REMOTE_LIST="$(ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 "${HOST}" \
    "ls -1t ${REMOTE_PATH}/${BACKUP_PREFIX}*.sql.gz 2>/dev/null")"
SSH_RC=$?
set -o errexit

if [ "${SSH_RC}" -ne 0 ]; then
    die 70 "SSH falhou (código ${SSH_RC}). Confira host, porta e sua chave (ssh -p ${PORT} ${HOST} 'ls /root/sbjur-backups/diario'). NADA foi alterado na VPS."
fi
if [ -z "${REMOTE_LIST}" ]; then
    die 66 "nenhum ${BACKUP_PREFIX}*.sql.gz encontrado em ${HOST}:${REMOTE_PATH} (confira --periodo)"
fi

# ------------------------------------------------------------------------------
# [2/3] Escolher o arquivo
# ------------------------------------------------------------------------------
if [ -n "${FILE_NAME}" ]; then
    REMOTE_FILE="${REMOTE_PATH}/${FILE_NAME}"
    if ! printf '%s\n' "${REMOTE_LIST}" | grep -Fxq "${REMOTE_FILE}"; then
        die 66 "arquivo ${FILE_NAME} não está em ${REMOTE_PATH} (veja a listagem acima)"
    fi
else
    REMOTE_FILE="$(printf '%s\n' "${REMOTE_LIST}" | head -1)"
    printf '      mais recente: %s\n' "${REMOTE_FILE}"
fi
LOCAL_FILE="${OUT_DIR}/$(basename "${REMOTE_FILE}")"

# ------------------------------------------------------------------------------
# [3/3] Baixar via scp (somente leitura remota) + SHA-256 LOCAL
# ------------------------------------------------------------------------------
printf '[2/3] Baixando %s para %s via scp (nenhum comando de escrita na VPS)...\n' \
    "$(basename "${REMOTE_FILE}")" "${LOCAL_FILE}"
set +o errexit
scp -P "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -q "${HOST}:${REMOTE_FILE}" "${LOCAL_FILE}"
SCP_RC=$?
set -o errexit

[ "${SCP_RC}" -eq 0 ] || die 71 "scp falhou (código ${SCP_RC}) — nenhum dado foi gravado na VPS"
[ -s "${LOCAL_FILE}" ] || die 71 "scp retornou 0 mas o arquivo local está vazio — abortando"

LOCAL_SHA="$(sha256sum "${LOCAL_FILE}" | awk '{print $1}')"
LOCAL_BYTES="$(wc -c < "${LOCAL_FILE}" | tr -d ' ')"
gzip -t "${LOCAL_FILE}" || die 71 "arquivo baixado NÃO passou em gzip -t — remova-o e tente novamente"

printf '[3/3] Download concluído e verificado LOCALMENTE:\n'
printf '      arquivo : %s\n' "${LOCAL_FILE}"
printf '      bytes   : %s\n' "${LOCAL_BYTES}"
printf '      SHA-256 : %s\n' "${LOCAL_SHA}"
printf '      gzip -t : OK\n'
printf 'A VPS não foi alterada (apenas ls + scp download).\n'
printf 'DOWNLOADED_FILE=%s\n' "$(basename "${LOCAL_FILE}")"
