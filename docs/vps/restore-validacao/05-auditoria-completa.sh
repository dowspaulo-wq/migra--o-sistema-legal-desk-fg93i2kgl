#!/usr/bin/env bash
# ==============================================================================
# DPSjur — KIT DE AUDITORIA DE RESTAURAÇÃO · PASSO 5 (ORQUESTRADOR)
# Script: docs/vps/restore-validacao/05-auditoria-completa.sh
# Versão: v2.0.0
#
# FINALIDADE: comando ÚNICO de execução local (WSL2). Orquestra os passos 01,
# 06, 02 e 03 nessa ordem e aplica o VEREDITO FINAL. Nada roda fora da máquina
# local; a VPS só recebe leitura (sha256sum, ls, stat via SSH do 06).
#
#   bash docs/vps/restore-validacao/05-auditoria-completa.sh \
#        [--host USUARIO@HOST[:PORTA]] [--backup ARQUIVO] [--skip-01] [--skip-download]
#
# ORDEM (dependências, fix 12):
#   A. VERIFICAÇÕES PRELIMINARES (todas ANTES do download — fix 9):
#      07-bashn-local.sh em TODOS os scripts · ambiente WSL · docker presente ·
#      guarda Docker (endpoint fixo da lib) · espaço em disco · diretório
#      privado fora do repo criado (0700) · autenticação SSH (BatchMode).
#   B. 01-diagnostico-backup.sh — inventário da ORIGEM, lido DO DUMP baixado.
#   C. 06-baixar-backup-vps.sh — download validado (gzip -t, SHA-256 remoto
#      antes/depois, estabilidade, mktemp). Se o usuário já passou --backup,
#      esta etapa é pulada (--skip-download) e o arquivo informado é validado
#      localmente (gzip -t + SHA-256) sem tocar na VPS.
#   D. 02-restaurar-limpo.sh — contêiner efêmero, rede isolada, pg_net off.
#   E. 03-validar-restauracao.sh — coleta destino + comparações origem×destino.
#   F. VEREDITO — RECUPERÁVEL só com prova explícita; NÃO COMPROVADO é o default.
#
# ABORTAR EM CASCATA: qualquer etapa anterior com código != 0 interrompe o 05
# com o MESMO código (fix 12) e nenhuma etapa posterior é iniciada.
#
# CÓDIGOS DE SAÍDA (fix 12; documentados no README):
#   0  veredito RECUPERÁVEL (prova completa)
#   10 ambiente/preliminares falharam (WSL, docker, guarda, disco, ssh, dir)
#   11 bash -n de algum script do kit falhou
#   12 passo 01 (diagnóstico da origem) falhou
#   13 download/validação do backup (06) falhou
#   14 restauração (02) falhou
#   15 validação (03) falhou
#   16 veredito NÃO COMPROVADO (restaurou, mas há provas ausentes/incompletudes)
#   70 endpoint Docker não autorizado / ambiente fora de política
#
# fix 6 — CLASSIFICAÇÃO AMBIENTAL: só via classify_error() da lib, que exige
#         causa conhecida e documentada (ver cabeçalho da lib-guardas.sh).
# fix 7 — RELATÓRIOS: só campos permitidos (etapa, objeto, código, contagens,
#         causa classificada). NUNCA SQL bruto, valores de registros,
#         credenciais ou dados pessoais.
# ⚠ NÃO VALIDADO nesta plataforma. bash -n no 07 (WSL) cobre este arquivo.
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail
umask 077

readonly SCRIPT_NAME="05-auditoria-completa.sh"
readonly SCRIPT_VERSION="v2.0.0"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly DEFAULT_VPS_HOST="root@2.25.181.69"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib-guardas.sh"

VPS_HOST="${DEFAULT_VPS_HOST}"
BACKUP_FILE=""
SKIP_01="0"
SKIP_DOWNLOAD="0"

