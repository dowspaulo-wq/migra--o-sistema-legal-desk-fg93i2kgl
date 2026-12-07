#!/usr/bin/env bash
# ==============================================================================
# DPSjur — VALIDAÇÃO DE RESTAURAÇÃO · PASSO 2
# Script: docs/vps/restore-validacao/02-restaurar-limpo.sh
# Versão: v2.5.0
# v2.3.0 (0.0.720 — correção da FALHA REAL de 07/12/2026, exit 71):
#   CÓPIA BINÁRIA DIRETA — a cópia de trabalho era criada com
#   `gzip -c -d ORIGINAL | gzip -c > CÓPIA` e depois EXIGIDA byte-idêntica
#   (SHA-256) ao ORIGINAL: o gzip recompactado embute mtime/nome no cabeçalho
#   e NUNCA é byte-idêntico — o passo 02 SEMPRE abortava com 71 na execução
#   real (falha reportada por Douglas). Agora a cópia é `cp` BINÁRIO DIRETO
#   (nenhum byte transformado), para arquivo mktemp exclusivo (sem colisão),
#   com umask 077 (cópia 0600). TODAS as validações permanecem OBRIGATÓRIAS:
#   SHA-256 do original antes E depois do cp, gzip -t no original e na cópia,
#   identidade SHA-256 cópia×original (COPY_SHA_OK) — qualquer divergência
#   segue FATAL (exit 71) e o ORIGINAL jamais é escrito.
#   hash DENTRO DO CONTÊINER — após o docker cp, sha256sum RODA NO CONTÊINER
#   contra o SHA da cópia de trabalho: transferência corrompida/truncada
#   ABORTA (exit 71) antes de qualquer restore.
# v2.2.0 (0.0.718 — correções de runtime não detectáveis por bash -n):
#   trap único — havia TRÊS traps EXIT que se sobrescreviam (rm da cópia,
#   rm da rede, cleanup_on_fail): só o último ficava ativo e a cópia de
#   trabalho vazava. Agora há UM handler (on_exit) que remove a cópia, remove
#   a rede isolada se o contêiner não estiver vivo e reporta a falha.
#   cópia byte-idêntica — divergência de SHA-256 entre ORIGINAL e cópia de
#   trabalho agora é FALHA FATAL (era apenas aviso); COPY_SHA_OK vai ao
#   result-file e o 05 força NÃO COMPROVADO sem ele.
#   papéis sem heredoc/-i — o psql dos donos extras recebia SQL por stdin num
#   `docker exec` SEM -i (stdin nunca chegava) e usava :'role_name' DENTRO de
#   bloco dollar-quoted ($$…$$), onde o psql NÃO interpola variáveis: o papel
#   nunca era criado. Agora é -c com nome validado como identificador.
#   código morto removido — o primeiro .pgpass gravado via echo com
#   $SUPABASE_RESTORE_PG_PASSWORD (inexistente no contêiner) era sobrescrito
#   logo em seguida pelo .pgpass via stdin.
# v1.0.1: correção crítica — o psql agora recebe o SQL DESCOMPRIMIDO pelo stdin
# (gunzip | psql, sem -f sobre o .sql.gz) e os heredocs de psql usam docker exec -i.
# v1.1.0: guarda de endpoint Docker local (DOCKER_HOST + contexto ativo) e o
# restore usa uma CÓPIA de trabalho — o backup ORIGINAL nunca é escrito.
#
# FINALIDADE: criar um contêiner NOVO e LIMPO a partir da imagem
# supabase/postgres:15.8.1.085, preparar papéis/extensões e restaurar o dump
# .sql.gz como SUPERUSUÁRIO supabase_admin via TCP, com psql
# -v ON_ERROR_STOP=0 — modo "continuar e registrar TODOS os erros" (o objetivo
# desta validação é justamente a LISTA COMPLETA de erros, não parar no primeiro).
#
# Uso:
#   ./02-restaurar-limpo.sh CAMINHO_DO_BACKUP.sql.gz [NOME_DO_CONTAINER]  # default: dpsjur-restore-final
#   (caminho RELATIVO ou absoluto do WSL2 do usuário — SEM caminho fixo de perfil Windows)
#
#   Variáveis opcionais (export antes de chamar):
#     SUPABASE_RESTORE_OWNERS="authenticator service_role ..."  donos adicionais do dump
#     SUPABASE_RESTORE_PG_PASSWORD="senha-forte-local"          senha do supabase_admin/postgres NO CONTÊINER NOVO (local, não produção)
#     SUPABASE_RESTORE_PORT="15433"                             porta exposta no host (default 15433)
#
# GARANTIAS:
#   - NUNCA aponta para host externo, VPS ou EasyPanel: só 127.0.0.1 do contêiner
#     recém-criado (conexões psql com -h 127.0.0.1 dentro do próprio contêiner).
#   - NÃO toca nos contêineres existentes (dpsjur-restore-test,
#     dpsjur-restore-supabase): preservados. Se o nome do contêiner alvo já
#     existir, o script ABORTA — não reutiliza, não remove, não reinicia.
#   - NÃO altera credenciais, permissões ou versão de PostgreSQL de produção.
#   - Nenhum backup existente é apagado ou modificado.
#   - Sem senhas em log: a senha vai só para o .pgpass dentro do contêiner.
#
# ⚠ NÃO VALIDADO: este script NÃO foi executado e NÃO passou por `bash -n` nem
# por ShellCheck — esta plataforma não tem Bash/Docker. Executar e validar no
# WSL2 de Douglas antes de confiar no resultado. A restauração SÓ é declarada
# validada após a execução real e o passo 03.
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail
umask 077

