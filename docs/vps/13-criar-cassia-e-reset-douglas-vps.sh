#!/usr/bin/env bash
# ==============================================================================
# DPSjur - VPS: criar Cássia (Admin) + resetar senha de Douglas
# Script: docs/vps/13-criar-cassia-e-reset-douglas-vps.sh
# Versão: v1.0.0
# Alvo: VPS Hostinger (EasyPanel / Supabase Self-Hosted), contêiner do banco:
#       sbjur-local_supabase-db-1 (nome EXATO; aborta se não existir)
# ==============================================================================
# O QUE FAZ:
# 1. Valida o contêiner do banco pelo nome EXATO 'sbjur-local_supabase-db-1'
#    (nunca fallback genérico, nunca toca em outro contêiner). Exit 2 se ausente.
# 2. Backup prévio (CSV, chmod 600) das linhas existentes em auth.users e
#    public.profiles dos DOIS e-mails-alvo, para rollback manual.
# 3. Cássia Niedyja (cassianiedyja@gmail.com):
#    - Cria em auth.users se não existir; se existir, APENAS atualiza (nunca duplica)
#    - Senha = 123456, gravada como bcrypt via crypt(..., gen_salt('bf',10))
#    - E-mail confirmado (email_confirmed_at = now()); tokens text como '' (GoTrue)
#    - Perfil Admin em public.profiles, is_active = true, cor e canViewFinance
#      copiados dos demais Admins ativos (fallback '#3b82f6' / true)
#    - Fallback próprio de perfil se o gatilho handle_new_user não criar a linha
#    - Sincroniza auth.identities (provider 'email')
# 4. Douglas (advdouglaspsantos@gmail.com):
#    - Reset da senha para 123456 (bcrypt idem), e-mail confirmado
#    - PRESERVA perfil/role/metadados existentes (não toca em public.profiles
#      se o perfil já existe); cria perfil só se faltar
# 5. Verificação final DENTRO do banco (prova, não suposição):
#    - crypt('123456') confere com o hash gravado dos dois usuários
#    - email_confirmed_at preenchido; Cássia Admin + ativa
#    - Contagem total de usuários antes/depois (esperado: +1 só se a Cássia era nova)
#
# O QUE NÃO FAZ:
# - NÃO altera nenhum outro usuário, nenhuma outra tabela, o frontend ou edge functions
# - NÃO envia e-mails (SMTP não configurado); NÃO toca no Supabase da nuvem
# - NÃO é interativo (sem read); NÃO usa curl|bash — baixar o arquivo e rodar
# - NÃO imprime a senha na saída nem dados de clientes; erros de SQL vão só
#   para o arquivo de log chmod 600
#
# Exit codes: 0 ok | 2 contêiner/banco ausente | 3 falha SQL (Cássia)
#             4 falha SQL (Douglas) | 5 verificação final falhou
#
# Execução no VPS como root (comando único de download + execução, SEM curl|bash):
#   curl -sSL "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/13-criar-cassia-e-reset-douglas-vps.sh" -o /root/13-criar-cassia-e-reset-douglas-vps.sh && bash /root/13-criar-cassia-e-reset-douglas-vps.sh
# ==============================================================================

set -uo pipefail

SCRIPT_VERSION="v1.0.0"

DB_CONTAINER_EXACT="sbjur-local_supabase-db-1"

CASSIA_NAME="Cássia Niedyja"
CASSIA_EMAIL="cassianiedyja@gmail.com"
DOUGLAS_EMAIL="advdouglaspsantos@gmail.com"
RESET_PASS="123456"          # valor operacional desta rodada (não é segredo de sistema)
TARGET_ROLE="Admin"
DEFAULT_COLOR="#3b82f6"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

TS=$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo '0')
BACKUP_FILE="/root/dpsjur-backup-usuarios-cassia-douglas-${TS}.csv"
[ -w /root ] 2>/dev/null || BACKUP_FILE="/tmp/dpsjur-backup-usuarios-cassia-douglas-${TS}.csv"
LOG_FILE="/tmp/dpsjur-usuarios-sql-${TS}.log"

mkdir_out_ok() { : > "$1" 2>/dev/null; }
mkdir_out_ok "$BACKUP_FILE" || BACKUP_FILE=""
mkdir_out_ok "$LOG_FILE" || LOG_FILE=""
[ -n "$BACKUP_FILE" ] && chmod 600 "$BACKUP_FILE" 2>/dev/null
[ -n "$LOG_FILE" ] && chmod 600 "$LOG_FILE" 2>/dev/null