usage() {
    printf 'Uso: %s [--host USUARIO@HOST[:PORTA]] [--backup ARQUIVO] [--skip-01] [--skip-download]\n' "${SCRIPT_NAME}"
    printf '\nComando único local (WSL2). Códigos de saída: 0/10–16/70 (ver README).\n'
    printf '  --host           destino SSH do 06 (default: %s)\n' "${DEFAULT_VPS_HOST}"
    printf '  --backup         caminho de um backup JÁ baixado e validado (pula o 06)\n'
    printf '  --skip-01        pula o diagnóstico da origem (NÃO recomendado)\n'
    printf '  --skip-download  com --backup, não toca na VPS\n'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --host)          shift; VPS_HOST="${1:?--host requer um destino}" ;;
        --backup)        shift; BACKUP_FILE="${1:?--backup requer um arquivo}"; SKIP_DOWNLOAD="1" ;;
        --skip-01)       SKIP_01="1" ;;
        --skip-download) SKIP_DOWNLOAD="1" ;;
        --help|-h)       usage; exit 0 ;;
        *) usage >&2; printf 'ERRO: argumento desconhecido: %s\n' "$1" >&2; exit 10 ;;
    esac
    shift
done

if [ "${SKIP_DOWNLOAD}" = "1" ] && [ -z "${BACKUP_FILE}" ]; then
    printf 'ERRO: --skip-download requer --backup ARQUIVO.\n' >&2
    exit 10
fi

# ------------------------------------------------------------------------------
# A. VERIFICAÇÕES PRELIMINARES — TODAS antes do download do backup (fix 9)
# ------------------------------------------------------------------------------

printf '=================================================================\n'
printf 'A. VERIFICAÇÕES PRELIMINARES (antes de qualquer download)\n'
printf '=================================================================\n'

# A.0 — bash -n em TODOS os scripts (incluindo a própria lib) — antes de tudo
printf '\nA.0 bash -n em todos os scripts do kit...\n'
if ! bash "${SCRIPT_DIR}/07-bashn-local.sh"; then
    printf 'ERRO: sintaxe de script do kit inválida — nada é executado (fix 9).\n' >&2
    exit 11
fi

# A.1 — ambiente WSL
printf '\nA.1 ambiente WSL2...\n'
if ! grep -qiE 'microsoft|WSL' /proc/version 2>/dev/null; then
    printf 'ERRO: este kit foi construído para WSL2 e /proc/version não indica WSL — abortando.\n' >&2
    exit 10
fi
printf 'WSL2 detectado: OK\n'

# A.2 — Docker presente e endpoint inequívoco da lista fixa (fix 8)
printf '\nA.2 guarda Docker (endpoint da lista fixa)...\n'
command -v docker >/dev/null 2>&1 || { printf 'ERRO: docker ausente — instale o Docker Desktop com integração WSL2.\n' >&2; exit 10; }
DOCKER_EP="$(docker_guard)"
printf 'Endpoint Docker autorizado: %s\n' "${DOCKER_EP}"

# A.3 — espaço em disco (mínimo 5 GiB livres no diretório privado)
printf '\nA.3 espaço em disco...\n'
PRIVATE_DIR="$(ensure_private_dir "${HOME}/dpsjur-auditoria")"
AVAIL_KB="$(df -Pk "${PRIVATE_DIR}" | awk 'NR==2 {print $4}')"
if [ "${AVAIL_KB:-0}" -lt 5242880 ]; then
    printf 'ERRO: espaço insuficiente em %s: %s KB livres, mínimo 5 GiB (5242880 KB).\n' "${PRIVATE_DIR}" "${AVAIL_KB}" >&2
    exit 10
fi
printf 'Diretório privado: %s (0700, fora do Git) · %s MB livres: OK\n' \
    "${PRIVATE_DIR}" "$(( AVAIL_KB / 1024 ))"

# A.4 — autenticação SSH (chave, BatchMode, sem senha) — só se vamos à VPS
printf '\nA.4 autenticação SSH...\n'
if [ "${SKIP_DOWNLOAD}" = "0" ]; then
    SSH_PORT="${VPS_HOST#*:}"
    if [ "${SSH_PORT}" != "${VPS_HOST}" ]; then
        SSH_HOSTONLY="${VPS_HOST%:*}"
    else
        SSH_PORT="22"; SSH_HOSTONLY="${VPS_HOST}"
    fi
    if ! ssh_auth_diagnose "${SSH_HOSTONLY}" "${SSH_PORT}"; then
        printf 'ERRO: autenticação SSH por chave falhou — siga as instruções acima.\n' >&2
        printf 'O kit NÃO lê senhas, NÃO altera a VPS e NUNCA desliga a verificação de identidade.\n' >&2
        exit 10
    fi
else
    printf 'Pulado: --skip-download (nenhum acesso SSH nesta execução).\n'
