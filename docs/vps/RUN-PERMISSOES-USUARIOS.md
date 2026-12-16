# DPSjur — VPS: Sistema de Permissões por Usuário (profiles.permissions)

Guia de aplicação no **banco de produção do VPS** (Hostinger · EasyPanel · Supabase Self-Hosted) do sistema de permissões granulares por colaborador que já roda no app (commit 0.0.739) mas que **falta no banco self-hosted** — resolve de forma definitiva os erros:

> _"Erro ao salvar — `Could not find the 'permissions' column of 'profiles' in the schema cache`"_
> _"Guard de perfis falha com `column \"canviewfinance\" of relation \"profiles\" does not exist`" (42703)_
> _"Configurações → Usuários: matriz de permissões não carrega / cai no fallback legado"_

---

## 🔍 Contexto do Problema e Causa Raiz

O deploy do EasyPanel atualiza o **app**, mas **nunca aplica migrations de banco**. A Parte 2 das permissões (0.0.739) foi aplicada com sucesso **no banco da nuvem** (Supabase dagtlwojkqyivnjgveda), mas **não existe no VPS** — lá o `fn_guard_profile_role` ainda está na versão antiga que referencia `new.canViewFinance` **sem aspas**, o Postgres dobra o identificador para `canviewfinance`, a coluna não existe assim e qualquer UPDATE de perfil falha com **42703**.

**`profiles.permissions` é `jsonb not null default '{}'::jsonb`** — as chaves vêm de `src/lib/user-permissions.ts` (`delete_records`, `manage_users`, `manage_integrations`, `finance_access`, `edit_others_records`, `complete_others_tasks`).

**Se você ainda NÃO rodou o script 15**, o script 16 é auto-suficiente nos pré-requisitos que a migração de permissões exige — ele também garante `fn_is_master`/`fn_is_admin_or_master` (item 1 da migration 20261205000000). Ele **não** cria as tabelas de tarefas — se precisar delas, rode o 15 primeiro (ou depois; são independentes).

---

## 🛡️ Garantias do Script 16

1. **Eleição automática do banco**: varre todos os contêineres Docker e elege o contêiner/banco com mais registros em `public.clients` e `public.cases` — evita bancos de template ou contêineres secundários vazios (regra do projeto: nunca hardcodar o banco vazio).
2. **Dump de segurança ANTES de qualquer SQL**: `pg_dump --data-only --column-inserts` de `public.profiles` (a única tabela cujos **dados** o script altera — UPDATE de backfill), salvo em `/root/dpsjur-permissoes-usuarios-backup-<timestamp>.sql` com **permissão 600**. Se o dump falhar, o script **aborta sem aplicar nada** (exit 20).
3. **SQL não destrutivo e 100% idempotente**: apenas `ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`, `DROP TRIGGER IF EXISTS` + `CREATE TRIGGER`, `DROP POLICY IF EXISTS` + `CREATE POLICY`. **Nenhum `DROP TABLE`, `DROP COLUMN`, `TRUNCATE` ou `DELETE`.** O backfill é `UPDATE` **condicionado a `permissions = '{}'`** — na segunda execução nenhuma linha é tocada.
4. **Transação única**: todo o SQL roda dentro de `BEGIN ... COMMIT` com `ON_ERROR_STOP=1` — se qualquer instrução falhar, **nada é aplicado** (exit 30).
5. **Bug 42703 corrigido**: `fn_guard_profile_role` recriada com `NEW."canViewFinance"` / `OLD."canViewFinance"` **aspados** (colunas camelCase são case-sensitive no Postgres); trigger `trg_guard_profile_role` derrubado antes do backfill e recriado ativo no final.
6. **`handle_new_user` recriada**: colaborador nasce com `permissions` padrão (sem permissões especiais; `finance_access` espelha o `canViewFinance` do metadata) e o `GRANT EXECUTE` para `supabase_auth_admin` é garantido — sem ele o cadastro de usuário no VPS pode falhar.
7. **Policies RLS de profiles** recriadas (self_insert, self_or_master_update, master_delete — mesmas da nuvem), removendo antes qualquer policy antiga de gravação que porventura exista.
8. **`NOTIFY pgrst, 'reload schema'`** (fora da transação) **+ restart do contêiner PostgREST** quando encontrado — o erro "in the schema cache" é exatamente o cache desatualizado.
9. **Conferência rigorosa pós-execução**: **11 itens** validados com `[OK]/[FALHA]` no mesmo contêiner/banco eleitos — aborta com **exit 40** se qualquer item falhar.

---

## 📦 O que o script 16 executa (e de qual migration vem)