readonly SCRIPT_NAME="02-restaurar-limpo.sh"
# v2.5.0 (0.0.722 — pendência do usuário): a integridade DENTRO do contêiner
#   ganhou código PRÓPRIO (exit 74 — o 72 já é a falha de criação da rede
#   isolada, e reutilizá-lo deixaria as causas indistinguíveis):
#   - sha256sum INDETERMINADO dentro do contêiner (comando ausente/falho, hash
#     vazio) = FALHA FATAL (exit 74), não um falso "OK";
#   - DIVERGÊNCIA do SHA dentro do contêiner = exit 74 (antes 71);
#   - gzip -t dentro do contêiner agora é EXPLÍCITO: antes uma falha morria com
#     exit genérico 1 (errexit), sem result-file e sem código próprio;
#   - os três caminhos fatais desta etapa gravam COPY_SHA_OK=0 no result-file
#     (writer único write_res_failure) — COPY_SHA_OK só vira 1 com a identidade
#     comprovada dentro E fora do contêiner.
# v2.4.0 (0.0.720 — pendência do usuário): COPY_SHA_OK só vale 1 com a prova
# DENTRO do contêiner também confirmada (antes era marcado 1 logo após a cópia
# de trabalho, antes do docker cp); a checagem interna compara explicitamente
# com o SHA-256 da CÓPIA DE TRABALHO (não só do original) e, em divergência,
# grava COPY_SHA_OK=0 no result-file antes de abortar (exit 71).
# v2.2.0 (0.0.718): correções de runtime não detectáveis por bash -n:
#   - trap ÚNICO e consistente (havia 3 traps EXIT que se sobrescreviam — só o
#     último ficava ativo; a cópia de trabalho vazava e a rede órfã podia ficar);
#   - cópia de trabalho byte-idêntica: SHA-256 original×cópia comparado e
#     DIVERGÊNCIA = FALHA FATAL (era apenas aviso — copy_sha_ok vai ao result-file);
#   - psql de papéis extras SEM -i nem stdin: chamada interativa com docker exec
#     sem -i quebra execução automatizada; agora é -c com identificador validado.
readonly SCRIPT_VERSION="v2.5.0"
readonly IMAGE="supabase/postgres:15.8.1.085"
readonly DEFAULT_CONTAINER="dpsjur-restore-final"
readonly HOST_PORT="${SUPABASE_RESTORE_PORT:-15433}"
readonly PG_USER="supabase_admin"
readonly PG_DB="postgres"
readonly PG_PASSWORD="${SUPABASE_RESTORE_PG_PASSWORD:-restore-local-only-NAO-producao}"

# Donos adicionais detectados no dump (passo 01 imprime a lista). supabase_admin
# e postgres são criados sempre; aqui vêm os demais (idempotente no passo prepare).
OWNERS_EXTRA="${SUPABASE_RESTORE_OWNERS:-}"

# v2.1.0 — vínculo com a execução corrente: --run-id compõe o nome do LOG e o
# resumo classificado vai para --result-file (caminho explícito, lido pelo 05).
RUN_ID=""
RES_FILE=""

usage() {
    printf 'Uso: %s CAMINHO_DO_BACKUP.sql.gz [NOME_DO_CONTAINER] [--run-id ID] [--out DIR] [--result-file ARQ]\n' "${SCRIPT_NAME}"
    printf '\nCria contêiner NOVO (%s) e restaura como supabase_admin com ON_ERROR_STOP=0.\n' "${DEFAULT_CONTAINER}"
    printf 'Não toca em contêineres existentes, VPS ou produção.\n'
    printf '\nOpções:\n'
    printf '  --run-id ID        identificador exclusivo da execução (compõe o nome do log)\n'
    printf '  --out DIRETORIO    onde gravar log (default: ao lado do backup)\n'
    printf '  --result-file ARQ  grava nele LOG=…, PSQL_RC=…, ERROS_TOTAL=…,\n'
    printf '                     ERROS_AMBIENTAIS=…, ERROS_NAO_CLASSIFICADAS=…,\n'
    printf '                     COPY_SHA_OK=…, COPY_SHA=… (lido pelo 05).\n'
    printf '                     COPY_SHA_OK=1 só após SHA-256 conferido DENTRO do\n'
    printf '                     contêiner; divergência/indeterminação grava 0 e\n'
    printf '                     aborta (exit 74)\n'
}