fi

# A.5 — dependências locais
printf '\nA.5 dependências locais...\n'
for CMD in gzip sha256sum git awk; do
    command -v "${CMD}" >/dev/null 2>&1 || { printf 'ERRO: comando obrigatório ausente: %s\n' "${CMD}" >&2; exit 10; }
done
printf 'Dependências OK.\n'

# ------------------------------------------------------------------------------
# B. PASSO 06 — download validado do backup (skip com --backup). O 06 recebe
# USUARIO@HOST[:PORTA] como argumento posicional único e faz as próprias
# verificações de disco/SSH com o mesmo padrão de códigos deste orquestrador.
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'B. PASSO 06 — download validado do backup\n'
printf '=================================================================\n'
if [ "${SKIP_DOWNLOAD}" = "1" ]; then
    printf 'Pulado (--backup informado): %s\n' "${BACKUP_FILE}"
    [ -f "${BACKUP_FILE}" ] || { printf 'ERRO: arquivo não encontrado: %s\n' "${BACKUP_FILE}" >&2; exit 13; }
    gzip -t "${BACKUP_FILE}" || { printf 'ERRO: gzip -t falhou em %s — abortando.\n' "${BACKUP_FILE}" >&2; exit 13; }
    LOCAL_SHA="$(sha256sum "${BACKUP_FILE}" | awk '{print $1}')"
    SIDECAR="${BACKUP_FILE}.sha256"
    if [ -f "${SIDECAR}" ]; then
        EXPECTED_SHA="$(awk '{print $1}' "${SIDECAR}" | head -1)"
        if [ -n "${EXPECTED_SHA}" ] && [ "${EXPECTED_SHA}" != "${LOCAL_SHA}" ]; then
            printf 'ERRO: SHA-256 de %s diverge do .sha256 de lado\n' "${BACKUP_FILE}" >&2
            exit 13
        fi
    else
        printf 'AVISO: sem .sha256 de lado — conferindo apenas gzip -t (sem prova de hash)\n'
    fi
else
    # O 06 recebe HOST[:PORTA] em um único argumento posicional.
    RC=0
    bash "${SCRIPT_DIR}/06-baixar-backup-vps.sh" "${VPS_HOST}" || RC=$?
    if [ "${RC}" -ne 0 ]; then
        printf 'ERRO: o 06 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
        exit 13
    fi
    # O backup publicado é o mais recente no diretório privado.
    BACKUP_FILE="$(ls -1t "${PRIVATE_DIR}/backups/"*.sql.gz 2>/dev/null | head -1 || true)"
    [ -n "${BACKUP_FILE}" ] || { printf 'ERRO: 06 terminou sem backup publicado em %s\n' "${PRIVATE_DIR}/backups" >&2; exit 13; }
fi
printf 'Backup em uso: %s\n' "${BACKUP_FILE}"

# ------------------------------------------------------------------------------
# C. PASSO 01 — diagnóstico da origem (agora com o backup validado em mãos)
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'C. PASSO 01 — diagnóstico da origem (do dump)\n'
printf '=================================================================\n'

DIAGNOSTICO=""
if [ "${SKIP_01}" = "0" ]; then
    RC=0
    bash "${SCRIPT_DIR}/01-diagnostico-backup.sh" "${BACKUP_FILE}" --out "${PRIVATE_DIR}" || RC=$?
    if [ "${RC}" -ne 0 ]; then
        printf 'ERRO: o 01 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
        exit 12
    fi
    # O 01 grava o relatório como <out>/diagnostico-backup-<stamp>.txt (mais novo).
    DIAGNOSTICO="$(ls -1t "${PRIVATE_DIR}"/diagnostico-backup-*.txt 2>/dev/null | head -1 || true)"
    [ -n "${DIAGNOSTICO}" ] || { printf 'ERRO: 01 não produziu diagnóstico em %s — abortando.\n' "${PRIVATE_DIR}" >&2; exit 12; }
    printf 'Diagnóstico: %s\n' "${DIAGNOSTICO}"
fi

# ------------------------------------------------------------------------------
# D. PASSO 02 — restauração limpa em contêiner efêmero (rede isolada, pg_net off)
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'D. PASSO 02 — restauração limpa (contêiner efêmero, rede isolada)\n'
printf '=================================================================\n'