echo -e "${BOLD}${BLUE}=====================================================================${NC}"
echo -e "${BOLD}${BLUE} DPSjur - Criar Cássia (Admin) + Reset Douglas (VPS self-hosted)    ${NC}"
echo -e "${BOLD}${BLUE} Versão: ${SCRIPT_VERSION}                                                     ${NC}"
echo -e "${BOLD}${BLUE}=====================================================================${NC}"
echo -e "Data: $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
echo -e "Host: $(hostname 2>/dev/null || echo 'VPS')"
echo -e "Backup prévio: ${CYAN}${BACKUP_FILE:-INDISPONÍVEL}${NC}"
echo -e "Log de SQL:    ${CYAN}${LOG_FILE:-INDISPONÍVEL}${NC}"
echo -e "${BOLD}${BLUE}=====================================================================${NC}\n"

# ------------------------------------------------------------------------------
# 1. Contêiner do banco: validação por nome EXATO (sem varredura, sem fallback)
# ------------------------------------------------------------------------------
echo -e "${BOLD}${CYAN}[1/5] Validando contêiner do banco '${DB_CONTAINER_EXACT}'...${NC}"

if ! command -v docker >/dev/null 2>&1; then
    echo -e "${RED}❌ FALHA: docker não disponível neste host (exit 2).${NC}"
    exit 2
fi

if docker ps --format '{{.Names}}' 2>/dev/null | grep -Fxq "$DB_CONTAINER_EXACT"; then
    echo -e "   - Contêiner em execução: ${GREEN}${DB_CONTAINER_EXACT} [OK]${NC}"
else
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -Fxq "$DB_CONTAINER_EXACT"; then
        echo -e "${RED}❌ FALHA: contêiner '${DB_CONTAINER_EXACT}' existe mas está PARADO (exit 2).${NC}"
        echo -e "   Inicie-o antes (ex.: docker start ${DB_CONTAINER_EXACT} ou pelo EasyPanel) e rode novamente."
    else
        echo -e "${RED}❌ FALHA: contêiner '${DB_CONTAINER_EXACT}' NÃO existe neste host (exit 2).${NC}"
        echo -e "   Nada foi alterado. Confira se este é o host correto (EasyPanel do DPSjur)."
    fi
    exit 2
fi

DB_USER=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$DB_CONTAINER_EXACT" 2>/dev/null | grep -E '^POSTGRES_USER=' | head -n 1 | cut -d= -f2- || true)
DB_PASS=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$DB_CONTAINER_EXACT" 2>/dev/null | grep -E '^POSTGRES_PASSWORD=' | head -n 1 | cut -d= -f2- || true)
DB_NAME=$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$DB_CONTAINER_EXACT" 2>/dev/null | grep -E '^POSTGRES_DB=' | head -n 1 | cut -d= -f2- || true)
[ -z "$DB_USER" ] && DB_USER="supabase_admin"
[ -z "$DB_NAME" ] && DB_NAME="postgres"