BACKUP_FILE=""
CONTAINER="${DEFAULT_CONTAINER}"
OUT_DIR_OPT=""

while [ $# -gt 0 ]; do
    case "$1" in
        --run-id) shift; RUN_ID="${1:?--run-id requer um identificador}" ;;
        --out) shift; OUT_DIR_OPT="${1:?--out requer um diretório}" ;;
        --result-file) shift; RES_FILE="${1:?--result-file requer um caminho}" ;;
        --help|-h) usage; exit 0 ;;
        -*)        printf 'Argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 64 ;;
        *)
            if [ -z "${BACKUP_FILE}" ]; then
                BACKUP_FILE="$1"
            elif [ -z "${CONTAINER}" ] || [ "${CONTAINER}" = "${DEFAULT_CONTAINER}" ]; then
                CONTAINER="$1"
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
if [ ! -f "${BACKUP_FILE}" ]; then
    printf 'ERRO: arquivo não encontrado: %s\n' "${BACKUP_FILE}" >&2
    exit 66
fi
# run-id: quando informado, valida formato seguro para compor nomes de arquivo
if [ -n "${RUN_ID}" ]; then
    case "${RUN_ID}" in
        ''|*[!A-Za-z0-9_-]*) printf 'ERRO: run-id inválido (use [A-Za-z0-9_-]): %s\n' "${RUN_ID}" >&2; exit 64 ;;
    esac
fi

# ------------------------------------------------------------------------------
# v2.2.0 — TRAP ÚNICO DE SAÍDA: havia TRÊS traps EXIT (rm da cópia de trabalho,
# rm da rede e cleanup_on_fail) que se SOBRESCREVEM entre si — em bash só o
# último trap fica ativo, e a cópia de trabalho vazava em qualquer saída.
# Um único handler gerencia tudo, em qualquer caminho de saída.
# ------------------------------------------------------------------------------
WORK_COPY=""
NET_NAME=""
COPY_SHA=""
COPY_SHA_OK="0"
LOG_FILE=""

on_exit() {
    rc=$?
    # 1. cópia de trabalho: removida SEMPRE (o ORIGINAL nunca é tocado)
    if [ -n "${WORK_COPY}" ] && [ -f "${WORK_COPY}" ]; then
        rm -f "${WORK_COPY}" 2>/dev/null || true
    fi
    # 2. rede isolada: removida se o contêiner não estiver vivo
    #    (o passo 03 precisa da rede enquanto o contêiner existir)
    if [ -n "${NET_NAME}" ]; then
        if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -Fxq "${CONTAINER}"; then
            docker network rm "${NET_NAME}" >/dev/null 2>&1 || true
        fi
    fi
    # 3. relato de falha (exceto saída limpa)
    if [ "${rc}" -ne 0 ]; then
        printf '\n[FALHA] %s terminou com código %s — a restauração NÃO foi validada.\n' "${SCRIPT_NAME}" "${rc}" >&2
        if [ -n "${LOG_FILE}" ]; then
            printf 'Log: %s\n' "${LOG_FILE}" >&2
        fi
        if [ "${COPY_SHA_OK}" != "1" ]; then
            printf 'A cópia de trabalho não foi validada (SHA-256) — nenhuma prova de restauração desta execução.\n' >&2
        fi
    fi
    exit "${rc}"
}
trap on_exit EXIT

# ------------------------------------------------------------------------------
# v2.5.0 — writer ÚNICO do result-file de FALHA de integridade da etapa de
# transferência para o contêiner (sha indeterminado, SHA divergente, gzip -t
# falho): grava COPY_SHA_OK=0 e o SHA da cópia de trabalho. Chamado ANTES de
# cada exit 74 desta etapa; exige LOG_FILE já definido.
# ------------------------------------------------------------------------------
write_res_failure() {
    [ -n "${RES_FILE}" ] || return 0
    {
        printf 'LOG=%s\n' "${LOG_FILE}"
        printf 'PSQL_RC=\n'
        printf 'ERROS_TOTAL=\n'
        printf 'ERROS_AMBIENTAIS=\n'
        printf 'ERROS_NAO_CLASSIFICADAS=\n'
        printf 'COPY_SHA_OK=0\n'
        printf 'COPY_SHA=%s\n' "${COPY_FINAL_SHA}"
    } > "${RES_FILE}" 2>/dev/null || true
    chmod 600 "${RES_FILE}" 2>/dev/null || true
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || { printf 'ERRO: comando obrigatório ausente: %s\n' "$1" >&2; exit 69; }
}
require_cmd docker
require_cmd gzip

# ------------------------------------------------------------------------------
# Proteção 0 (fix 8): endpoint do Docker deve estar na LISTA FIXA de endpoints
# locais autorizados (lib-guardas.sh). Nada de tcp:// 127.0.0.1, ssh://, etc.
# ------------------------------------------------------------------------------
# shellcheck disable=SC1091
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib-guardas.sh"
DOCKER_EP="$(docker_guard)"
printf 'Guarda Docker: endpoint autorizado = %s\n' "${DOCKER_EP}"

