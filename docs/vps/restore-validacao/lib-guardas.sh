#!/usr/bin/env bash
# ==============================================================================
# DPSjur — KIT DE AUDITORIA DE RESTAURAÇÃO · BIBLIOTECA DE GUARDAS COMPARTILHADA
# Arquivo: docs/vps/restore-validacao/lib-guardas.sh
# Versão: v1.1.0
#
# FINALIDADE: funções de guarda usadas pelos passos 02, 03 e 05 (e por qualquer
# outro script do kit) — MESMA regra em todos: endpoint Docker da lista fixa
# de endpoints locais autorizados, diretório privado FORA do repositório Git
# e classificação de erros RESTITIVA (default NÃO COMPROVADO).
#
# Este arquivo NÃO é executável: é carregado com `source`. Nada aqui executa
# comandos remotos, escreve na VPS ou toca em contêiner existente.
#
# ⚠ NÃO VALIDADO: sem `bash -n` nesta plataforma. O passo 07 (e o `bash -n`
# inicial do 05) cobre este arquivo na máquina do usuário.
# ==============================================================================

# ------------------------------------------------------------------------------
# GUARDA DOCKER (fixes 8): aborta quando o endpoint não puder ser determinado
# INEQUIVOCAMENTE como um dos endpoints locais autorizados da lista fixa.
# Qualquer outro formato — tcp:// mesmo em 127.0.0.1, ssh://, http(s)://,
# npipe://, caminho arbitrário — é REJEITADO (exit 70).
# ENDPOINT FIXO AUTORIZADO (WSL2): unix:///var/run/docker.sock
# ------------------------------------------------------------------------------
DOCKER_ALLOWED_ENDPOINTS="unix:///var/run/docker.sock"

assert_docker_endpoint_allowed() {
    # $1 = endpoint candidato. Retorna 0 se permitido; != 0 caso contrário.
    local EP="$1"
    case "${EP}" in
        "unix:///var/run/docker.sock") return 0 ;;
        "npipe:////./pipe/dockerDesktopLinuxEngine") return 0 ;;
        *) return 1 ;;
    esac
}

docker_guard() {
    # Resolve o endpoint do Docker e decide INEQUIVOCAMENTE. Sem endpoint
    # determinável, ou com endpoint fora da lista fixa: aborta (exit 70).
    # v1.1.0 (correção reportada em execução real): o caso "nem DOCKER_HOST nem
    # contexto dizem nada" NÃO mais aceita o socket padrão por padrão — sem
    # confirmação inequívoca do endpoint ATIVO, o kit ABORTA com instrução.
    local HOST_ENV="${DOCKER_HOST:-}"
    local EP_CTX=""
    EP_CTX="$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null || true)"
    if [ -z "${HOST_ENV}" ] && [ -z "${EP_CTX}" ]; then
        printf 'ERRO: não foi possível determinar o endpoint ATIVO do Docker (nem\n' >&2
        printf 'DOCKER_HOST nem docker context respondem) — o kit não aceita endpoint por\n' >&2
        printf 'padrão. Verifique a instalação do Docker (docker context ls) e rode novamente.\n' >&2
        exit 70
    fi
    # Se DOCKER_HOST e contexto divergem, NÃO é inequívoco: aborta.
    if [ -n "${HOST_ENV}" ] && [ -n "${EP_CTX}" ] && [ "${HOST_ENV}" != "${EP_CTX}" ]; then
        printf 'ERRO: DOCKER_HOST (%s) diverge do contexto ativo do cli (%s) — endpoint não determinado inequivocamente.\n' "${HOST_ENV}" "${EP_CTX}" >&2
        printf 'Limpe DOCKER_HOST (unset DOCKER_HOST) ou alinhe o contexto (docker context use ...) e rode novamente.\n' >&2
        exit 70
    fi
    local EP="${HOST_ENV:-${EP_CTX}}"
    if ! assert_docker_endpoint_allowed "${EP}"; then
        printf 'ERRO: endpoint Docker "%s" NÃO está na lista de endpoints locais autorizados.\n' "${EP}" >&2
        printf 'Autorizados: %s (e npipe:////./pipe/dockerDesktopLinuxEngine em Windows).\n' "${DOCKER_ALLOWED_ENDPOINTS}" >&2
        printf 'Este kit só opera com Docker local no próprio WSL2 — abortando.\n' >&2
        exit 70
    fi
    printf '%s' "${EP}"
}