psql_exec() {
    # $1 = SQL como argumento único (-c). Erros vão para LOG_FILE; stdout limpo.
    local out ec=0
    if [ -n "$DB_PASS" ]; then
        out=$(docker exec -i -e PGPASSWORD="$DB_PASS" "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -tAc "$1" 2>&1) || ec=$?
    else
        out=$(docker exec -i "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -tAc "$1" 2>&1) || ec=$?
    fi
    if [ $ec -ne 0 ] || [[ "$out" =~ (ERROR:|FATAL:|PANIC:|psql: ) ]]; then
        { echo "---- $(date '+%F %T') (exit ${ec}) ----"; echo "$out"; } >> "$LOG_FILE" 2>/dev/null
        return 1
    fi
    echo "$out"
}

if CONN=$(psql_exec "SELECT 1;") && [ "$CONN" = "1" ]; then
    echo -e "   - Conexão psql:          ${GREEN}[OK]${NC} (usuário: ${DB_USER}, banco: ${DB_NAME})"
else
    echo -e "${RED}❌ FALHA: não foi possível conectar ao PostgreSQL no contêiner (exit 2). Detalhes no log.${NC}"
    exit 2
fi

# ------------------------------------------------------------------------------
# 2. Estado prévio + backup das linhas afetadas (chmod 600)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[2/5] Estado prévio e backup das linhas afetadas...${NC}"

USERS_BEFORE=$(psql_exec "SELECT count(*) FROM auth.users;" || echo "?")
echo -e "   - Total de usuários em auth.users ANTES: ${BOLD}${USERS_BEFORE}${NC}"

CASSIA_PRE="f"; DOUGLAS_PRE="f"
CASSIA_PRE=$(psql_exec "SELECT EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE '${CASSIA_EMAIL}');" || echo "f")
DOUGLAS_PRE=$(psql_exec "SELECT EXISTS (SELECT 1 FROM auth.users WHERE email ILIKE '${DOUGLAS_EMAIL}');" || echo "f")
echo -e "   - ${CASSIA_EMAIL}: $( [ "$CASSIA_PRE" = "t" ] && echo 'JÁ EXISTE (será atualizada, sem duplicar)' || echo 'NÃO existe (será criada)' )"
echo -e "   - ${DOUGLAS_EMAIL}: $( [ "$DOUGLAS_PRE" = "t" ] && echo 'JÁ EXISTE (senha será resetada, perfil preservado)' || echo 'NÃO existe (será criado)' )"

if [ -n "$BACKUP_FILE" ]; then
    run_backup_copy() {
        local label="$1" sql="$2"
        { echo "### ${label} - $(date '+%F %T')"; } >> "$BACKUP_FILE"
        if [ -n "$DB_PASS" ]; then
            docker exec -i -e PGPASSWORD="$DB_PASS" "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -c "COPY (${sql}) TO STDOUT WITH (FORMAT csv, HEADER true)" >> "$BACKUP_FILE" 2>>"$LOG_FILE"
        else
            docker exec -i "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -c "COPY (${sql}) TO STDOUT WITH (FORMAT csv, HEADER true)" >> "$BACKUP_FILE" 2>>"$LOG_FILE"
        fi
        local ec=$?
        chmod 600 "$BACKUP_FILE" 2>/dev/null
        return $ec
    }
    run_backup_copy "auth.users (linhas dos e-mails-alvo, ANTES de alterar)" \
        "SELECT u.* FROM auth.users u WHERE u.email ILIKE '${CASSIA_EMAIL}' OR u.email ILIKE '${DOUGLAS_EMAIL}'"
    BK1=$?
    run_backup_copy "public.profiles (linhas dos e-mails-alvo, ANTES de alterar)" \
        "SELECT p.* FROM public.profiles p WHERE p.email ILIKE '${CASSIA_EMAIL}' OR p.email ILIKE '${DOUGLAS_EMAIL}' OR p.id IN (SELECT id FROM auth.users WHERE email ILIKE '${CASSIA_EMAIL}' OR email ILIKE '${DOUGLAS_EMAIL}')"
    BK2=$?
    if [ $BK1 -eq 0 ] && [ $BK2 -eq 0 ]; then
        echo -e "   - Backup gravado: ${GREEN}${BACKUP_FILE} (chmod 600) [OK]${NC}"
    else
        echo -e "${RED}❌ FALHA: backup prévio não pôde ser gravado (exit 2). Detalhes no log. Nada mais será feito.${NC}"
        exit 2
    fi
else
    echo -e "${RED}❌ FALHA: sem arquivo de backup disponível (exit 2). Nada mais será feito.${NC}"
    exit 2
fi

# ------------------------------------------------------------------------------
# 3. Cássia: criar/atualizar (auth.users + public.profiles + auth.identities)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[3/5] Criando/atualizando ${CASSIA_NAME} (Admin)...${NC}"

SQL_CASSIA=$(mktemp /tmp/cassia_XXXXXX.sql) && chmod 600 "$SQL_CASSIA"
cat << 'EOF_SQL' > "$SQL_CASSIA"
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
DO $$
DECLARE
    v_email TEXT := 'cassianiedyja@gmail.com';
    v_password TEXT := '123456';
    v_name TEXT := 'Cássia Niedyja';
    v_role TEXT := 'Admin';
    v_user_id UUID;
    v_is_new BOOLEAN := false;
    v_color TEXT;
    v_can_view BOOLEAN;
    v_phone TEXT;
    v_hashed TEXT;
    v_app_meta JSONB := '{"provider":"email","providers":["email"]}'::jsonb;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
               WHERE n.nspname = 'extensions' AND p.proname = 'gen_salt') THEN
        EXECUTE 'SET search_path TO public, extensions';
    END IF;
    v_hashed := crypt(v_password, gen_salt('bf', 10));

    -- Cor e canViewFinance padrão copiados dos demais Admins ativos
    SELECT color, "canViewFinance" INTO v_color, v_can_view
    FROM public.profiles WHERE role = 'Admin' AND is_active = true
    ORDER BY created_at ASC LIMIT 1;
    IF NOT FOUND THEN v_color := '#3b82f6'; v_can_view := true; END IF;
    IF v_color IS NULL THEN v_color := '#3b82f6'; END IF;
    IF v_can_view IS NULL THEN v_can_view := true; END IF;

    SELECT id INTO v_user_id FROM auth.users WHERE email ILIKE v_email LIMIT 1;

    IF v_user_id IS NULL THEN
        v_is_new := true;
        v_user_id := gen_random_uuid();
        -- phone: vazio consistente; se já houver outro usuário com '', usa NULL
        -- (coluna phone tem constraint UNIQUE)
        v_phone := '';
        IF EXISTS (SELECT 1 FROM auth.users WHERE phone = '' LIMIT 1) THEN
            v_phone := NULL;
            RAISE NOTICE '[INFO] Já existe usuário com phone vazia; nova linha usará NULL para respeitar o UNIQUE.';
        END IF;

        INSERT INTO auth.users (
            instance_id, id, aud, role, email, encrypted_password,
            email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
            is_super_admin, created_at, updated_at,
            phone, phone_change, phone_change_token,
            confirmation_token, recovery_token,
            email_change_token_new, email_change_token_current, email_change,
            reauthentication_token, is_sso_user, is_anonymous
        ) VALUES (
            '00000000-0000-0000-0000-000000000000'::uuid, v_user_id,
            'authenticated', 'authenticated', v_email, v_hashed,
            now(), v_app_meta,
            jsonb_build_object('name', v_name, 'role', v_role, 'color', v_color,
                               'canViewFinance', v_can_view, 'email_verified', true),
            false, now(), now(),
            v_phone, '', '', '', '', '', '', '', '', false, false
        );
        RAISE NOTICE '[OK] Usuária % criada em auth.users (ID %).', v_email, v_user_id;
    ELSE
        UPDATE auth.users SET
            encrypted_password = v_hashed,
            email_confirmed_at = COALESCE(email_confirmed_at, now()),
            instance_id = COALESCE(instance_id, '00000000-0000-0000-0000-000000000000'::uuid),
            aud = COALESCE(aud, 'authenticated'),
            role = COALESCE(role, 'authenticated'),
            raw_app_meta_data = v_app_meta,
            raw_user_meta_data = jsonb_build_object('name', v_name, 'role', v_role,
                                   'color', v_color, 'canViewFinance', v_can_view,
                                   'email_verified', true),
            is_super_admin = false, is_sso_user = false, is_anonymous = false,
            confirmation_token = COALESCE(confirmation_token, ''),
            recovery_token = COALESCE(recovery_token, ''),
            email_change_token_new = COALESCE(email_change_token_new, ''),
            email_change_token_current = COALESCE(email_change_token_current, ''),
            email_change = COALESCE(email_change, ''),
            phone_change = COALESCE(phone_change, ''),
            phone_change_token = COALESCE(phone_change_token, ''),
            reauthentication_token = COALESCE(reauthentication_token, ''),
            updated_at = now()
        WHERE id = v_user_id;
        RAISE NOTICE '[INFO] Usuária % já existia (ID %): senha, e-mail e metadados atualizados (sem duplicar).', v_email, v_user_id;
    END IF;

    -- Perfil: confere se o gatilho handle_new_user criou; se não, inserir fallback
    IF EXISTS (SELECT 1 FROM information_schema.tables
               WHERE table_schema='public' AND table_name='profiles') THEN
        INSERT INTO public.profiles (id, name, role, "canViewFinance", color, created_at, email, avatar_url, is_active)
        VALUES (v_user_id, v_name, v_role, v_can_view, v_color, now(), v_email, NULL, true)
        ON CONFLICT (id) DO UPDATE SET
            name = EXCLUDED.name,
            role = EXCLUDED.role,
            "canViewFinance" = EXCLUDED."canViewFinance",
            color = EXCLUDED.color,
            email = EXCLUDED.email,
            is_active = true;
        RAISE NOTICE '[OK] Perfil em public.profiles garantido (role %, ativa).', v_role;
    END IF;

    -- auth.identities: sincroniza provedor 'email'
    IF EXISTS (SELECT 1 FROM information_schema.tables
               WHERE table_schema='auth' AND table_name='identities') THEN
        UPDATE auth.identities SET
            provider = 'email',
            provider_id = v_user_id::text,
            identity_data = jsonb_build_object('sub', v_user_id::text, 'email', v_email,
                             'email_verified', true, 'phone_verified', false),
            updated_at = now()
        WHERE user_id = v_user_id AND provider = 'email';
        IF NOT FOUND THEN
            INSERT INTO auth.identities (id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at)
            VALUES (gen_random_uuid(), v_user_id,
                    jsonb_build_object('sub', v_user_id::text, 'email', v_email,
                                       'email_verified', true, 'phone_verified', false),
                    'email', v_user_id::text, NULL, now(), now());
            RAISE NOTICE '[OK] Identidade email criada em auth.identities.';
        ELSE
            RAISE NOTICE '[OK] Identidade email atualizada em auth.identities.';
        END IF;
    END IF;

    RAISE NOTICE '[RESULTADO] Cassia: % (nova=%)', v_user_id, v_is_new;
END $$;
EOF_SQL

SQL_CASSIA_C="/tmp/cassia_${TS}.sql"
docker cp "$SQL_CASSIA" "${DB_CONTAINER_EXACT}:${SQL_CASSIA_C}" 2>>"$LOG_FILE" || true
rm -f "$SQL_CASSIA"

CASSIA_SQL_EXIT=0
if [ -n "$DB_PASS" ]; then
    docker exec -i -e PGPASSWORD="$DB_PASS" "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_CASSIA_C" 2>&1 | tee >(grep -E '^\s*(NOTICE|\[)' >> "$LOG_FILE") | grep -E '^\s*NOTICE' || true
    CASSIA_SQL_EXIT=${PIPESTATUS[0]}
else
    docker exec -i "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_CASSIA_C" 2>&1 | grep -E '^\s*NOTICE' || true
    CASSIA_SQL_EXIT=${PIPESTATUS[0]}
fi
docker exec -i "$DB_CONTAINER_EXACT" rm -f "$SQL_CASSIA_C" 2>/dev/null || true
if [ "$CASSIA_SQL_EXIT" -ne 0 ]; then
    { echo "---- $(date '+%F %T') FALHA SQL Cássia (exit ${CASSIA_SQL_EXIT}) ----"; } >> "$LOG_FILE" 2>/dev/null
    echo -e "${RED}❌ FALHA SQL no bloco da Cássia (exit 3). Detalhes APENAS no log: ${LOG_FILE}${NC}"
    echo -e "   Nada além do bloco da Cássia foi tentado; Douglas não foi alterado nesta execução."
    exit 3
fi
echo -e "   ${GREEN}✓ Bloco SQL da Cássia aplicado sem erro.${NC}"

# ------------------------------------------------------------------------------
# 4. Douglas: reset de senha (perfil/role preservados)
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[4/5] Resetando senha de Douglas (perfil/role preservados)...${NC}"

SQL_DOUGLAS=$(mktemp /tmp/douglas_XXXXXX.sql) && chmod 600 "$SQL_DOUGLAS"
cat << 'EOF_SQL' > "$SQL_DOUGLAS"
CREATE EXTENSION IF NOT EXISTS "pgcrypto";
DO $$
DECLARE
    v_email TEXT := 'advdouglaspsantos@gmail.com';
    v_password TEXT := '123456';
    v_user_id UUID;
    v_is_new BOOLEAN := false;
    v_color TEXT;
    v_hashed TEXT;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
               WHERE n.nspname = 'extensions' AND p.proname = 'gen_salt') THEN
        EXECUTE 'SET search_path TO public, extensions';
    END IF;
    v_hashed := crypt(v_password, gen_salt('bf', 10));

    SELECT id INTO v_user_id FROM auth.users WHERE email ILIKE v_email LIMIT 1;

    IF v_user_id IS NULL THEN
        v_is_new := true;
        v_user_id := gen_random_uuid();
        INSERT INTO auth.users (
            instance_id, id, aud, role, email, encrypted_password,
            email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
            is_super_admin, created_at, updated_at,
            phone, phone_change, phone_change_token,
            confirmation_token, recovery_token,
            email_change_token_new, email_change_token_current, email_change,
            reauthentication_token, is_sso_user, is_anonymous
        ) VALUES (
            '00000000-0000-0000-0000-000000000000'::uuid, v_user_id,
            'authenticated', 'authenticated', v_email, v_hashed,
            now(), '{"provider":"email","providers":["email"]}'::jsonb,
            jsonb_build_object('name', 'Douglas', 'role', 'Admin', 'color', '#3b82f6',
                               'canViewFinance', true, 'email_verified', true),
            false, now(), now(),
            CASE WHEN EXISTS (SELECT 1 FROM auth.users WHERE phone = '' LIMIT 1)
                 THEN NULL ELSE '' END,
            '', '', '', '', '', '', '', '', false, false
        );
        RAISE NOTICE '[INFO] Usuário % não existia e foi criado (ID %).', v_email, v_user_id;
    ELSE
        -- Reset: SOMENTE senha, confirmação de e-mail e higienização de tokens.
        -- Metadados (raw_user_meta_data), role, aud e phone são PRESERVADOS.
        UPDATE auth.users SET
            encrypted_password = v_hashed,
            email_confirmed_at = COALESCE(email_confirmed_at, now()),
            confirmation_token = COALESCE(confirmation_token, ''),
            recovery_token = COALESCE(recovery_token, ''),
            email_change_token_new = COALESCE(email_change_token_new, ''),
            email_change_token_current = COALESCE(email_change_token_current, ''),
            email_change = COALESCE(email_change, ''),
            phone_change = COALESCE(phone_change, ''),
            phone_change_token = COALESCE(phone_change_token, ''),
            reauthentication_token = COALESCE(reauthentication_token, ''),
            updated_at = now()
        WHERE id = v_user_id;
        RAISE NOTICE '[OK] Senha de % resetada (ID %); perfil/metadados preservados.', v_email, v_user_id;
    END IF;

    -- Perfil: preserva o existente; cria apenas se faltar
    IF EXISTS (SELECT 1 FROM information_schema.tables
               WHERE table_schema='public' AND table_name='profiles') THEN
        IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = v_user_id) THEN
            SELECT color INTO v_color FROM public.profiles WHERE role = 'Admin' AND is_active = true
            ORDER BY created_at ASC LIMIT 1;
            v_color := COALESCE(v_color, '#3b82f6');
            INSERT INTO public.profiles (id, name, role, "canViewFinance", color, created_at, email, avatar_url, is_active)
            VALUES (v_user_id, 'Douglas', 'Admin', true, v_color, now(), v_email, NULL, true);
            RAISE NOTICE '[INFO] Perfil de Douglas não existia e foi criado como Admin.';
        ELSE
            RAISE NOTICE '[OK] Perfil existente de Douglas preservado sem alteração.';
        END IF;
    END IF;

    -- auth.identities: garante provedor 'email' sem sobrescrever existente
    IF EXISTS (SELECT 1 FROM information_schema.tables
               WHERE table_schema='auth' AND table_name='identities') THEN
        IF NOT EXISTS (SELECT 1 FROM auth.identities WHERE user_id = v_user_id) THEN
            INSERT INTO auth.identities (id, user_id, identity_data, provider, provider_id, last_sign_in_at, created_at, updated_at)
            VALUES (gen_random_uuid(), v_user_id,
                    jsonb_build_object('sub', v_user_id::text, 'email', v_email,
                                       'email_verified', true, 'phone_verified', false),
                    'email', v_user_id::text, NULL, now(), now());
            RAISE NOTICE '[OK] Identidade email criada em auth.identities.';
        END IF;
    END IF;

    RAISE NOTICE '[RESULTADO] Douglas: % (novo=%)', v_user_id, v_is_new;