# ------------------------------------------------------------------------------
# Proteção 0-b: nunca escrever no backup ORIGINAL — o restore usa uma CÓPIA de
# trabalho em ARQUIVO TEMPORÁRIO EXCLUSIVO (mktemp) publicado só após validação
# (gzip -t + SHA-256 conferido) — fix 4. O arquivo fica no diretório privado
# FORA do Git (fix 2): se o backup informado estiver dentro do repo, o log e a
# cópia vão para ~/dpsjur-auditoria (nada sensível na árvore versionada).
# ------------------------------------------------------------------------------
BACKUP_ABS="$(cd "$(dirname "${BACKUP_FILE}")" && pwd)/$(basename "${BACKUP_FILE}")"
STAMP="$(date +%Y-%m-%d_%H%M%S)"
if [ -n "${OUT_DIR_OPT}" ]; then
    # v2.1.1: --out agora é HONRADO (antes era parseado e ignorado — o 05 passa
    # --out "${PRIVATE_DIR}/logs", e o log/cópia iam parar em outro lugar).
    OUT_DIR="${OUT_DIR_OPT}"
    mkdir -p "${OUT_DIR}"
elif git -C "${BACKUP_ABS}" rev-parse --show-toplevel >/dev/null 2>&1 \
    || (cd "$(dirname "${BACKUP_ABS}")" && git rev-parse --show-toplevel) >/dev/null 2>&1; then
    PRIVATE_OUT="$(ensure_private_dir "${HOME}/dpsjur-auditoria")"
    OUT_DIR="${PRIVATE_OUT}/logs"
    mkdir -p "${OUT_DIR}"
    printf 'AVISO: o backup informado está dentro do repositório Git — log e cópia de\ntrabalho irão para %s (nada sensível na árvore versionada).\n' "${OUT_DIR}" >&2
else
    OUT_DIR="$(dirname "${BACKUP_ABS}")"
fi
mkdir -p "${OUT_DIR}"
chmod 700 "${OUT_DIR}" 2>/dev/null || true
WORK_COPY="$(mktemp "${OUT_DIR}/.restore-copy-${STAMP}-XXXXXX.sql.gz")"
# v2.3.0 — gzip -t no ORIGINAL antes da cópia (prova de integridade do original).
gzip -t "${BACKUP_ABS}" || { printf 'ERRO: ORIGINAL (%s) falhou em gzip -t antes da cópia — abortando (o ORIGINAL não foi alterado).\n' "${BACKUP_ABS}" >&2; exit 71; }
COPY_SHA="$(sha256sum "${BACKUP_ABS}" | awk '{print $1}')"
printf 'Copiando backup para cópia de trabalho com cp BINÁRIO DIRETO (o ORIGINAL não é tocado; nenhum byte é transformado)...\n'
# v2.3.0: cp binário direto — NÃO descompacta/recompacta (o gzip recompactado
# embute mtime/nome no cabeçalho e NUNCA é byte-idêntico: foi a causa real do
# exit 71 de 07/12/2026). Destino mktemp exclusivo; umask 077 ⇒ cópia 0600.
if ! cp -- "${BACKUP_ABS}" "${WORK_COPY}"; then
    printf 'ERRO: falha ao copiar (cp) o original para a cópia de trabalho — o ORIGINAL não foi alterado.\n' >&2
    exit 71
fi
chmod 600 "${WORK_COPY}" 2>/dev/null || true
COPY_SHA2="$(sha256sum "${BACKUP_ABS}" | awk '{print $1}')"
[ "${COPY_SHA}" = "${COPY_SHA2}" ] || { printf 'ERRO: SHA-256 do ORIGINAL mudou durante a cópia (%s -> %s) — abortando.\n' "${COPY_SHA}" "${COPY_SHA2}" >&2; exit 71; }
gzip -t "${WORK_COPY}" || { printf 'ERRO: cópia de trabalho falhou em gzip -t — abortando (o ORIGINAL não foi alterado).\n' >&2; exit 71; }
# v2.2.0: a cópia de trabalho deve ser BYTE-IDÊNTICA ao ORIGINAL — divergência
# de SHA-256 é FALHA FATAL (antes era apenas aviso e o restore seguia com uma
# cópia corrompida, invalidando toda a auditoria).
COPY_FINAL_SHA="$(sha256sum "${WORK_COPY}" | awk '{print $1}')"
if [ "${COPY_FINAL_SHA}" != "${COPY_SHA}" ]; then
    printf 'ERRO FATAL: SHA-256 da cópia de trabalho diverge do ORIGINAL (%s vs %s) — cópia NÃO é byte-idêntica; abortando (o ORIGINAL não foi alterado).\n' "${COPY_FINAL_SHA}" "${COPY_SHA}" >&2
    rm -f "${WORK_COPY}" 2>/dev/null || true
    exit 71