| Parte do SQL no script                                                                                                                                                                                                               | Origem no repositório                                                                                               |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------- |
| **A** — Coluna `profiles.permissions` (`jsonb not null default '{}'::jsonb`) via `ADD COLUMN IF NOT EXISTS`                                                                                                                          | `20261216100000_granular_user_permissions.sql` (item 0)                                                             |
| **B** — Helpers `fn_is_master` / `fn_is_admin_or_master` + Douglas promovido a Master por e-mail (pré-requisito do guard e das policies)                                                                                             | `20261205000000_master_role_prazo_limite_lancamentos.sql` (item 1)                                                  |
| **C** — Guard `fn_guard_profile_role` **com aspas** (`NEW."canViewFinance"`) + drop/recria do trigger `trg_guard_profile_role`                                                                                                       | `20261216100000_granular_user_permissions.sql` (item 0 — corrige o bug do VPS)                                      |
| **D** — Backfill de `permissions`: **dono (Douglas/Master) → todas, inclusive `delete_records: true`**; demais admins → tudo, **menos `delete_records`**; colaboradores → básico, `finance_access` espelha `"canViewFinance"` legada | `20261216100000_granular_user_permissions.sql` (itens 1–3)                                                          |
| **E** — `handle_new_user` recriada com `permissions` no INSERT + revoke/grant de execute (`supabase_auth_admin`, `service_role`, `authenticated`, `anon`)                                                                            | `20261216100000_granular_user_permissions.sql` (item 4) + `20261204213000_fix_handle_new_user_and_missing_profiles` |
| **F** — Policies RLS de profiles (self_insert, self_or_master_update, master_delete) + limpeza de policies antigas de gravação                                                                                                       | `20261205000000_master_role_prazo_limite_lancamentos.sql` (item 5)                                                  |
| **G** — `NOTIFY pgrst, 'reload schema'` (fora da transação) + restart do contêiner PostgREST                                                                                                                                         | `20261214120000_reload_pgrst_schema_cache.sql`                                                                      |

---

## 🚀 Como Executar no VPS (Passo a Passo)

> **Importante (Regra do Projeto):** Não use `curl ... | bash`, pois scripts complexos podem falhar por falta de pipe buffer. Baixe primeiro o arquivo para `/root/` e execute com `bash`.

### 1. Conecte-se ao VPS via SSH

```bash
ssh root@2.25.181.69
```

### 2. Comando único — baixar e executar (copie e cole)

```bash
cd /root && curl -fsSL -o 16-permissoes-usuarios-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/16-permissoes-usuarios-vps.sh" && bash /root/16-permissoes-usuarios-vps.sh
```

_(Alternativa via Git, caso o repositório já esteja clonado no VPS: `cd /root/migra--o-sistema-legal-desk-fg93i2kgl && git pull && bash docs/vps/16-permissoes-usuarios-vps.sh`)_

---

## ✅ O que esperar na tela de sucesso

Ao finalizar, você verá o checklist com os **11 itens** marcados como **[OK]**:

```text
[5/5] Conferência do schema e dos dados no PostgreSQL:
   - Contêiner: <nome do contêiner>
   - Usuário:   <usuário>
   - Banco:     <nome do banco>
---------------------------------------------------------------------
   - 1. Coluna profiles.'permissions' (jsonb): EXISTE, jsonb [OK]
   - 2. Default da coluna permissions:         '{}'::jsonb [OK]
   - 3. Linhas sem backfill (esperado 0):      0 linhas [OK]
   - 4. Dono com delete_records=true:          1 dono(s) [OK]
   - 5. Admin com delete_records=true (0 esp.):nenhum [OK]
   - 6. Função fn_guard_profile_role:          EXISTE [OK]
   - 7. Guard com aspas ("canViewFinance"):    NEW."canViewFinance" aspado [OK]
   - 8. Trigger trg_guard_profile_role ATIVO:  ativo [OK]
   - 9. handle_new_user grava permissions:     ok [OK]
   - 10. Policies RLS de profiles (>=3):       3 policies [OK]
   - 11. Grant execute p/ supabase_auth_admin: ok [OK]

=====================================================================
🎉 PERMISSÕES POR USUÁRIO PRONTAS NO BANCO DO VPS!
=====================================================================
```

---

## 🔄 Teste de Idempotência

O script pode ser executado quantas vezes forem necessárias. Na segunda execução ele detecta que a coluna, as funções, o trigger e as policies já existem (`IF NOT EXISTS` / `CREATE OR REPLACE` / `DROP IF EXISTS` + `CREATE`) e o backfill **não toca nenhuma linha** (condição `permissions = '{}'`) — conclui novamente com todos os itens **[OK]**.

**Nota:** as permissões alteradas manualmente depois (pela matriz em Configurações → Usuários) **não são sobrescritas** por reexecuções — o backfill só atinge linhas com `permissions = '{}'`.

---

## 🌐 Verificação no Navegador

1. Acesse `https://sistema.advdouglaspsantos.com.br` e entre como dono (Douglas).
2. Pressione `Ctrl + F5` (ou `Cmd + Shift + R`) para limpar o cache do navegador.
3. Abra **Configurações → Usuários**: a matriz de permissões deve carregar sem toast vermelho.
4. **"Excluir registros"** deve estar marcado **apenas** para o dono; administradores têm as demais permissões; colaboradores seguem sem permissões especiais.
5. Conclusão de tarefa de outro usuário por colaborador deve ser bloqueada (regra da Parte 2, `canCompleteTask`).

---

## 🧯 Códigos de Saída

| Código | Significado                                                     |
| ------ | --------------------------------------------------------------- |
| 0      | Sucesso (todas as 11 verificações `[OK]`)                       |
| 10     | Docker não disponível neste host                                |
| 11     | Nenhum contêiner PostgreSQL detectado                           |
| 12     | Não foi possível eleger o banco com as tabelas de negócio       |
| 20     | Falha no dump de segurança (nada foi aplicado)                  |
| 30     | Falha ao aplicar o SQL (transação revertida, nada foi aplicado) |
| 40     | Falha na conferência final do schema                            |