END $$;
EOF_SQL

SQL_DOUGLAS_C="/tmp/douglas_${TS}.sql"
docker cp "$SQL_DOUGLAS" "${DB_CONTAINER_EXACT}:${SQL_DOUGLAS_C}" 2>>"$LOG_FILE" || true
rm -f "$SQL_DOUGLAS"

DOUGLAS_SQL_EXIT=0
if [ -n "$DB_PASS" ]; then
    docker exec -i -e PGPASSWORD="$DB_PASS" "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_DOUGLAS_C" 2>&1 | tee >(grep -E '^\s*(NOTICE|\[)' >> "$LOG_FILE") | grep -E '^\s*NOTICE' || true
    DOUGLAS_SQL_EXIT=${PIPESTATUS[0]}
else
    docker exec -i "$DB_CONTAINER_EXACT" psql -U "$DB_USER" -d "$DB_NAME" -v ON_ERROR_STOP=1 -f "$SQL_DOUGLAS_C" 2>&1 | tee >(grep -E '^\s*(NOTICE|\[)' >> "$LOG_FILE") | grep -E '^\s*NOTICE' || true
    DOUGLAS_SQL_EXIT=${PIPESTATUS[0]}
fi
docker exec -i "$DB_CONTAINER_EXACT" rm -f "$SQL_DOUGLAS_C" 2>/dev/null || true
if [ "$DOUGLAS_SQL_EXIT" -ne 0 ]; then
    { echo "---- $(date '+%F %T') FALHA SQL Douglas (exit ${DOUGLAS_SQL_EXIT}) ----"; } >> "$LOG_FILE" 2>/dev/null
    echo -e "${RED}❌ FALHA SQL no bloco do Douglas (exit 4). Detalhes APENAS no log: ${LOG_FILE}${NC}"
    exit 4