fi
# v2.4.0: COPY_SHA_OK continua 0 aqui — só vira 1 APÓS a prova de integridade
# DENTRO do contêiner (abaixo), como exige o orquestrador (05).
BACKUP_FILE="${WORK_COPY}"
printf 'Cópia de trabalho: %s (byte-idêntica ao ORIGINAL)\n' "${WORK_COPY}"
printf 'SHA-256 original: %s (inalterado)\n\n' "${COPY_SHA}"
# v2.1.0: o log da restauração leva o RUN_ID (quando informado) no nome —
# nenhum artefato desta execução colide com, ou é confundido por, outra execução.
if [ -n "${RUN_ID}" ]; then
    LOG_FILE="${OUT_DIR}/restauracao-${CONTAINER}-run-${RUN_ID}.log"
else
    LOG_FILE="${OUT_DIR}/restauracao-${CONTAINER}-${STAMP}.log"
fi

printf '=================================================================\n'
printf 'RESTAURAÇÃO LIMPA — %s %s\n' "${SCRIPT_NAME}" "${SCRIPT_VERSION}"
printf 'Backup      : %s (cópia de trabalho; ORIGINAL intacto em %s)\n' "${BACKUP_FILE}" "${BACKUP_ABS}"
printf 'Contêiner   : %s (NOVO — aborta se já existir)\n' "${CONTAINER}"
printf 'Imagem      : %s\n' "${IMAGE}"
printf 'Porta host  : %s (apenas 127.0.0.1 local; nada externo)\n' "${HOST_PORT}"
printf 'Log         : %s\n' "${LOG_FILE}"
printf '=================================================================\n'

# ------------------------------------------------------------------------------
# Proteção 1: contêiner alvo deve ser NOVO. Nada de reutilizar/remove.
# ------------------------------------------------------------------------------
if docker ps -a --format '{{.Names}}' | grep -Fxq "${CONTAINER}"; then
    printf 'ERRO: já existe um contêiner chamado "%s".\n' "${CONTAINER}" >&2
    printf 'Este script NÃO reutiliza nem remove contêineres (os existentes\n' >&2
    printf 'dpsjur-restore-test e dpsjur-restore-supabase devem ser preservados).\n' >&2
    printf 'Escolha outro nome, ex.: dpsjur-restore-final-2\n' >&2
    exit 73
fi

# ------------------------------------------------------------------------------
# Proteção 2: nunca apontar para host externo/VPS. A porta fica vinculada a
# 127.0.0.1 e TODAS as conexões psql são internas ao contêiner (-h 127.0.0.1).
# ------------------------------------------------------------------------------
# fix 11: rede interna ISOLADA (criada ANTES do contêiner; equivalente a
# "docker network sem saída"), sem --network bridge: a porta fica vinculada
# a 127.0.0.1 e TODAS as conexões psql são internas ao contêiner
# (-h 127.0.0.1). O contêiner não precisa de internet para restaurar.
NET_NAME="dpsjur-restore-net-${STAMP}"
if ! docker network create --internal "${NET_NAME}" >/dev/null 2>&1; then
    printf 'ERRO: não foi possível criar a rede interna isolada %s — abortando (o restore EXIGE rede sem saída; fix 11).\n' "${NET_NAME}" >&2
    exit 72
fi
# (limpeza da rede é responsabilidade do trap ÚNICO on_exit)

docker_run() {
    docker run -d \
        --name "${CONTAINER}" \
        --network "${NET_NAME}" \
        --publish "127.0.0.1:${HOST_PORT}:5432" \
        --env "POSTGRES_USER=postgres" \
        --env "POSTGRES_DB=${PG_DB}" \
        "${IMAGE}"
}

printf '\n[1/6] Criando contêiner novo "%s"...\n' "${CONTAINER}"
docker_run > /dev/null

printf '[2/6] Aguardando PostgreSQL aceitar conexões (até 120s)...\n'
pg_ready() {
    docker exec "${CONTAINER}" psql -h 127.0.0.1 -U postgres -d postgres -tAc 'SELECT 1' >/dev/null 2>&1
}
READY=0
for _ in $(seq 1 60); do
    if pg_ready; then READY=1; break; fi
    sleep 2
done
if [ "${READY}" -ne 1 ]; then
    printf 'ERRO: PostgreSQL não ficou pronto em 120s. Ver logs: docker logs %s\n' "${CONTAINER}" >&2
    exit 70
fi
printf '      PostgreSQL pronto.\n'