RC=0
bash "${SCRIPT_DIR}/02-restaurar-limpo.sh" "${BACKUP_FILE}" dpsjur-restore-final || RC=$?
if [ "${RC}" -ne 0 ]; then
    printf 'ERRO: o 02 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
    exit 14
fi

# ------------------------------------------------------------------------------
# E. PASSO 03 — validação do destino + comparações origem×destino
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'E. PASSO 03 — validação e comparação origem×destino\n'
printf '=================================================================\n'

# O 03 só recebe --diagnostico se o arquivo existir e não estiver vazio
# (o 03 aborta com "--diagnostico requer um arquivo" se receber o flag vazio).
DIAG_ARGS=()
if [ -n "${DIAGNOSTICO}" ] && [ -s "${DIAGNOSTICO}" ]; then
    DIAG_ARGS=(--diagnostico "${DIAGNOSTICO}")
fi

RC=0
bash "${SCRIPT_DIR}/03-validar-restauracao.sh" dpsjur-restore-final \
    "${DIAG_ARGS[@]}" || RC=$?
if [ "${RC}" -ne 0 ]; then
    printf 'ERRO: o 03 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
    exit 15
fi

# ------------------------------------------------------------------------------
# F. VEREDITO (fix 6/7): RECUPERÁVEL só com prova; NÃO COMPROVADO é o default.
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'F. VEREDITO\n'
printf '=================================================================\n'

# Resumo de incompletudes produzido pelo 03 (arquivo com chave=valor numérico,
# nunca mensagens SQL brutas). sourced com globs desligados por segurança.
INCOMP_FILE="$(ls -1t "${PRIVATE_DIR}"/.incompletudes-*.tmp 2>/dev/null | head -1 || true)"
INCOMPLETUDES=0
if [ -n "${INCOMP_FILE}" ] && [ -f "${INCOMP_FILE}" ]; then
    set -f
    # shellcheck disable=SC1090
    source "${INCOMP_FILE}"
    set +f
    printf 'Incompletudes: tabelas=%s colunas=%s permissões=%s extensões=%s funções=%s rls=%s sequências=%s\n' \
        "${TABELAS_MISSING:-?}" "${COLUNAS_MISSING:-?}" "${GRANTS_MISSING:-?}" "${EXT_MISSING:-?}" \
        "${FUNCOES_MISSING:-?}" "${RLS_MISSING:-?}" "${SEQUENCIAS_MISSING:-?}"
    for V in "${TABELAS_MISSING:-1}" "${COLUNAS_MISSING:-1}" "${GRANTS_MISSING:-1}" "${EXT_MISSING:-1}" \
             "${FUNCOES_MISSING:-1}" "${RLS_MISSING:-1}" "${SEQUENCIAS_MISSING:-1}"; do
        case "${V}" in
            ''|*[!0-9]*) INCOMPLETUDES=1 ;;   # valor não numérico = suspecto = não provado
            *) [ "${V}" -ne 0 ] && INCOMPLETUDES=1 ;;
        esac
    done
fi

if [ "${SKIP_01}" = "1" ]; then
    printf '\nVEREDITO: NÃO COMPROVADO — origem não diagnosticada (--skip-01).\n'
    printf 'Prova de RECUPERÁVEL exige o passo 01.\n'
    exit 16
fi
if [ -z "${DIAGNOSTICO}" ]; then
    printf '\nVEREDITO: NÃO COMPROVADO — diagnóstico da origem ausente.\n'
    exit 16
fi
if [ "${INCOMPLETUDES}" -eq 0 ]; then
    printf '\nVEREDITO: RECUPERÁVEL (comprovado) — origem diagnosticada, restauração e\n'
    printf 'comparações origem×destino sem incompletudes e sem linhas AUSENTE.\n'
    printf 'Evidências em: %s\n' "${PRIVATE_DIR}"
    exit 0
fi
if [ -n "${INCOMP_FILE}" ]; then
    printf '\nVEREDITO: NÃO COMPROVADO — há incompletudes ou linhas AUSENTE não explicadas.\n'
    printf 'Cada linha AUSENTE do 03 precisa de explicação documentada antes de RECUPERÁVEL.\n'
    exit 16
fi
printf '\nVEREDITO: NÃO COMPROVADO — resumo de incompletudes não encontrado (03 não produziu %s).\n' "${PRIVATE_DIR}"
exit 16