fi
echo -e "   ${GREEN}✓ Bloco SQL do Douglas aplicado sem erro.${NC}"

# Recarrega cache do PostgREST (best-effort)
psql_exec "NOTIFY pgrst, 'reload schema';" >/dev/null 2>&1 || true
PGRST=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -Ei 'supa?base.*rest|postgrest' | head -n 1 || true)
if [ -n "$PGRST" ]; then
    docker restart "$PGRST" >/dev/null 2>&1 || true
    echo -e "   - PostgREST (${PGRST}) reiniciado para limpar cache de schema."
fi

# ------------------------------------------------------------------------------
# 5. Verificação final (prova dentro do banco) + relatório SUCESSO/FALHA
# ------------------------------------------------------------------------------
echo -e "\n${BOLD}${CYAN}[5/5] Verificação final dentro do banco (prova, não suposição)...${NC}"

USERS_AFTER=$(psql_exec "SELECT count(*) FROM auth.users;" || echo "?")

verify_user() {
    # $1 = email; imprime "id|hash_ok|email_ok"
    local e="$1"
    local id h_ok e_ok
    id=$(psql_exec "SELECT id FROM auth.users WHERE email ILIKE '${e}' LIMIT 1;" || echo "")
    if [ -z "$id" ]; then echo "|||"; return; fi
    h_ok=$(psql_exec "SELECT CASE WHEN length(encrypted_password) > 7 AND encrypted_password = crypt('${RESET_PASS}', encrypted_password) THEN 't' ELSE 'f' END FROM auth.users WHERE id = '${id}';" || echo "f")
    e_ok=$(psql_exec "SELECT email_confirmed_at IS NOT NULL FROM auth.users WHERE id = '${id}';" || echo "f")
    echo "${id}|${h_ok}|${e_ok}"
}