printf '[3/6] Preparando papéis e extensões (idempotente)...\n'
# Papel principal: supabase_admin SUPERUSUÁRIO (comprovado que é ele quem possui
# o event trigger pgrst_drop_watch na origem — restaurar como postgres falha com
# "must be owner of event trigger pgrst_drop_watch").
docker exec -i "${CONTAINER}" psql -h 127.0.0.1 -U postgres -d postgres -v ON_ERROR_STOP=0 <<SQL
-- Papéis donos (idempotente)
DO \$\$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'supabase_admin') THEN
    CREATE ROLE supabase_admin LOGIN SUPERUSER PASSWORD '${PG_PASSWORD}';
  ELSE
    ALTER ROLE supabase_admin WITH LOGIN SUPERUSER;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'postgres') THEN
    CREATE ROLE postgres LOGIN SUPERUSER;
  END IF;
END
\$\$;
SQL

# Donos adicionais detectados no passo 01 (lista separada por espaço).
# v2.2.0: a versão anterior era uma chamada INTERATIVA quebrada — `docker exec`
# sem -i com heredoc por stdin (o SQL nunca chegava ao psql) e :'role_name'
# dentro de dollar-quoting (o psql não interpola variáveis dentro de $$…$$).
# Agora é -c com o nome validado como identificador [a-z_][a-z0-9_]* (o mesmo
# padrão que o 01 extrai do dump) e interpolado no bash via %I no SQL.
for ROLE_NAME in ${OWNERS_EXTRA}; do
    case "${ROLE_NAME}" in
        [a-zA-Z_][a-zA-Z0-9_]*) ;;
        *) printf 'ERRO: nome de papel inválido em SUPABASE_RESTORE_OWNERS: %s — abortando.\n' "${ROLE_NAME}" >&2; exit 64 ;;
    esac
    printf '      criando papel dono (se ausente): %s\n' "${ROLE_NAME}"
    if ! docker exec "${CONTAINER}" psql -h 127.0.0.1 -U postgres -d postgres -v ON_ERROR_STOP=0 \
        -c "DO \$\$ BEGIN
              IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${ROLE_NAME}') THEN
                EXECUTE format('CREATE ROLE %I LOGIN', '${ROLE_NAME}');
              END IF;
            END \$\$;"; then
        printf 'ERRO: falha ao criar papel dono %s — veja o log.\n' "${ROLE_NAME}" >&2
        exit 71
    fi
done

# Extensões frequentemente exigidas por dumps Supabase (idempotente; pg_net é a
# que faltou na Tentativa 1). ON_ERROR_STOP=0: erro aqui não aborta — fica no log.
docker exec -i "${CONTAINER}" psql -h 127.0.0.1 -U postgres -d postgres -v ON_ERROR_STOP=0 <<'SQL'
CREATE EXTENSION IF NOT EXISTS pgcrypto;
-- fix 11: pg_net NÃO é criado aqui — bloqueado explicitamente no restore
-- (a rede do contêiner é isolada e o pg_net só faria conexões de saída).
CREATE EXTENSION IF NOT EXISTS pgjwt;
CREATE EXTENSION IF NOT EXISTS pgsodium;
SQL

printf '[4/6] Copiando a CÓPIA de trabalho do .sql.gz para dentro do contêiner (/tmp/backup.sql.gz)...\n'
# v2.5.0: o docker cp também é explícito — sem isso, uma falha da transferência
# morria com exit genérico 1 (errexit), sem result-file e sem código próprio.
if ! docker cp "${BACKUP_FILE}" "${CONTAINER}:/tmp/backup.sql.gz"; then
    printf 'ERRO FATAL: docker cp falhou ao transferir a cópia de trabalho para o contêiner — abortando antes do restore (o ORIGINAL não foi alterado).\n' >&2
    write_res_failure
    exit 74
fi
# v2.3.0: prova de integridade DENTRO do contêiner — o hash é calculado NO
# contêiner e confrontado com o SHA da cópia de trabalho: transferência
# corrompida/truncada (docker cp) aborta ANTES de qualquer restore.
# v2.4.0: o SHA calculado NO contêiner é confrontado com o SHA-256 da CÓPIA DE
# TRABALHO (COPY_FINAL_SHA) — a prova é da TRANSFERÊNCIA para dentro do
# contêiner, não só da cópia local.
# v2.5.0: divergência OU INDETERMINAÇÃO (sha256sum ausente/falho dentro do
# contêiner, hash vazio) = FALHA FATAL com código PRÓPRIO (exit 74) e
# COPY_SHA_OK=0 no result-file; gzip -t dentro do contêiner é explícito (antes
# morria com exit genérico 1). COPY_SHA_OK só vira 1 com a identidade
# comprovada dentro E fora do contêiner.
CONTAINER_SHA="$(docker exec "${CONTAINER}" sha256sum /tmp/backup.sql.gz 2>/dev/null | awk '{print $1}')" || true
if [ -z "${CONTAINER_SHA}" ]; then
    printf 'ERRO FATAL: sha256sum DENTRO do contêiner não produziu hash (comando ausente ou falhou) — integridade da transferência INDETERMINADA; abortando antes do restore (o ORIGINAL não foi alterado).\n' >&2
    write_res_failure
    exit 74