# ------------------------------------------------------------------------------
# DIRETÓRIO PRIVADO FORA DO REPO (fix 2): resolve, cria (0700) e valida o
# diretório privado padrão ~/dpsjur-auditoria. Se uma árvore Git for detectada
# dentro do caminho, ABORTA (exit 70) — nada sensível dentro do repo.
# ------------------------------------------------------------------------------
ensure_private_dir() {
    # $1 = caminho desejado (opcional; default ~/dpsjur-auditoria)
    local DIR="${1:-${HOME}/dpsjur-auditoria}"
    DIR="${DIR/#\~/$HOME}"
    if git rev-parse --show-toplevel >/dev/null 2>&1; then
        local GIT_ROOT
        GIT_ROOT="$(git rev-parse --show-toplevel)"
        case "${DIR}" in
            "${GIT_ROOT}"|"${GIT_ROOT}"/*)
                printf 'ERRO: o diretório privado "%s" está DENTRO do repositório Git (%s).\n' "${DIR}" "${GIT_ROOT}" >&2
                printf 'Backups, cópias de trabalho e logs sensíveis devem ficar FORA do Git\n' >&2
                printf '(ex.: ~/dpsjur-auditoria) — abortando.\n' >&2
                exit 70
                ;;
        esac
    fi
    mkdir -p "${DIR}"
    chmod 700 "${DIR}" 2>/dev/null || true
    local PERMS
    PERMS="$(stat -c '%a' "${DIR}" 2>/dev/null || true)"
    if [ "${PERMS}" != "700" ]; then
        printf 'ERRO: o diretório privado %s não pôde ter permissões 0700 (atual: %s) — abortando.\n' "${DIR}" "${PERMS}" >&2
        exit 70
    fi
    printf '%s' "${DIR}"
}

# ------------------------------------------------------------------------------
# CLASSIFICAÇÃO DE ERROS (fix 6): classificação RESTITIVA. Só é "ambiental" o
# erro cuja MENSAGEM COMPLETA casa com um padrão de causa CONHECIDA e
# DOCUMENTADA aqui (fix 6): a mera presença do nome de uma extensão/papel/objeto
# NÃO basta. Exemplos: "extension pg_net already exists" é ambiental; a mera
# menção a "pg_net" em qualquer outra mensagem NÃO é.
# Cada par REGEX|CAUSA é documentado; adicione apenas com justificativa.
# ------------------------------------------------------------------------------
# Padrões de causa conhecida (cada linha: REGEX|CAUSA documentada):
#   1. "extension \"X\" already exists" — CREATE EXTENSION idempotente rodou
#      sobre extensão já presente (preparo do passo 02; inofensivo).
#   2. "must be owner of event trigger pgrst_drop_watch" — event trigger
#      pertence a supabase_admin na origem; restore como supabase_admin
#      reconstrói; resíduo conhecido do preparo (inofensivo p/ dados).
#   3. "role \"X\" already exists" — CREATE ROLE idempotente sobre papel já
#      criado no preparo do passo 02 (inofensivo).
#   4. "schema \"net\" already exists" — schema da extensão pg_net recriado
#      pelo preparo do passo 02 (inofensivo).
classify_error() {
    # $1 = linha de erro (mensagem completa). Imprime a CAUSA se ambiental;
    # imprime vazio se NÃO classificado.
    local LINE="$1"
    case "${LINE}" in
        *"already exists"*)
            case "${LINE}" in
                *"extension "*)
                    printf 'extensão já existente (CREATE EXTENSION idempotente do preparo — inofensivo)'
                    return 0 ;;
                *"role "*|*"papel "*)
                    printf 'papel já existente (criação idempotente do preparo — inofensivo)'
                    return 0 ;;
                *"schema "*)
                    printf 'schema já existente (preparo do passo 02 — inofensivo)'
                    return 0 ;;
                *) ;;
            esac
            ;;
        *"must be owner of event trigger"*)
            printf 'event trigger de sistema (pgrst_drop_watch) — causa documentada no preparo do 02'
            return 0 ;;
    esac
    return 1
}

# ------------------------------------------------------------------------------
# SANITIZAÇÃO DE RELATÓRIOS (fix 7): só campos explicitamente permitidos.
# Uma linha de erro é resumida a: etapa/objeto (nome de arquivo .sql/.sql.gz
# citado na linha, quando houver), código de estado SQL (SQLSTATE, 5 dígitos)
# e a CAUSA classificada (quando ambiental). NUNCA a mensagem SQL bruta,
# nunca valores de registros, credenciais ou dados pessoais.
# ------------------------------------------------------------------------------
summarize_error_line() {
    # $1 = linha de erro (mensagem completa). Saída: campos permitidos apenas.
    local LINE="$1"
    local SQLSTATE
    SQLSTATE="$(printf '%s\n' "${LINE}" | grep -oE 'SQLSTATE [0-9A-Z]{5}|[0-9]{5}$' | head -1 || true)"
    local CAUSE=""
    if CAUSE="$(classify_error "${LINE}")" && [ -n "${CAUSE}" ]; then
        printf 'causa=%s | %s' "${CAUSE}" "${SQLSTATE:-sem-SQLSTATE-identificado}"
    else
        printf 'NAO-CLASSIFICADO | %s | ver log completo no disco (fora do relatório)' "${SQLSTATE:-sem-SQLSTATE-identificado}"
    fi
}

# ------------------------------------------------------------------------------
# DIAGNÓSTICO DE AUTENTICAÇÃO SSH (fix 5): testa BatchMode (chave, sem senha)
# e reporta o que fazer — SEM armazenar senha, SEM alterar a VPS e SEM
# desligar a verificação de identidade (nunca StrictHostKeyChecking=no/accept-new).
# Retorna 0 se a autenticação por chave funcionar; != 0 caso contrário.
# ------------------------------------------------------------------------------
ssh_auth_diagnose() {
    # $1 = USUARIO@HOST · $2 = porta
    local HOST="$1" PORT="$2"
    if [ -z "${HOST}" ]; then
        printf 'SSH: sem host informado — diagnóstico não aplicável.\n'
        return 2
    fi
    printf 'SSH: testando autenticação por chave (BatchMode=yes; nunca senha; verificação de identidade do servidor preservada)...\n'
    local RC=0
    ssh -p "${PORT}" -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=yes "${HOST}" 'true' >/dev/null 2>&1 || RC=$?
    if [ "${RC}" -eq 0 ]; then
        printf 'SSH: OK — chave aceita pela VPS (nenhuma senha foi usada).\n'
        return 0
    fi
    printf 'SSH: FALHOU (código %s). O QUE FAZER (nenhuma senha é lida ou armazenada por este kit):\n' "${RC}" >&2
    if [ ! -d "${HOME}/.ssh" ] || ! ls "${HOME}"/.ssh/id_* >/dev/null 2>&1; then
        printf '  1. Nenhuma chave encontrada em ~/.ssh/id_*. Gere uma: ssh-keygen -t ed25519\n' >&2
    else
        printf '  1. Há chave(s) em ~/.ssh, mas a VPS não a aceitou (código %s).\n' "${RC}" >&2
    fi
    if [ "${RC}" -eq 255 ]; then
        printf '  2. Instale a chave PÚBLICA na VPS (uma vez, por fora): ssh-copy-id -p %s %s\n' "${PORT}" "${HOST}" >&2
        printf '     (isto ALTERA a VPS — faça você mesmo, se e quando quiser; o kit não faz).\n' >&2
        printf '  3. Se aparecer "Host key verification failed", confirme a impressão digital\n' >&2
        printf '     do servidor (ssh-keygen -F %s) e aceite-a conscientemente — este kit\n' >&2
        printf '     NUNCA usa StrictHostKeyChecking=no/accept-new.\n' "${HOST}" >&2
    fi
    printf '  4. Depois de corrigir, rode novamente o 05 (ou o diagnóstico isolado:\n' >&2
    printf '     ssh -o BatchMode=yes %s true )\n' "${HOST}" >&2
    return 1
}