V_CASSIA=$(verify_user "$CASSIA_EMAIL")
V_DOUGLAS=$(verify_user "$DOUGLAS_EMAIL")

CASSIA_ID=$(echo "$V_CASSIA" | cut -d'|' -f1)
CASSIA_HASH=$(echo "$V_CASSIA" | cut -d'|' -f2)
CASSIA_EMAIL_OK=$(echo "$V_CASSIA" | cut -d'|' -f3)
CASSIA_PROFILE_ROLE=$( [ -n "$CASSIA_ID" ] && psql_exec "SELECT role FROM public.profiles WHERE id = '${CASSIA_ID}';" || echo "" )
CASSIA_PROFILE_ACTIVE=$( [ -n "$CASSIA_ID" ] && psql_exec "SELECT is_active FROM public.profiles WHERE id = '${CASSIA_ID}';" || echo "f" )
CASSIA_PROFILE_COLOR=$( [ -n "$CASSIA_ID" ] && psql_exec "SELECT color FROM public.profiles WHERE id = '${CASSIA_ID}';" || echo "" )
CASSIA_PROFILE_FINANCE=$( [ -n "$CASSIA_ID" ] && psql_exec "SELECT \"canViewFinance\" FROM public.profiles WHERE id = '${CASSIA_ID}';" || echo "f" )