fi
if [ "${CONTAINER_SHA}" != "${COPY_FINAL_SHA}" ]; then
    printf 'ERRO FATAL: SHA-256 do backup DENTRO do contêiner diverge da cópia de trabalho (%s vs %s) — transferência corrompida; abortando antes do restore (o ORIGINAL não foi alterado).\n' "${CONTAINER_SHA}" "${COPY_FINAL_SHA}" >&2
    write_res_failure
    exit 74
fi
if ! docker exec "${CONTAINER}" gzip -t /tmp/backup.sql.gz; then
    printf 'ERRO FATAL: gzip -t do backup DENTRO do contêiner falhou — arquivo truncado/corrompido na transferência; abortando antes do restore (o ORIGINAL não foi alterado).\n' >&2
    write_res_failure
    exit 74
fi
COPY_SHA_OK="1"
printf '      integridade gzip + SHA-256 dentro do contêiner: OK (idêntico à cópia de trabalho).\n'

printf '[5/6] Restaurando como supabase_admin (ON_ERROR_STOP=0 — registra TODOS os erros)...\n'
# fix 11: o pg_net não é necessário no restore e é explicitamente bloqueado:
# o preparo [3/6] NÃO cria pg_net; e o SQL do dump que o menciona é neutralizado
# a seguir (CREATE EXTENSION pg_net → aviso no log).
# TODAS as conexões são internas ao contêiner (-h 127.0.0.1). Nenhuma conexão
# sai da máquina local; nenhuma credencial aparece no log.
# v2.2.0 (código morto removido): antes havia AQUI um .pgpass gravado via echo
# com $SUPABASE_RESTORE_PG_PASSWORD — variável que NÃO existe dentro do
# contêiner (gerava linha "127.0.0.1:5432:*:supabase_admin:" vazia) e era
# sobrescrito logo em seguida. O .pgpass válido é gravado UMA VEZ, via stdin.
# A senha não pode entrar por variável visível em docker inspect: gravamos o
# .pgpass via stdin (sem eco no log) e removemos ao final.
docker exec -i "${CONTAINER}" bash -c 'cat > /tmp/.pgpass-restore && chmod 600 /tmp/.pgpass-restore' <<PGPASS
127.0.0.1:5432:*:${PG_USER}:${PG_PASSWORD}
PGPASS

# Restauração: psql -v ON_ERROR_STOP=0 (continua e registra todos os erros).
# Saída completa em LOG_FILE; erros também resumidos ao final.
# fix 11: CREATE EXTENSION ... pg_net no dump é neutralizado (aviso no log em
# vez de tentativa de criação) — o contêiner não precisa de pg_net nem de rede.
set +o errexit
# O .sql.gz é DESCOMPRIMIDO pelo gunzip e o SQL alimentado ao psql pelo stdin
# (sem -f sobre o .sql.gz). PSQL_RC captura o código do fim do pipeline (psql).
# fix 11: toda linha do dump que menciona pg_net (CREATE EXTENSION, \i de
# migração do pg_net, etc.) é neutralizada; sem isso o restore tentaria criar
# a extensão e/ou disparar conexões de saída.
docker exec "${CONTAINER}" bash -lc \
  'gunzip -c /tmp/backup.sql.gz \
   | sed -E "s/^CREATE EXTENSION( IF NOT EXISTS)? pg_net.*/-- [pg_net bloqueado no restore — fix 11] &/" \
   | sed -E "s/^\\\\i .*pg_net.*/-- [pg_net bloqueado no restore — fix 11] &/" \
   | PGPASSFILE=/tmp/.pgpass-restore psql -h 127.0.0.1 -p 5432 -U supabase_admin -d postgres -v ON_ERROR_STOP=0' \
  > "${LOG_FILE}" 2>&1
PSQL_RC=$?
set -o errexit
printf '      pg_net: bloqueado explicitamente no restore (fix 11).\n'

printf '      psql terminou com código %s (com ON_ERROR_STOP=0, verifique os erros no log).\n' "${PSQL_RC}"

printf '[6/6] Resumo de erros registrados:\n'
ERROR_COUNT="$(grep -cE '^(psql:|ERRO|ERROR)' "${LOG_FILE}" || true)"
printf '      linhas de erro no log: %s\n' "${ERROR_COUNT}"
# fix 7: NÃO imprimir mensagens SQL brutas no resumo — o log completo fica em
# LOG_FILE (no diretório privado) para inspeção humana; o resumo do console
# leva só contagens e nomes de etapa.
printf '      (mensagens de erro completas ficam só no log, sem eco no console)\n'

