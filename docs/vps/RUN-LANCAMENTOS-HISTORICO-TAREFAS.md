# DPSjur — Correção no VPS: Colunas de Tasks (prazoLimite) + Lançamentos + Histórico

Guia de aplicação no **banco de produção do VPS** (Hostinger · EasyPanel · Supabase Self-Hosted) do schema de tarefas que o app espera e que falta no banco self-hosted — resolve de forma definitiva o erro:

> _"Erro ao salvar — `Could not find the 'prazoLimite' column of 'tasks' in the schema cache`"_
> _"quando eu tento incluir um novo texto, não salva"_

---

## 🔍 Contexto do Problema e Causa Raiz

O deploy do EasyPanel atualiza o **app**, mas **nunca aplica migrations de banco**. O script 14 (commit 0.0.734) já criava `task_description_entries` e `task_audit` no VPS, mas **não cobria colunas de `tasks`** — por isso o erro de `prazoLimite` continuou e o salvar da tarefa (INSERT/UPDATE em `tasks`) segue falhando.

**Comparação feita nesta rodada (código do app × Supabase da nuvem dagtlwojkqyivnjgveda):** o app usa em `public.tasks` exatamente **15 colunas** (`id, title, description, dueDate, status, priority, responsibleId, relatedProcessId, created_at, type, clientId, internalNotes, created_by, completed_by, prazoLimite`). Na nuvem todas existem — **o schema da nuvem é a referência correta e o app não precisa de nenhuma mudança de código**. No VPS falta (no mínimo) `prazoLimite`; o script 15 garante todas.

**`prazoLimite` é `text`** (não é `date` nem `timestamp`): o app grava string livre, e a migration `20261205000000_master_role_prazo_limite_lancamentos.sql` cria a coluna como `text`.

**Se você ainda NÃO rodou o script 14**, o script 15 também cobre tudo dele — pode rodar **somente o 15**.

---

## 🛡️ Garantias do Script 15

1. **Eleição automática do banco**: varre todos os contêineres Docker e elege o contêiner/banco com mais registros em `public.clients` e `public.cases` — evita bancos de template ou contêineres secundários vazios (regra do projeto: nunca hardcodar o banco vazio).
2. **Dump de segurança ANTES de qualquer SQL**: `pg_dump --data-only --column-inserts` das tabelas `tasks`, `task_description_entries` e `task_audit` (as que existirem), salvo em `/root/dpsjur-tasks-prazolimite-backup-<timestamp>.sql` com **permissão 600**. Se o dump falhar, o script **aborta sem aplicar nada** (exit 20).
3. **SQL não destrutivo e 100% idempotente**: apenas `ADD COLUMN IF NOT EXISTS`, `CREATE TABLE IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`, `CREATE INDEX IF NOT EXISTS`, `DROP POLICY IF EXISTS` + `CREATE POLICY` e `DROP TRIGGER IF EXISTS` + `CREATE TRIGGER`. **Nenhum `DROP TABLE`, `DROP COLUMN`, `TRUNCATE`, `DELETE` ou `UPDATE` de dados.**
4. **Transação única**: todo o SQL roda dentro de `BEGIN ... COMMIT` com `ON_ERROR_STOP=1` — se qualquer instrução falhar, **nada é aplicado** (exit 30).
5. **`ADD COLUMN IF NOT EXISTS` nunca altera coluna existente** — se a coluna já existir no VPS com outro tipo, ela é preservada como está.
6. **Imutabilidade de `task_audit` preservada**: `trg_task_audit_immutable` é recriado e **fica ATIVO ao final** — a conferência falha (exit 40) caso esteja ausente ou desabilitado. A policy `service_role_delete_task_audit` (exceção para backup/restauração do VPS) também é recriada.
7. **Sem `|| true` mascarando falha crítica**: falha no dump → exit 20; falha no SQL → exit 30; falha na conferência → exit 40.
8. **Conferência rigorosa pós-execução**: 11 itens validados com `[OK]/[FALHA]` no mesmo contêiner/banco eleitos — cobre as 15 colunas de tasks, o guard do `prazoLimite`, as duas tabelas de tarefas, triggers, policies e índices.

---

## 📦 O que o script 15 executa (e de qual migration vem)

