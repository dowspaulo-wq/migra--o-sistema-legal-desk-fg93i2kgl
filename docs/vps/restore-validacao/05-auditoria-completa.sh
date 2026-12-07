#!/usr/bin/env bash
# ==============================================================================
# DPSjur — KIT DE AUDIToRIA DE RESTAURAÇÃO · PASSO 5 (ORQUESTRADOR)
# Script: docs/vps/restore-validacao/05-auditoria-completa.sh
# Versão: v2.2.1
#
# FINALIDADE: comando ÚNICO de execução local (WSL2). Orquestra os passos 01,
# 06, 02 e 03 nessa ordem e aplica o VEREDITO FINAL. Nada roda fora da máquina
# local; a VPS só recebe leitura (sha256sum, ls, stat via SSH do 06).
#
#   bash docs/vps/restore-validacao/05-auditoria-completa.sh \
#        [--host USUARIO@HOST[:PORTA]] [--backup ARQUIVO] [--backup-local ARQUIVO] \
#        [--skip-01] [--skip-download]
#
# v2.1.0 (correções cirúrgicas da revisão independente):
#   run-id  — CADA execução gera um RUN_ID exclusivo (timestamp + aleatório),
#             propagado a TODOS os artefatos (backup baixado, relatórios do
#             01/02/03, arquivo de incompletudes, relatório final). O 05 passa
#             CAMINHOS EXPLÍCITOS aos filhos — nenhum `ls -1t`/“mais novo”
#             escolhe artefato (uso de artefato de execução anterior ficou
#             impossível).
#   passo F — EVIDÊNCIA AUSENTE/INVÁLIDA/CORROMPIDA = NÃO COMPROVADO. O
#             veredito RECUPERÁVEL exige: diagnóstico do 01 válido, resumo do
#             02 legível com ZERO erros não classificados e psql rc=0,
#             incompletudes do 03 com COMPARACAO_RODOU=1 e os 7 contadores
#             numéricos e iguais a 0. Default segue NÃO COMPROVADO.
#   passo 02 — o 05 analisa os ERROS EFETIVOS classificados pelo 02 (que roda
#             com ON_ERROR_STOP=0, onde o psql retorna 0 mesmo com erros), e
#             não apenas códigos de saída.
#   relatório — relatorio-auditoria-<RUN_ID>.txt é gerado em TODOS os caminhos
#             de término, inclusive nas falhas (função finish()).
#
# ORDEM:
#   A. VERIFICAÇÕES PRELIMINARES: 07-bashn-local.sh em TODOS os scripts ·
#      ambiente WSL · docker presente · guarda Docker (endpoint fixo da lib) ·
#      espaço em disco · diretório privado fora do repo (0700) · SSH (BatchMode).
#   B. 06-baixar-backup-vps.sh — download validado (gzip -t, SHA-256 remoto
#      antes/depois, estabilidade, mktemp). Com --backup, pula o download e
#      valida o arquivo informado localmente.
#   C. 01-diagnostico-backup.sh — inventário da ORIGEM, lido DO DUMP baixado.
#   D. 02-restaurar-limpo.sh — contêiner efêmero, rede isolada, pg_net off.
#   E. 03-validar-restauracao.sh — coleta destino + comparações origem×destino.
#   F. VEREDITO — RECUPERÁVEL só com prova completa da execução corrente.
#
# ABORTAR EM CASCATA: qualquer etapa anterior com código != 0 interrompe o 05
# com o MESMO código e nenhuma etapa posterior é iniciada.
#
# CÓDIGOS DE SAÍDA (documentados no README do kit):
#   0  veredito RECUPERÁVEL (prova completa da execução corrente)
#   10 ambiente/preliminares falharam (WSL, docker, guarda, disco, ssh, dir, uso)
#   11 bash -n de algum script do kit falhou
#   12 passo 01 (diagnóstico da origem) falhou
#   13 download/validação do backup (06) falhou
#   14 restauração (02) falhou
#   15 validação (03) falhou
#   16 veredito NÃO COMPROVADO (restaurou, mas há provas ausentes/incompletudes)
#   70 endpoint Docker não autorizado / ambiente fora de política
#
# fix 6 — CLASSIFICAÇÃO AMBIENTAL: só via classify_error() da lib (chamada pelo
#         02, que reporta contagens; o 05 NÃO relê mensagens SQL brutas).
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
# v2.2.0 (0.0.718 — retomada sem nova transferência da VPS):
#   --backup-local ARQ — usa um backup JÁ baixado e validado (06 anterior) do
#   diretório privado do usuário: valida gzip -t + SHA-256 contra o .sha256 de
#   lado (obrigatório), EXIGE que o arquivo esteja no diretório privado (fora de
#   qualquer repositório Git) e segue o fluxo normal a partir do passo 01 —
#   nenhum acesso SSH/SCP (nenhuma etapa toca a VPS).
#   veredito — o resumo do 02 agora inclui COPY_SHA_OK (cópia de trabalho
#   byte-idêntica ao ORIGINAL): COPY_SHA_OK ausente ou != 1 força NÃO COMPROVADO
#   (antes uma divergência de SHA era só aviso e o veredito podia sair positivo).
# v2.3.0 (0.0.723 — result-files lidos POR COMPLETO): o passo F agora lê
#   TAMBÉM COPY_SHA do 02 (confrontada com o SHA-256 recalculado pelo 05 sobre
#   o backup em uso) e COMPARACAO_CONJUNTOS do 03 (= 5) — antes o comentário do
#   próprio 03 prometia essa conferência e ela nunca existia.
# v2.2.1 (0.0.719 — guardas da retomada realmente aplicadas): as exigências
#   descritas acima em v2.2.0 estavam SÓ NO COMENTÁRIO — o ramo --backup-local
#   aceitava qualquer caminho (mesmo dentro do repositório Git) e tratava o
#   .sha256 de lado como opcional, e o passo F nunca lia COPY_SHA_OK. Agora:
#   --backup-local REJEITA arquivo dentro de repositório Git (com instrução para
#   mover para ~/dpsjur-auditoria), EXIGE diretório 0700 e arquivo 0600, EXIGE o
#   .sha256 de lado (divergência aborta com 13) — e o veredito (passo F) consome
#   COPY_SHA_OK do result-file do 02: ausente/vazio/≠1 ⇒ NÃO COMPROVADO. O fluxo
#   normal (--backup sem retomada e o download pelo 06) permanece como estava.
# v2.1.1: interface com o 01 corrigida — o 01 grava
# diagnostico-backup-run-<RUN_ID>.txt (o 05 esperava o nome sem "run-", e
# abortaria com "relatório ausente" mesmo com o 01 bem-sucedido).
# v2.4.2 (0.0.726 — FALHA REAL de 07/12/2026, exit 66 no passo D): interface
#   DEFINITIVA 05→02→03 — o 02 é chamado com --backup ARQ --container NOME
#   (nada posicional: o nome do contêiner nunca mais é interpretado como
#   caminho de backup) e o 03 recebe --container NOME com o valor lido do
#   RESULT-FILE do 02 (CONTAINER=...), não um nome reconstruído aqui.
readonly SCRIPT_VERSION="v2.2.1"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly DEFAULT_VPS_HOST="root@2.25.181.69"