# ------------------------------------------------------------------------------
# v2.1.0 — CLASSIFICAÇÃO DOS ERROS EFETIVOS (o psql roda com ON_ERROR_STOP=0 e
# RETORNA 0 MESMO COM ERROS: o código de saída sozinho NÃO prova restauração
# limpa). Cada linha de erro é classificada pela lib (classify_error), e os
# CONTADORES vão para --result-file, consumido pelo 05 no veredito:
#   ERROS_TOTAL, ERROS_AMBIENTAIS, ERROS_NAO_CLASSIFICADAS (e LOG=, PSQL_RC=).
# Só a CAUSA CLASSIFICADA sai no console/result-file — nunca a mensagem SQL
# bruta, valores de registros ou credenciais (fix 7).
# ------------------------------------------------------------------------------
if [ ! -s "${LOG_FILE}" ]; then
    printf 'ERRO: o log da restauração está ausente ou vazio (%s) — sem prova, abortando.\n' "${LOG_FILE}" >&2
    exit 71
fi
ERROS_TOTAL=0
ERROS_AMB=0
ERROS_NCL=0
while IFS= read -r ERR_LINE; do
    ERROS_TOTAL=$((ERROS_TOTAL + 1))
    CAUSE="$(classify_error "${ERR_LINE}" || true)"
    if [ -n "${CAUSE}" ]; then
        ERROS_AMB=$((ERROS_AMB + 1))
    else
        ERROS_NCL=$((ERROS_NCL + 1))
        printf '      erro NÃO CLASSIFICADO #%s (causa indevida/SQLSTATE no log; só a contagem vai ao relatório)\n' "${ERROS_NCL}"
    fi
done < <(grep -E '^(psql:|ERRO|ERROR)' "${LOG_FILE}" || true)
printf '      erros: total=%s ambientais(classificados)=%s não classificados=%s\n' "${ERROS_TOTAL}" "${ERROS_AMB}" "${ERROS_NCL}"

# v2.1.0: result-file EXPLÍCITO (lido pelo 05 no passo F) — LOG, PSQL_RC e
# contadores classificados. Sem este arquivo legível, o 05 NUNCA dá veredito
# positivo (evidência ausente/inválida = NÃO COMPROVADO).
if [ -n "${RES_FILE}" ]; then
    {
        printf 'LOG=%s\n' "${LOG_FILE}"
        printf 'PSQL_RC=%s\n' "${PSQL_RC}"
        printf 'ERROS_TOTAL=%s\n' "${ERROS_TOTAL}"
        printf 'ERROS_AMBIENTAIS=%s\n' "${ERROS_AMB}"
        printf 'ERROS_NAO_CLASSIFICADAS=%s\n' "${ERROS_NCL}"
        # v2.2.0: prova de que a cópia de trabalho restaurada é byte-idêntica ao
        # ORIGINAL (SHA-256 conferido). O 05 EXIGE COPY_SHA_OK=1 — ausência ou
        # outro valor força NÃO COMPROVADO.
        printf 'COPY_SHA_OK=%s\n' "${COPY_SHA_OK}"
        printf 'COPY_SHA=%s\n' "${COPY_FINAL_SHA}"
    } > "${RES_FILE}"
    chmod 600 "${RES_FILE}" 2>/dev/null || true
    printf '      resumo classificado gravado em: %s\n' "${RES_FILE}"
fi

# Remover .pgpass interno e o dump copiado (higiene; dump original no host intacto)
docker exec "${CONTAINER}" rm -f /tmp/.pgpass-restore >/dev/null 2>&1 || true
# NOTA: /tmp/backup.sql.gz é mantido dentro do contêiner para o passo 03 poder
# comparar "exigido pelo dump" vs "instalado", se necessário.
# fix 11/v2.2.0: higiene da rede isolada é responsabilidade do trap ÚNICO
# on_exit (remove se o contêiner não estiver vivo; mantém para o passo 03 se estiver).
if docker ps --format '{{.Names}}' | grep -Fxq "${CONTAINER}"; then
    printf 'Contêiner %s preservado para o passo 03 (rede %s mantida enquanto ele viver).\n' "${CONTAINER}" "${NET_NAME}"
else
    printf 'Rede isolada %s removida (contêiner não existe mais).\n' "${NET_NAME}"
    docker network rm "${NET_NAME}" >/dev/null 2>&1 || true
fi

printf '\n=================================================================\n'
printf 'RESTAURAÇÃO FINALIZADA (código psql: %s).\n' "${PSQL_RC}"
printf 'Contêiner      : %s (preservado para o passo 03)\n' "${CONTAINER}"
printf 'Log completo   : %s\n' "${LOG_FILE}"
printf 'Erros no log   : %s (total=%s ambientais=%s não classificados=%s)\n' "${ERROR_COUNT}" "${ERROS_TOTAL}" "${ERROS_AMB}" "${ERROS_NCL}"
printf 'Execução (run) : %s\n' "${RUN_ID:-não informado}"
printf 'Próximo passo  : ./03-validar-restauracao.sh %s\n' "${CONTAINER}"
printf 'Rede isolada   : %s (contêiner sem saída para a internet; fix 11)\n' "${NET_NAME}"
printf 'pg_net         : bloqueado explicitamente no restore (fix 11)\n'
printf '=================================================================\n'
printf 'A restauração SÓ será "validada" após a execução real e o relatório do passo 03.\n'