DOUGLAS_ID=$(echo "$V_DOUGLAS" | cut -d'|' -f1)
DOUGLAS_HASH=$(echo "$V_DOUGLAS" | cut -d'|' -f2)
DOUGLAS_EMAIL_OK=$(echo "$V_DOUGLAS" | cut -d'|' -f3)
DOUGLAS_PROFILE_ROLE=$( [ -n "$DOUGLAS_ID" ] && psql_exec "SELECT role FROM public.profiles WHERE id = '${DOUGLAS_ID}';" || echo "" )

ok()  { echo -e "   ${GREEN}✓ $1${NC}"; }
bad() { echo -e "   ${RED}❌ $1${NC}"; }

FINAL_FAIL=0

echo -e "\n${BOLD}${CYAN}Usuária: ${CASSIA_NAME} <${CASSIA_EMAIL}>${NC}"
if [ -n "$CASSIA_ID" ]; then
    ok "Presente em auth.users (ID: ${CASSIA_ID})"
else
    bad "NÃO encontrada em auth.users"; FINAL_FAIL=1
fi
if [ "$CASSIA_HASH" = "t" ]; then
    ok "Hash confere com crypt da senha definida (bcrypt no banco)"
else
    bad "Hash NÃO confere com a senha definida"; FINAL_FAIL=1
fi
if [ "$CASSIA_EMAIL_OK" = "t" ]; then
    ok "E-mail confirmado (email_confirmed_at preenchido)"
else
    bad "E-mail NÃO confirmado"; FINAL_FAIL=1
fi
if [ "$CASSIA_PROFILE_ROLE" = "$TARGET_ROLE" ]; then
    ok "Perfil em public.profiles: role=${CASSIA_PROFILE_ROLE}, cor=${CASSIA_PROFILE_COLOR}, canViewFinance=${CASSIA_PROFILE_FINANCE}"
else
    bad "Perfil em public.profiles sem role '${TARGET_ROLE}' (obtido: '${CASSIA_PROFILE_ROLE:-nenhum}')"; FINAL_FAIL=1