# shellcheck disable=SC1091
source "${SCRIPT_DIR}/lib-guardas.sh"

VPS_HOST="${DEFAULT_VPS_HOST}"
BACKUP_FILE=""
SKIP_01="0"
SKIP_DOWNLOAD="0"
BACKUP_LOCAL="0"

# ------------------------------------------------------------------------------
# RUN_ID — identificador EXCLUSIVO desta execução (timestamp + aleatório).
# Propagado a todos os artefatos: nenhum arquivo de execução anterior pode ser
# confundido com os desta execução; nenhum `ls -1t` escolhe nada.
# ------------------------------------------------------------------------------
RUN_ID="$(date +%Y%m%d_%H%M%S)_$(od -An -N3 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n')"
case "${RUN_ID}" in
    *[!0-9a-f_]*) RUN_ID="$(date +%Y%m%d_%H%M%S)_pid$$" ;;
esac

PRIVATE_DIR=""
STAGE_NOTES=""
EVID_BACKUP=""
EVID_DIAG=""
EVID_LOG02=""
EVID_RES02=""
EVID_VAL03=""
EVID_INCOMP=""

note() { STAGE_NOTES="${STAGE_NOTES}${1}
"; }

# ------------------------------------------------------------------------------
# finish() — gera o RELATÓRIO CONSOLIDADO em TODOS os caminhos de término
# (inclusive falhas) e encerra com o código informado. Sem SQL bruto, sem
# valores de registros, sem credenciais — só etapas, códigos, contagens e
# caminhos de evidência.
# ------------------------------------------------------------------------------
finish() {
    # $1 = código de saída · $2 = veredito · $3 = motivo (uma linha)
    local CODE="$1" VERDICT="$2" REASON="$3"
    local REP_DIR="${PRIVATE_DIR:-${HOME}/dpsjur-auditoria}"
    local REPORT=""
    mkdir -p "${REP_DIR}" 2>/dev/null || true
    REPORT="${REP_DIR}/relatorio-auditoria-${RUN_ID}.txt"
    {
        printf '=================================================================\n'
        printf 'RELATÓRIO CONSOLIDADO DE AUDITORIA DE RESTAURAÇÃO\n'
        printf 'Orquestrador : %s %s\n' "${SCRIPT_NAME}" "${SCRIPT_VERSION}"
        printf 'Execução (ID): %s\n' "${RUN_ID}"
        printf 'Gerado em    : %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
        printf 'Diretório    : %s (privado, fora do Git)\n' "${REP_DIR}"
        printf '=================================================================\n'
        printf '\nVEREDITO: %s\n' "${VERDICT}"
        printf 'MOTIVO  : %s\n' "${REASON}"
        printf '\n--- Etapas da execução ----------------------------------------\n'
        if [ -n "${STAGE_NOTES}" ]; then printf '%s' "${STAGE_NOTES}"; else printf '(nenhuma etapa anotada)\n'; fi
        printf '\n--- Evidências desta execução (RUN_ID %s) ---------------------\n' "${RUN_ID}"
        printf 'Backup em uso          : %s\n' "${EVID_BACKUP:-não disponível}"
        printf 'Diagnóstico (01)       : %s\n' "${EVID_DIAG:-não disponível}"
        printf 'Log da restauração (02): %s\n' "${EVID_LOG02:-não disponível}"
        printf 'Resumo do 02           : %s\n' "${EVID_RES02:-não disponível}"
        printf 'Validação (03)         : %s\n' "${EVID_VAL03:-não disponível}"
        printf 'Incompletudes (03)     : %s\n' "${EVID_INCOMP:-não disponível}"
        printf '\n--- Pendências humanas ----------------------------------------\n'
        printf '1. Se o veredito foi NÃO COMPROVADO, leia o MOTIVO e os relatórios\n'
        printf '   das etapas acima; cada linha AUSENTE do 03 exige explicação.\n'
        printf '2. Cole os relatórios (diagnóstico/validação) de volta na conversa\n'
        printf '   para a análise final e o veredito humano.\n'
        printf '3. Nada aqui declara recuperação validada sem execução real no WSL2.\n'
        printf '=================================================================\n'
    } > "${REPORT}" 2>/dev/null || true
    chmod 600 "${REPORT}" 2>/dev/null || true
    printf '\nRelatório consolidado desta execução: %s\n' "${REPORT}"
    exit "${CODE}"
}

usage() {
    printf 'Uso: %s [--host USUARIO@HOST[:PORTA]] [--backup ARQUIVO] [--backup-local ARQUIVO] [--skip-01] [--skip-download]\n' "${SCRIPT_NAME}"
    printf '\nComando único local (WSL2). Códigos de saída: 0/10–16/70 (ver README).\n'
    printf '  --host            destino SSH do 06 (default: %s)\n' "${DEFAULT_VPS_HOST}"
    printf '  --backup          caminho de um backup JÁ baixado (pula o download; com --skip-download, não toca na VPS)\n'
    printf '  --backup-local    RETOMADA: usa backup JÁ baixado e validado do diretório privado (pula o 06;\n'
    printf '                    nenhum acesso SSH; exige .sha256 de lado e arquivo fora de repositório Git)\n'
    printf '  --skip-01         pula o diagnóstico da origem (NÃO recomendado)\n'
    printf '  --skip-download   com --backup, não toca na VPS\n'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --host)          shift; VPS_HOST="${1:?--host requer um destino}" ;;
        --backup)        shift; BACKUP_FILE="${1:?--backup requer um arquivo}"; SKIP_DOWNLOAD="1" ;;
        --backup-local)  shift; BACKUP_FILE="${1:?--backup-local requer um arquivo}"; SKIP_DOWNLOAD="1"; BACKUP_LOCAL="1" ;;
        --skip-01)       SKIP_01="1" ;;
        --skip-download) SKIP_DOWNLOAD="1" ;;
        --help|-h)       usage; exit 0 ;;
        *) usage >&2; printf 'ERRO: argumento desconhecido: %s\n' "$1" >&2; finish 10 "NÃO COMPROVADO" "uso incorreto: argumento desconhecido" ;;
    esac
    shift