| Parte do SQL no script                                                                                                                                                                                                       | Origem no repositório                                                                                              |
| ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| **A** — 15 colunas de `public.tasks` via `ADD COLUMN IF NOT EXISTS` (`prazoLimite text` + as outras 14, com `NOT NULL DEFAULT` nas obrigatórias), PK idempotente, FKs só se ausentes, índices de `completed_by`/`created_by` | `src/lib/supabase/types.ts` (schema da nuvem) + `20261205000000...sql` (item 2)                                    |
| **B** — Funções helper `fn_is_master`, `fn_is_admin_or_master` (pré-requisito das policies) e o guard `trg_guard_task_prazo_limite` (só Admin/Master define/altera prazo limite)                                             | `20261205000000...sql` (itens 2 e helper — item 1/role Master e policies de settings/profiles **não são tocados**) |
| **C** — Tabela `task_description_entries` completa (9 colunas, índice, RLS/policies, trigger de assinatura)                                                                                                                  | `20261205000000...sql` (item 3)                                                                                    |
| **D** — Tabela `task_audit` completa (9 colunas, CHECK de `action`, índice, funções de diff/log, triggers de auditoria e de imutabilidade, policies RLS)                                                                     | `20261212110000_task_audit.sql` (completa)                                                                         |
| **E** — `GRANT`s para `authenticated` e `service_role`                                                                                                                                                                       | Padrão das migrations                                                                                              |
| **F** — `NOTIFY pgrst, 'reload schema'` + restart do contêiner PostgREST quando encontrado (o erro "in the schema cache" é exatamente o cache desatualizado)                                                                 | `20261214120000_reload_pgrst_schema_cache.sql`                                                                     |

---

## 🚀 Como Executar no VPS (Passo a Passo)

> **Importante (Regra do Projeto):** Não use `curl ... | bash`, pois scripts complexos podem falhar por falta de pipe buffer. Baixe primeiro o arquivo para `/root/` e execute com `bash`.

### 1. Conecte-se ao VPS via SSH

```bash
ssh root@2.25.181.69
```

### 2. Comando único — baixar e executar (copie e cole)

```bash
cd /root && curl -fsSL -o 15-prazolimite-tasks-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/15-prazolimite-tasks-vps.sh" && bash /root/15-prazolimite-tasks-vps.sh
```

_(Alternativa via Git, caso o repositório já esteja clonado no VPS: `cd /root/migra--o-sistema-legal-desk-fg93i2kgl && git pull && bash docs/vps/15-prazolimite-tasks-vps.sh`)_

---

## ✅ O que esperar na tela de sucesso

Ao finalizar, você verá o checklist com os **11 itens** marcados como **[OK]**:

```text
[5/5] Conferência do schema no PostgreSQL:
   - 1. Colunas de tasks (15 usadas pelo app): 15/15 colunas verificadas [OK]
   - 2. Coluna tasks.'prazoLimite':            EXISTE [OK]
   - 3. Trigger guard prazoLimite ATIVO:       trg_guard_task_prazo_limite ativo [OK]
   - 4. Tabela 'task_description_entries':     EXISTE [OK]
   - 5. Tabela 'task_audit':                   EXISTE [OK]
   - 6. Colunas em 'task_description_entries': 9/9 colunas verificadas [OK]
   - 7. Colunas em 'task_audit':               9/9 colunas verificadas [OK]
   - 8. Triggers (5 esperados):                5/5 triggers verificados [OK]
   - 9. Imutabilidade task_audit ATIVA:        trg_task_audit_immutable ativo [OK]
   - 10. Policies RLS (6 esperadas):           6/6 policies verificadas [OK]
   - 11. Índices (4 esperados):                4/4 índices verificados [OK]

=====================================================================
🎉 COLUNAS DE TASKS (prazoLimite) + LANÇAMENTOS + HISTÓRICO PRONTOS!
=====================================================================
```

---

## 🔄 Teste de Idempotência

O script pode ser executado quantas vezes forem necessárias. Na segunda execução ele detecta que as estruturas já existem (`IF NOT EXISTS` / `DROP IF EXISTS` + `CREATE`), **não duplica nada** e conclui novamente com todos os itens **[OK]**. Rodar de novo **não desativa** a imutabilidade de `task_audit` — ao contrário, garante que o trigger esteja ativo.

---

## 🌐 Verificação no Navegador

1. Acesse `https://sistema.advdouglaspsantos.com.br/processos/<id>` e abra a aba **Tarefas**.
2. Pressione `Ctrl + F5` (ou `Cmd + Shift + R`) para limpar o cache do navegador.
3. **Salvar a tarefa** (editar prazo/texto): o toast vermelho `Could not find the 'prazoLimite' column` não deve mais aparecer.
4. **Incluir um novo lançamento de texto** na tarefa: deve gravar e aparecer na lista.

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