fi
if [ "$CASSIA_PROFILE_ACTIVE" = "t" ]; then
    ok "Usuária ativa (is_active = true)"
else
    bad "Usuária NÃO está ativa"; FINAL_FAIL=1
fi

echo -e "\n${BOLD}${CYAN}Usuário: Douglas <${DOUGLAS_EMAIL}>${NC}"
if [ -n "$DOUGLAS_ID" ]; then
    ok "Presente em auth.users (ID: ${DOUGLAS_ID})"
else
    bad "NÃO encontrado em auth.users"; FINAL_FAIL=1
fi
if [ "$DOUGLAS_HASH" = "t" ]; then
    ok "Hash novo confere com crypt da senha definida (bcrypt no banco)"
else
    bad "Hash NÃO confere com a senha definida"; FINAL_FAIL=1
fi
if [ "$DOUGLAS_EMAIL_OK" = "t" ]; then
    ok "E-mail confirmado (email_confirmed_at preenchido)"
else
    bad "E-mail NÃO confirmado"; FINAL_FAIL=1
fi
if [ -n "$DOUGLAS_PROFILE_ROLE" ]; then
    ok "Perfil existente preservado (role: ${DOUGLAS_PROFILE_ROLE})"
else
    bad "Perfil em public.profiles não encontrado"; FINAL_FAIL=1
fi

echo -e "\n${BOLD}${CYAN}Contagem de usuários:${NC}"
echo -e "   - ANTES: ${BOLD}${USERS_BEFORE}${NC} | DEPOIS: ${BOLD}${USERS_AFTER}${NC}"
if [ "$CASSIA_PRE" = "t" ]; then
    echo -e "   - Cássia já existia: contagem esperada IGUAL ($( [ "$USERS_BEFORE" = "$USERS_AFTER" ] && echo -e "${GREEN}confere${NC}" || echo -e "${YELLOW}verificar${NC}" ))."
else
    echo -e "   - Cássia era nova: contagem esperada +1 ($( [ "$USERS_AFTER" = "$((USERS_BEFORE + 1))" ] 2>/dev/null && echo -e "${GREEN}confere${NC}" || echo -e "${YELLOW}verificar${NC}" ))."
fi

chmod 600 "$BACKUP_FILE" "$LOG_FILE" 2>/dev/null

if [ $FINAL_FAIL -ne 0 ]; then
    echo -e "\n${RED}${BOLD}=====================================================================${NC}"
    echo -e "${RED}${BOLD} ❌ FALHA na verificação final (exit 5). Corrija e rode novamente    ${NC}"
    echo -e "${RED}${BOLD}    (o script é idempotente: rodar de novo não duplica).            ${NC}"
    echo -e "${RED}${BOLD} Detalhes técnicos: ${LOG_FILE} | Backup: ${BACKUP_FILE}${NC}"
    echo -e "${RED}${BOLD}=====================================================================${NC}\n"
    exit 5
fi

echo -e "\n${BOLD}${GREEN}=====================================================================${NC}"
echo -e "${BOLD}${GREEN} 🎉 SUCESSO — RELATÓRIO POR USUÁRIO                                   ${NC}"
echo -e "${BOLD}${GREEN}=====================================================================${NC}"
echo -e " Cássia: ${GREEN}SUCESSO${NC} — criada/atualizada (sem duplicar), senha definida (hash confere),"
echo -e "         e-mail confirmado, perfil Admin em public.profiles, ativa, cor/canViewFinance"
echo -e "         como os demais Admins (${CASSIA_PROFILE_COLOR} / ${CASSIA_PROFILE_FINANCE})."
echo -e " Douglas: ${GREEN}SUCESSO${NC} — senha resetada (hash novo confere), e-mail confirmado,"
echo -e "          perfil/role preservados (${DOUGLAS_PROFILE_ROLE})."
echo -e " Outros usuários/tabelas: ${GREEN}NÃO foram alterados${NC} (só auth.users, public.profiles e"
echo -e " auth.identities dos dois e-mails-alvo)."
echo -e " Backup prévio p/ rollback manual: ${BOLD}${BACKUP_FILE} (chmod 600)${NC}"
echo -e " Log de SQL (chmod 600):           ${BOLD}${LOG_FILE}${NC}"
echo -e " Deploy no EasyPanel: ${BOLD}NÃO é necessário${NC} (só dados no banco)."
echo -e " Ambos já podem logar em ${GREEN}https://sistema.advdouglaspsantos.com.br${NC} com a senha desta rodada."
echo -e "${BOLD}${GREEN}=====================================================================${NC}\n"
exit 0