done

if [ "${SKIP_DOWNLOAD}" = "1" ] && [ -z "${BACKUP_FILE}" ]; then
    printf 'ERRO: --skip-download requer --backup ARQUIVO (ou use --backup-local ARQUIVO para retomada).\n' >&2
    finish 10 "NÃO COMPROVADO" "uso incorreto: --skip-download sem --backup/--backup-local"
fi

# ------------------------------------------------------------------------------
# A. VERIFICAÇÕES PRELIMINARES — TODAS antes do download do backup
# ------------------------------------------------------------------------------

printf '=================================================================\n'
printf 'A. VERIFICAÇÕES PRELIMINARES (antes de qualquer download)\n'
printf 'Execução (ID): %s\n' "${RUN_ID}"
printf '=================================================================\n'
note "A preliminares    : iniciadas"

# A.0 — bash -n em TODOS os scripts (incluindo a própria lib) — antes de tudo
printf '\nA.0 bash -n em todos os scripts do kit...\n'
if ! bash "${SCRIPT_DIR}/07-bashn-local.sh"; then
    printf 'ERRO: sintaxe de script do kit inválida — nada é executado.\n' >&2
    note "A bash -n         : FALHOU"
    finish 11 "NÃO COMPROVADO" "bash -n de algum script do kit falhou (nada foi executado)"
fi
note "A bash -n         : OK (07 validou todos os scripts)"

# A.1 — ambiente WSL
printf '\nA.1 ambiente WSL2...\n'
if ! grep -qiE 'microsoft|WSL' /proc/version 2>/dev/null; then
    printf 'ERRO: este kit foi construído para WSL2 e /proc/version não indica WSL — abortando.\n' >&2
    note "A ambiente WSL2   : FALHOU"
    finish 10 "NÃO COMPROVADO" "ambiente não é WSL2"
fi
printf 'WSL2 detectado: OK\n'

# A.2 — Docker presente e endpoint inequívoco da lista fixa
printf '\nA.2 guarda Docker (endpoint da lista fixa)...\n'
command -v docker >/dev/null 2>&1 || { printf 'ERRO: docker ausente — instale o Docker Desktop com integração WSL2.\n' >&2; note "A docker          : FALHOU (ausente)"; finish 10 "NÃO COMPROVADO" "docker ausente"; }
DOCKER_EP="$(docker_guard)"
printf 'Endpoint Docker autorizado: %s\n' "${DOCKER_EP}"
note "A guarda Docker   : OK (${DOCKER_EP})"

# A.3 — espaço em disco (mínimo 5 GiB livres no diretório privado)
printf '\nA.3 espaço em disco...\n'
PRIVATE_DIR="$(ensure_private_dir "${HOME}/dpsjur-auditoria")"
AVAIL_KB="$(df -Pk "${PRIVATE_DIR}" | awk 'NR==2 {print $4}')"
if [ "${AVAIL_KB:-0}" -lt 5242880 ]; then
    printf 'ERRO: espaço insuficiente em %s: %s KB livres, mínimo 5 GiB (5242880 KB).\n' "${PRIVATE_DIR}" "${AVAIL_KB}" >&2
    note "A espaço em disco : FALHOU (${AVAIL_KB:-0} KB livres)"
    finish 10 "NÃO COMPROVADO" "espaço em disco insuficiente em ${PRIVATE_DIR}"
fi
printf 'Diretório privado: %s (0700, fora do Git) · %s MB livres: OK\n' \
    "${PRIVATE_DIR}" "$(( AVAIL_KB / 1024 ))"
note "A espaço/diretório: OK (${PRIVATE_DIR})"

# A.4 — autenticação SSH (chave, BatchMode, sem senha) — só se vamos à VPS
printf '\nA.4 autenticação SSH...\n'
if [ "${SKIP_DOWNLOAD}" = "0" ]; then
    SSH_PORT="${VPS_HOST#*:}"
    if [ "${SSH_PORT}" = "${VPS_HOST}" ]; then
        SSH_PORT="22"
    fi
    # v2.1.1: a função recebe USUÁRIO@HOST INTEIRO (ela mesma faz o ssh) —
    # passar só o host fazia o ssh autenticar como o usuário do WSL e não root@.
    if ! ssh_auth_diagnose "${VPS_HOST}" "${SSH_PORT}"; then
        printf 'ERRO: autenticação SSH por chave falhou — siga as instruções acima.\n' >&2
        printf 'O kit NÃO lê senhas, NÃO altera a VPS e NUNCA desliga a verificação de identidade.\n' >&2
        note "A autenticação SSH: FALHOU"
        finish 10 "NÃO COMPROVADO" "autenticação SSH por chave falhou"
    fi
    note "A autenticação SSH: OK"
else
    printf 'Pulado: --skip-download (nenhum acesso SSH nesta execução).\n'
    note "A autenticação SSH: pulada (--skip-download)"
fi

# A.5 — dependências locais
printf '\nA.5 dependências locais...\n'
for CMD in gzip sha256sum git awk od; do
    command -v "${CMD}" >/dev/null 2>&1 || { printf 'ERRO: comando obrigatório ausente: %s\n' "${CMD}" >&2; note "A dependências    : FALHOU (${CMD})"; finish 10 "NÃO COMPROVADO" "comando obrigatório ausente: ${CMD}"; }
done
printf 'Dependências OK.\n'
note "A dependências    : OK"

# ------------------------------------------------------------------------------
# B. PASSO 06 — download validado do backup. O 06 recebe USUARIO@HOST[:PORTA],
# --run-id e --result-file: publica o backup e grava em --result-file o CAMINHO
# EXPLÍCITO do arquivo publicado — o 05 nunca "adivinha" o backup com ls.
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'B. PASSO 06 — download validado do backup\n'
printf '=================================================================\n'
RES_06="${PRIVATE_DIR}/.06-resultado-${RUN_ID}.tmp"
if [ "${SKIP_DOWNLOAD}" = "1" ]; then
    printf 'Pulado (--backup/--backup-local informado): %s\n' "${BACKUP_FILE}"
    [ -f "${BACKUP_FILE}" ] || { printf 'ERRO: arquivo não encontrado: %s\n' "${BACKUP_FILE}" >&2; note "B backup          : FALHOU (arquivo ausente)"; finish 13 "NÃO COMPROVADO" "--backup aponta para arquivo inexistente"; }
   # v2.2.1 — guardas EXCLUSIVAS do modo retomada (--backup-local); o fluxo
   # normal (--backup) segue exatamente como estava abaixo destas guardas.
   if [ "${BACKUP_LOCAL}" = "1" ]; then
       BACKUP_ABS="$(cd "$(dirname "${BACKUP_FILE}")" && pwd)/$(basename "${BACKUP_FILE}")"
       # (a) FORA do repositório Git: caminho dentro do repo é rejeitado com
       # instrução explícita para mover para ~/dpsjur-auditoria.
       if GIT_ROOT="$(git -C "$(dirname "${BACKUP_ABS}")" rev-parse --show-toplevel 2>/dev/null)"; then
           case "${BACKUP_ABS}" in
               "${GIT_ROOT}"|"${GIT_ROOT}"/*)
                   printf 'ERRO: o backup informado está DENTRO do repositório Git (%s).\n' "${GIT_ROOT}" >&2
                   printf 'No modo retomada o arquivo deve ficar em diretório privado FORA do Git:\n' >&2
                   printf '  mv "%s" ~/dpsjur-auditoria/backups/\n' "${BACKUP_ABS}" >&2
                   printf 'e rode novamente com --backup-local apontando para o novo caminho.\n' >&2
                   note "B backup          : FALHOU (arquivo dentro do repositório Git)"
                   finish 13 "NÃO COMPROVADO" "--backup-local: arquivo dentro do repositório Git (${GIT_ROOT})"
                   ;;
           esac
       fi
       # Permissões: diretório 0700 e arquivo 0600 (o dump contém dados pessoais).
       BDIR_PERMS="$(stat -c '%a' "$(dirname "${BACKUP_ABS}")" 2>/dev/null || true)"
       if [ "${BDIR_PERMS}" != "700" ]; then
           printf 'ERRO: o diretório do backup não está privado (perms %s, exigido 0700).\n' "${BDIR_PERMS:-?}" >&2
           printf 'Rode: chmod 700 "%s" && chmod 600 "%s" — ou mova o backup para ~/dpsjur-auditoria.\n' "$(dirname "${BACKUP_ABS}")" "${BACKUP_ABS}" >&2
           note "B backup          : FALHOU (diretório do backup sem 0700)"
           finish 13 "NÃO COMPROVADO" "--backup-local: diretório do backup sem permissões 0700"
       fi
       BFILE_PERMS="$(stat -c '%a' "${BACKUP_ABS}" 2>/dev/null || true)"
       if [ "${BFILE_PERMS}" != "600" ]; then
           printf 'ERRO: o arquivo de backup não está privado (perms %s, exigido 0600).\n' "${BFILE_PERMS:-?}" >&2
           printf 'Rode: chmod 600 "%s" — o dump contém dados pessoais e não pode ficar exposto.\n' "${BACKUP_ABS}" >&2
           note "B backup          : FALHOU (arquivo de backup sem 0600)"
           finish 13 "NÃO COMPROVADO" "--backup-local: arquivo de backup sem permissões 0600"
       fi
       case "$(basename "${BACKUP_ABS}")" in
           sbjur_backup_*|sbsjur_backup_*) ;;
           *) printf 'AVISO: nome fora do padrão da rotina de backup (sbjur_backup_*.sql.gz): %s — confirme que este é o dump pretendido.\n' "$(basename "${BACKUP_ABS}")" >&2 ;;
       esac
   fi
    gzip -t "${BACKUP_FILE}" || { printf 'ERRO: gzip -t falhou em %s — abortando.\n' "${BACKUP_FILE}" >&2; note "B backup          : FALHOU (gzip -t)"; finish 13 "NÃO COMPROVADO" "backup informado falhou em gzip -t"; }
    LOCAL_SHA="$(sha256sum "${BACKUP_FILE}" | awk '{print $1}')"
    SIDECAR="${BACKUP_FILE}.sha256"
    if [ -f "${SIDECAR}" ]; then
        EXPECTED_SHA="$(awk '{print $1}' "${SIDECAR}" | head -1)"
        if [ -n "${EXPECTED_SHA}" ] && [ "${EXPECTED_SHA}" != "${LOCAL_SHA}" ]; then
            printf 'ERRO: SHA-256 de %s diverge do .sha256 de lado\n' "${BACKUP_FILE}" >&2
            note "B backup          : FALHOU (SHA divergente do .sha256)"
            finish 13 "NÃO COMPROVADO" "SHA-256 do backup diverge do .sha256 de lado"
        fi
   elif [ "${BACKUP_LOCAL}" = "1" ]; then
       printf 'ERRO: a retomada exige o .sha256 de lado (%s) — sem ele não há prova de hash do arquivo.\n' "${SIDECAR}" >&2
       printf 'O 06 grava esse arquivo junto do backup publicado; se foi perdido, confira o\n' >&2
       printf 'SHA-256 manualmente contra a VPS ou baixe o backup novamente (06).\n' >&2
       note "B backup          : FALHOU (.sha256 de lado ausente)"
       finish 13 "NÃO COMPROVADO" "--backup-local: .sha256 de lado ausente (${SIDECAR})"
    else
        printf 'AVISO: sem .sha256 de lado — conferindo apenas gzip -t (sem prova de hash)\n'
    fi
   if [ "${BACKUP_LOCAL}" = "1" ]; then
       note "B backup          : OK (retomada --backup-local validada: gzip, 0700/0600, fora do Git, SHA de lado)"
   else
       note "B backup          : OK (--backup local validado)"
   fi
else
    # O 06 recebe HOST[:PORTA] em um único argumento posicional + run-id + result-file.
    RC=0
    bash "${SCRIPT_DIR}/06-baixar-backup-vps.sh" "${VPS_HOST}" \
        --run-id "${RUN_ID}" --result-file "${RES_06}" || RC=$?
    if [ "${RC}" -ne 0 ]; then
        printf 'ERRO: o 06 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
        note "B download (06)   : FALHOU (código ${RC})"
        finish 13 "NÃO COMPROVADO" "download/validação do backup (06) falhou com código ${RC}"
    fi
    # Caminho EXPLÍCITO publicado pelo 06 — nunca ls -1t / "mais recente".
    [ -s "${RES_06}" ] || { printf 'ERRO: o 06 não gravou %s — sem prova do caminho do backup.\n' "${RES_06}" >&2; note "B download (06)   : FALHOU (sem result-file)"; finish 13 "NÃO COMPROVADO" "06 não gravou o arquivo de resultado da execução"; }
    BACKUP_FILE="$(awk -F= '$1=="BACKUP_PUBLISHED" {print $2}' "${RES_06}")"
    case "${BACKUP_FILE}" in
        ""|*[!A-Za-z0-9_./-]*) printf 'ERRO: caminho inválido em %s\n' "${RES_06}" >&2; note "B download (06)   : FALHOU (caminho inválido)"; finish 13 "NÃO COMPROVADO" "caminho do backup publicado inválido no result-file do 06" ;;
    esac
    [ -f "${BACKUP_FILE}" ] || { printf 'ERRO: backup publicado pelo 06 não encontrado: %s\n' "${BACKUP_FILE}" >&2; note "B download (06)   : FALHOU (arquivo não publicado)"; finish 13 "NÃO COMPROVADO" "06 reportou backup publicado que não existe em disco"; }
    note "B download (06)   : OK"
fi
EVID_BACKUP="${BACKUP_FILE}"
printf 'Backup em uso: %s\n' "${BACKUP_FILE}"

# ------------------------------------------------------------------------------
# C. PASSO 01 — diagnóstico da origem. O 01 grava o relatório com o RUN_ID desta
# execução; o 05 valida o CAMINHO EXPLÍCITO (nunca o "mais novo" do diretório).
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'C. PASSO 01 — diagnóstico da origem (do dump)\n'
printf '=================================================================\n'

# v2.1.1: o 01 grava o relatório como diagnostico-backup-run-<RUN_ID>.txt
# (ARTIFACT_TAG="run-<RUN_ID>") — o caminho aqui tem de ser IDÊNTICO ao que o
# 01 produz, senão o 05 aborta com "relatório ausente" mesmo com o 01 OK.
DIAGNOSTICO="${PRIVATE_DIR}/diagnostico-backup-run-${RUN_ID}.txt"
if [ "${SKIP_01}" = "0" ]; then
    RC=0
    bash "${SCRIPT_DIR}/01-diagnostico-backup.sh" "${BACKUP_FILE}" \
        --out "${PRIVATE_DIR}" --run-id "${RUN_ID}" || RC=$?
    if [ "${RC}" -ne 0 ]; then
        printf 'ERRO: o 01 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
        note "C diagnóstico (01): FALHOU (código ${RC})"
        finish 12 "NÃO COMPROVADO" "diagnóstico da origem (01) falhou com código ${RC}"
    fi
    if [ ! -s "${DIAGNOSTICO}" ]; then
        printf 'ERRO: 01 não produziu diagnóstico em %s — abortando.\n' "${DIAGNOSTICO}" >&2
        note "C diagnóstico (01): FALHOU (relatório ausente/vazio)"
        finish 12 "NÃO COMPROVADO" "01 não produziu relatório válido em ${DIAGNOSTICO}"
    fi
    note "C diagnóstico (01): OK"
else
    note "C diagnóstico (01): pulado (--skip-01)"
fi
EVID_DIAG="${DIAGNOSTICO}"
printf 'Diagnóstico: %s\n' "${DIAGNOSTICO}"

# ------------------------------------------------------------------------------
# D. PASSO 02 — restauração limpa em contêiner efêmero. O 02 grava um RESUMO
# CLASSIFICADO dos erros efetivos (ON_ERROR_STOP=0: o psql retorna 0 mesmo com
# erros — o veredito analisa o resumo, não só o código de saída).
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'D. PASSO 02 — restauração limpa (contêiner efêmero, rede isolada)\n'
printf '=================================================================\n'

# v2.4.0: CRED_02 é lido do result-file do 02 (só o CAMINHO do arquivo privado
# 0600; a senha em si nunca passa por aqui) e repassado ao 03 via --cred-file —
# o 03 autentica com a MESMA credencial aleatória desta execução.
# v2.4.1: o NOME do contêiner e da rede leva o sufixo run-<RUN_ID> — colisão com
# o dpsjur-restore-final de tentativa anterior fica impossível; e o CRED_FILE é
# RESOLVIDO PELO 02 (default determinístico dentro de --out) — o 05 só lê o
# CAMINHO do result-file.
RES_02="${PRIVATE_DIR}/.02-resultado-${RUN_ID}.tmp"
CONTAINER_02="dpsjur-restore-final-run-${RUN_ID}"
RC=0
# v2.4.2 — FALHA REAL de 07/12/2026 (exit 66: "arquivo não encontrado:
#   dpsjur-restore-final-run-<ID>"): o contêiner era passado como 1º
#   POSICIONAL e o backup como último — o 02 antigo interpretava o NOME do
#   contêiner como caminho do backup. Agora a interface é EXPLÍCITA
#   (--backup ARQ --container NOME), em conformidade com o 02 v2.7.0.
bash "${SCRIPT_DIR}/02-restaurar-limpo.sh" \
    --backup "${BACKUP_FILE}" \
    --container "${CONTAINER_02}" \
    --run-id "${RUN_ID}" --out "${PRIVATE_DIR}/logs" --result-file "${RES_02}" || RC=$?
if [ "${RC}" -ne 0 ]; then
    printf 'ERRO: o 02 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
    note "D restauração (02): FALHOU (código ${RC})"
    finish 14 "NÃO COMPROVADO" "restauração (02) falhou com código ${RC}"
fi
EVID_LOG02="$(awk -F= '$1=="LOG" {print $2}' "${RES_02}" 2>/dev/null || true)"
EVID_RES02="${RES_02}"
CRED_02="$(awk -F= '$1=="CRED_FILE" {print $2}' "${RES_02}" 2>/dev/null || true)"
# v2.4.2: o NOME REAL do contêiner criado pelo 02 vem do RESULT-FILE desta
# execução (CONTAINER=...) — nunca de um nome reconstruído aqui nem de um
# `ls` "mais recente". É exatamente esse valor que o 03 recebe (--container).
CONTAINER_02="$(awk -F= '$1=="CONTAINER" {print $2}' "${RES_02}" 2>/dev/null || true)"
if [ -z "${CONTAINER_02}" ]; then
    printf 'ERRO: o 02 não gravou CONTAINER no result-file — o 03 não sabe qual contêiner validar.\n' >&2
    note "D restauração (02): FALHOU (CONTAINER ausente no result-file)"
    finish 14 "NÃO COMPROVADO" "restauração (02) não gravou CONTAINER no result-file"
fi
note "D restauração (02): OK (resumo classificado em ${RES_02}; contêiner ${CONTAINER_02}; credencial em arquivo privado)"

# v2.4.0: o 02 PRECISA ter gravado CRED_FILE (o 03 autentica com a MESMA
# credencial aleatória desta execução). Ausente = abortar em cascata — a senha
# em si nunca aparece, só o caminho do arquivo privado 0600.
if [ -z "${CRED_02}" ]; then
    printf 'ERRO: o 02 não informou CRED_FILE no result-file — o 03 não tem como autenticar.\n' >&2
    note "D restauração (02): FALHOU (CRED_FILE ausente no result-file)"
    finish 14 "NÃO COMPROVADO" "restauração (02) não gravou CRED_FILE no result-file"
fi
if [ ! -f "${CRED_02}" ] || [ ! -r "${CRED_02}" ]; then
    printf 'ERRO: arquivo de credencial informado pelo 02 não existe ou é ilegível (veja o log do 02).\n' >&2
    note "D restauração (02): FALHOU (CRED_FILE ilegível)"
    finish 14 "NÃO COMPROVADO" "arquivo de credencial do laboratório ausente ou ilegível"
fi

# ------------------------------------------------------------------------------
# E. PASSO 03 — validação do destino + comparações origem×destino. O 03 grava
# relatório e incompletudes com o RUN_ID; o 05 lê caminhos EXPLÍCITOS.
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'E. PASSO 03 — validação e comparação origem×destino\n'
printf '=================================================================\n'

INCOMP_FILE="${PRIVATE_DIR}/.incompletudes-${RUN_ID}.tmp"
RC=0
# v2.4.0: --cred-file repassado ao 03 — MESMA credencial aleatória do 02
# (CRED_02 veio do result-file do 02). Sem credencial, o 03 aborta com erro
# claro; nunca uma senha fixa.
# v2.4.2: o contêiner validado é EXATAMENTE o criado pelo 02 desta execução,
# lido do result-file (CONTAINER=...) — nunca reconstruído nem "adivinhado".
bash "${SCRIPT_DIR}/03-validar-restauracao.sh" \
    --container "${CONTAINER_02}" \
    --diagnostico "${DIAGNOSTICO}" \
    --out "${PRIVATE_DIR}" \
    --run-id "${RUN_ID}" \
    --incompletudes "${INCOMP_FILE}" \
    --cred-file "${CRED_02}" || RC=$?
if [ "${RC}" -ne 0 ]; then
    printf 'ERRO: o 03 falhou (código %s) — abortando em cascata.\n' "${RC}" >&2
    note "E validação (03)  : FALHOU (código ${RC})"
    finish 15 "NÃO COMPROVADO" "validação (03) falhou com código ${RC}"
fi
EVID_VAL03="${PRIVATE_DIR}/validacao-restauracao-${CONTAINER_02}-run-${RUN_ID}.txt"
EVID_INCOMP="${INCOMP_FILE}"
note "E validação (03)  : OK (credencial unificada com o 02)"

# ------------------------------------------------------------------------------
# F. VEREDITO: RECUPERÁVEL só com prova COMPLETA e VÁLIDA da execução corrente.
# Qualquer evidência ausente, vazia, corrompida ou não numerável => NÃO
# COMPROVADO. NUNCA o contrário.
# ------------------------------------------------------------------------------
printf '\n=================================================================\n'
printf 'F. VEREDITO\n'
printf '=================================================================\n'

# Leitura segura de chave=valor (sem source de arquivo temporário; sem glob).
read_kv() {
    # $1 = arquivo · $2 = chave → imprime o valor ou retorna 1 (chave ausente)
    awk -F= -v k="$2" '$1==k { print $2; found=1 } END { exit found ? 0 : 1 }' "$1" 2>/dev/null
}
is_nonneg_int() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

# F.1 — diagnóstico da origem: obrigatório, existente e não vazio
if [ "${SKIP_01}" = "1" ]; then
    note "F veredito        : NÃO COMPROVADO (origem não diagnosticada)"
    finish 16 "NÃO COMPROVADO" "origem não diagnosticada (--skip-01) — a prova de RECUPERÁVEL exige o passo 01"
fi
if [ ! -s "${DIAGNOSTICO}" ]; then
    note "F veredito        : NÃO COMPROVADO (diagnóstico ausente/vazio)"
    finish 16 "NÃO COMPROVADO" "diagnóstico da origem ausente ou vazio (${DIAGNOSTICO})"
fi

# F.2 — erros efetivos da restauração (passo 02): o psql roda com
# ON_ERROR_STOP=0 e RETORNA 0 MESMO COM ERROS — por isso o 02 classifica cada
# linha de erro e o 05 exige o resumo legível, psql rc=0 e ZERO erros não
# classificados como ambientais-com-evidência.
if [ ! -s "${RES_02}" ]; then
    note "F veredito        : NÃO COMPROVADO (resumo do 02 ausente/ilegível)"
    finish 16 "NÃO COMPROVADO" "resumo classificado do 02 ausente ou vazio (${RES_02})"
fi
PSQL_RC="$(read_kv "${RES_02}" "PSQL_RC")" || { note "F veredito        : NÃO COMPROVADO (resumo do 02 sem PSQL_RC)"; finish 16 "NÃO COMPROVADO" "resumo do 02 corrompido: sem PSQL_RC"; }
is_nonneg_int "${PSQL_RC}" || { note "F veredito        : NÃO COMPROVADO (PSQL_RC não numérico)"; finish 16 "NÃO COMPROVADO" "resumo do 02 corrompido: PSQL_RC não numérico"; }
ERROS_TOTAL="$(read_kv "${RES_02}" "ERROS_TOTAL")" || ERROS_TOTAL=""
ERROS_AMB="$(read_kv "${RES_02}" "ERROS_AMBIENTAIS")" || ERROS_AMB=""
ERROS_NCL="$(read_kv "${RES_02}" "ERROS_NAO_CLASSIFICADAS")" || ERROS_NCL=""
for KV in "${ERROS_TOTAL}" "${ERROS_AMB}" "${ERROS_NCL}"; do
    if ! is_nonneg_int "${KV}"; then
        note "F veredito        : NÃO COMPROVADO (resumo do 02 com contadores inválidos)"
        finish 16 "NÃO COMPROVADO" "resumo do 02 corrompido: contador de erros não numérico/ausente"
    fi
done
if [ "${PSQL_RC}" -ne 0 ]; then
    note "F veredito        : NÃO COMPROVADO (psql rc=${PSQL_RC})"
    finish 16 "NÃO COMPROVADO" "psql da restauração terminou com código ${PSQL_RC} (≠ 0)"
fi
if [ "${ERROS_NCL}" -ne 0 ]; then
    note "F veredito        : NÃO COMPROVADO (${ERROS_NCL} erro(s) de restauração não classificado(s))"
    finish 16 "NÃO COMPROVADO" "${ERROS_NCL} erro(s) efetivo(s) da restauração não classificado(s) como ambientais (log do 02 em ${EVID_LOG02:-n/d})"
fi
# v2.2.1 — integridade da CÓPIA DE TRABALHO (COPY_SHA_OK gravado pelo 02 no
# result-file, que o 05 passa e lê em TODOS os modos, inclusive retomada):
# COPY_SHA_OK ausente, vazio ou != 1 impede veredito positivo — sem essa prova,
# a restauração pode ter rodado sobre uma cópia corrompida do dump.
COPY_SHA_OK_VAL="$(read_kv "${RES_02}" "COPY_SHA_OK")" || COPY_SHA_OK_VAL=""
if [ "${COPY_SHA_OK_VAL}" != "1" ]; then
   note "F veredito        : NÃO COMPROVADO (integridade da cópia de trabalho não comprovada)"
   finish 16 "NÃO COMPROVADO" "integridade da cópia de trabalho não comprovada: COPY_SHA_OK=${COPY_SHA_OK_VAL:-ausente} no resumo do 02 (${RES_02})"
fi
# v2.3.0 — COPY_SHA também é lida e CONFRONTADA: o SHA-256 da cópia de trabalho
# (que o 02 provou byte-idêntica ao ORIGINAL, dentro E fora do contêiner) deve
# bater com o SHA-256 calculado AGORA pelo 05 sobre o MESMO arquivo de backup
# que lhe foi passado. Ausente, malformado ou divergente = result-file
# corrompido/adulterado ⇒ NÃO COMPROVADO.
COPY_SHA_VAL="$(read_kv "${RES_02}" "COPY_SHA")" || COPY_SHA_VAL=""
case "${COPY_SHA_VAL}" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) note "F veredito        : NÃO COMPROVADO (COPY_SHA ausente/malformada no resumo do 02)"
       finish 16 "NÃO COMPROVADO" "resumo do 02 corrompido: COPY_SHA ausente ou malformada (${RES_02})" ;;
esac
SHA_INPUT="$(sha256sum "${BACKUP_FILE}" | awk '{print $1}')"
if [ "${SHA_INPUT}" != "${COPY_SHA_VAL}" ]; then
    note "F veredito        : NÃO COMPROVADO (COPY_SHA não confere com o backup em uso)"
    finish 16 "NÃO COMPROVADO" "COPY_SHA do 02 diverge do SHA-256 do backup em uso — result-file de outra execução ou corrompido"
fi
note "F passo 02        : OK (psql rc=0; erros totais=${ERROS_TOTAL}, ambientais=${ERROS_AMB}, não classificados=0; cópia byte-idêntica dentro e fora do contêiner; SHA confere com o backup em uso)"

# F.3 — incompletudes (passo 03): arquivo deve existir, ser legível e trazer
# COMPARACAO_RODOU=1 e os 7 contadores numéricos. Ausência/invalidade de
# QUALQUER um deles impede veredito positivo (nunca INCOMPLETUDES=0 por omissão).
if [ ! -s "${INCOMP_FILE}" ]; then
    note "F veredito        : NÃO COMPROVADO (arquivo de incompletudes ausente/vazio)"
    finish 16 "NÃO COMPROVADO" "arquivo de incompletudes do 03 ausente ou vazio (${INCOMP_FILE}) — a comparação origem×destino não pode ser comprovada"
fi
COMPARACAO_RODOU="$(read_kv "${INCOMP_FILE}" "COMPARACAO_RODOU")" || { note "F veredito        : NÃO COMPROVADO (incompletudes sem COMPARACAO_RODOU)"; finish 16 "NÃO COMPROVADO" "arquivo de incompletudes corrompido: sem COMPARACAO_RODOU"; }
if [ "${COMPARACAO_RODOU}" != "1" ]; then
    note "F veredito        : NÃO COMPROVADO (comparação origem×destino não rodou)"
    finish 16 "NÃO COMPROVADO" "comparação origem×destino não foi executada pelo 03 (COMPARACAO_RODOU=${COMPARACAO_RODOU})"
fi
# v2.3.0 — COMPARACAO_CONJUNTOS (gravado pelo 03, que documenta que o 05 o
# confere): precisa valer exatamente 5 — os cinco conjuntos comparados (tabelas,
# colunas, grants, extensões, funções). Valor ausente/divergente = comparação
# parcial ⇒ NÃO COMPROVADO.
COMPARACAO_CONJ="$(read_kv "${INCOMP_FILE}" "COMPARACAO_CONJUNTOS")" || COMPARACAO_CONJ=""
if [ "${COMPARACAO_CONJ}" != "5" ]; then
    note "F veredito        : NÃO COMPROVADO (comparação incompleta: COMPARACAO_CONJUNTOS=${COMPARACAO_CONJ:-ausente})"
    finish 16 "NÃO COMPROVADO" "comparação origem×destino incompleta: COMPARACAO_CONJUNTOS=${COMPARACAO_CONJ:-ausente} (esperado 5)"
fi
INCOMPLETUDES=0
MISSING_KEYS=""
for KEY in TABELAS_MISSING COLUNAS_MISSING GRANTS_MISSING EXT_MISSING FUNCOES_MISSING RLS_MISSING SEQUENCIAS_MISSING; do
    if ! VAL="$(read_kv "${INCOMP_FILE}" "${KEY}")"; then
        MISSING_KEYS="${MISSING_KEYS} ${KEY}"
        INCOMPLETUDES=1
        continue
    fi
    if ! is_nonneg_int "${VAL}"; then
        MISSING_KEYS="${MISSING_KEYS} ${KEY}(não-numérico)"
        INCOMPLETUDES=1
        continue
    fi
    [ "${VAL}" -ne 0 ] && INCOMPLETUDES=1
done
printf 'Incompletudes: tabelas=%s colunas=%s permissões=%s extensões=%s funções=%s rls=%s sequências=%s\n' \
    "$(read_kv "${INCOMP_FILE}" "TABELAS_MISSING" || echo '?')" \
    "$(read_kv "${INCOMP_FILE}" "COLUNAS_MISSING" || echo '?')" \
    "$(read_kv "${INCOMP_FILE}" "GRANTS_MISSING" || echo '?')" \
    "$(read_kv "${INCOMP_FILE}" "EXT_MISSING" || echo '?')" \
    "$(read_kv "${INCOMP_FILE}" "FUNCOES_MISSING" || echo '?')" \
    "$(read_kv "${INCOMP_FILE}" "RLS_MISSING" || echo '?')" \
    "$(read_kv "${INCOMP_FILE}" "SEQUENCIAS_MISSING" || echo '?')"
if [ -n "${MISSING_KEYS}" ]; then
    note "F veredito        : NÃO COMPROVADO (contadores ausentes/inválidos:${MISSING_KEYS})"
    finish 16 "NÃO COMPROVADO" "arquivo de incompletudes corrompido — contadores ausentes ou não numéricos:${MISSING_KEYS}"
fi
note "F incompletudes   : ${INCOMPLETUDES} (arquivo ${INCOMP_FILE})"

# F.4 — veredito final
if [ "${INCOMPLETUDES}" -eq 0 ]; then
    note "F veredito        : RECUPERÁVEL (prova completa da execução corrente)"
    printf '\nVEREDITO: RECUPERÁVEL (comprovado) — origem diagnosticada, restauração\n'
    printf 'sem erros efetivos não classificados e comparações origem×destino sem\n'
    printf 'incompletudes e sem linhas AUSENTE (evidências da execução %s).\n' "${RUN_ID}"
    printf 'Evidências em: %s\n' "${PRIVATE_DIR}"
    finish 0 "RECUPERÁVEL" "prova completa da execução corrente: origem diagnosticada; psql rc=0; zero erros não classificados; comparação origem×destino com todos os contadores numéricos e iguais a 0"
fi
note "F veredito        : NÃO COMPROVADO (há incompletudes/linhas AUSENTE)"
printf '\nVEREDITO: NÃO COMPROVADO — há incompletudes ou linhas AUSENTE não explicadas.\n'
printf 'Cada linha AUSENTE do 03 precisa de explicação documentada antes de RECUPERÁVEL.\n'
finish 16 "NÃO COMPROVADO" "restauração com incompletudes ou linhas AUSENTE não explicadas (ver ${EVID_VAL03})"
