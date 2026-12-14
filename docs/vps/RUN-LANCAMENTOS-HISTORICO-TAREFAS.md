# DPSjur — Correção no VPS: Lançamentos de Descrição + Histórico/Auditoria de Tarefas

Guia de aplicação no **banco de produção do VPS** (Hostinger · EasyPanel · Supabase Self-Hosted) das migrations de **Lançamentos da Descrição da Tarefa** e do **Histórico/Auditoria de Tarefas**, que existem apenas no Supabase da nuvem.

---

## 🔍 Contexto do Problema e Causa Raiz

Ao abrir o formulário de uma tarefa em `https://sistema.advdouglaspsantos.com.br/processos/...`, o app exibe:

> _"Não foi possível carregar os lançamentos da descrição"_
> _Erro: `Could not find the table 'public.task_description_entries' in the schema cache`_

**Causa raiz:** as migrations foram homologadas apenas no Supabase da **nuvem** conectado a este repositório. O banco **self-hosted do VPS** é uma instância **separada** e nunca as recebeu — o deploy do EasyPanel atualiza o **app**, mas **nunca aplica migrations de banco automaticamente**.

O script `docs/vps/14-lancamentos-historico-tarefas-vps.sh` resolve de ponta a ponta de forma **100% segura, não destrutiva e estritamente idempotente**.

---

## 📦 O que o script executa (conjunto exato de migrations)

| Migration do repositório                                                      | O que vai para o VPS                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |
| ----------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `supabase/migrations/20261205000000_master_role_prazo_limite_lancamentos.sql` | **Apenas itens 2 e 3**: coluna `tasks.prazoLimite` + trigger `trg_guard_task_prazo_limite` (só Admin/Master altera) e a tabela `task_description_entries` completa (colunas, índice, RLS/policies, trigger `trg_signature_task_desc_entries`). As funções helper `fn_is_master` e `fn_is_admin_or_master` são criadas/atualizadas via `CREATE OR REPLACE` por serem pré-requisito das policies. O item 1 (role Master) e os itens 4/5 (policies de settings/profiles) **não são tocados** para não alterar permissões já vigentes no VPS. |
| `supabase/migrations/20261212110000_task_audit.sql`                           | **Completa**: tabela `task_audit` (com CHECK de `action`), índice `idx_task_audit_task`, funções `fn_task_audit_immutable`, `fn_task_audit_diff`, `fn_task_audit_log`, `fn_task_audit_log_entries`, triggers `trg_task_audit_tasks`, `trg_task_audit_task_desc_entries` e `trg_task_audit_immutable` (imutabilidade), policies RLS `authenticated_select_task_audit` e `service_role_delete_task_audit`.                                                                                                                                  |
| `supabase/migrations/20261214120000_reload_pgrst_schema_cache.sql`            | `NOTIFY pgrst, 'reload schema';` para o PostgREST revalidar o cache de schema (o erro "in the schema cache" é exatamente isso).                                                                                                                                                                                                                                                                                                                                                                                                           |

Além disso: `GRANT`s para `authenticated` e `service_role` nas duas tabelas, e restart do contêiner PostgREST quando encontrado (reforço do NOTIFY).

---

## 🛡️ Garantias do Script

1. **Eleição automática do banco**: varre todos os contêineres Docker e elege o contêiner/banco com mais registros em `public.clients` e `public.cases` — evita bancos de template ou contêineres secundários vazios.
2. **Dump de segurança ANTES de qualquer SQL**: `pg_dump --data-only --column-inserts` das tabelas `task_description_entries` e `task_audit` (quando já existirem), salvo em `/root/dpsjur-task-lancamentos-backup-<timestamp>.sql` com **permissão 600**. Se o dump falhar, o script **aborta sem aplicar nada**.
3. **SQL não destrutivo e idempotente**: apenas `CREATE TABLE IF NOT EXISTS`, `ADD COLUMN IF NOT EXISTS`, `CREATE OR REPLACE FUNCTION`, `CREATE INDEX IF NOT EXISTS`, `DROP POLICY IF EXISTS` + `CREATE POLICY` e `DROP TRIGGER IF EXISTS` + `CREATE TRIGGER`. **Nenhum `DROP TABLE`, `DROP COLUMN`, `TRUNCATE` ou `DELETE`.**
4. **Imutabilidade de `task_audit` preservada**: o trigger `trg_task_audit_immutable` (que bloqueia `UPDATE`/`DELETE`) é recriado e **fica ATIVO ao final** — a conferência final falha (exit 40) caso ele esteja ausente ou desabilitado. A policy `service_role_delete_task_audit` (exceção para backup/restauração) também é recriada.
5. **Sem `|| true` mascarando falha crítica**: falha no dump → exit 20; falha no SQL → exit 30; falha na conferência → exit 40.
6. **Conferência rigorosa pós-execução**: 9 itens validados com `[OK]/[FALHA]` no contêiner/banco/eleições corretos.

---

## 🚀 Como Executar no VPS (Passo a Passo)

> **Importante (Regra do Projeto):** Não use `curl ... | bash`, pois scripts complexos podem falhar por falta de pipe buffer. Baixe primeiro o arquivo para `/root/` e execute com `bash`.

### 1. Conecte-se ao VPS via SSH

```bash
ssh root@2.25.181.69
```

### 2. Comando único — baixar e executar (copie e cole)

```bash
cd /root && curl -fsSL -o 14-lancamentos-historico-tarefas-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/14-lancamentos-historico-tarefas-vps.sh" && bash /root/14-lancamentos-historico-tarefas-vps.sh
```

_(Alternativa via Git, caso o repositório já esteja clonado no VPS: `cd /root/migra--o-sistema-legal-desk-fg93i2kgl && git pull && bash docs/vps/14-lancamentos-historico-tarefas-vps.sh`)_

---

## ✅ O que esperar na tela de sucesso

Ao finalizar, você verá o checklist com os 9 itens marcados como **[OK]**:

```text
[5/5] Conferência do schema no PostgreSQL:
   - 1. Tabela 'task_description_entries':  EXISTE [OK]
   - 2. Tabela 'task_audit':                EXISTE [OK]
   - 3. Coluna tasks.'prazoLimite':         EXISTE [OK]
   - 4. Colunas em 'task_description_entries': 9/9 colunas verificadas [OK]
   - 5. Colunas em 'task_audit':            9/9 colunas verificadas [OK]
   - 6. Triggers (5 esperados):             5/5 triggers verificados [OK]
   - 7. Imutabilidade task_audit ATIVA:     trg_task_audit_immutable ativo [OK]
   - 8. Policies RLS (6 esperadas):         6/6 policies verificadas [OK]
   - 9. Índices (2 esperados):              2/2 índices verificados [OK]

=====================================================================
🎉 LANÇAMENTOS DE DESCRIÇÃO + HISTÓRICO DE TAREFAS PRONTOS NO VPS!
=====================================================================
```

---

## 🔄 Teste de Idempotência

O script foi projetado para ser executado quantas vezes forem necessárias. Se você rodar o comando uma segunda vez consecutiva, ele detecta que as estruturas já existem, **não duplica nenhum trigger/policy/índice** (todos usam `DROP ... IF EXISTS` + `CREATE`, ou `IF NOT EXISTS`) e conclui novamente com status **[OK]**. Rodar de novo **não desativa** a imutabilidade de `task_audit` — pelo contrário, garante que `trg_task_audit_immutable` esteja ativo.

---

## 🌐 Verificação no Navegador

1. Acesse o sistema de produção e abra uma tarefa em `https://sistema.advdouglaspsantos.com.br/processos/<id>`.
2. Pressione `Ctrl + F5` (ou `Cmd + Shift + R`) para limpar o cache do navegador.
3. O toast vermelho desaparece e os lançamentos da descrição + o histórico da tarefa carregam normalmente.

---

## 🧯 Códigos de Saída

| Código | Significado                                               |
| ------ | --------------------------------------------------------- |
| 0      | Sucesso (todas as 9 verificações `[OK]`)                  |
| 10     | Docker não disponível neste host                          |
| 11     | Nenhum contêiner PostgreSQL detectado                     |
| 12     | Não foi possível eleger o banco com as tabelas de negócio |
| 20     | Falha no dump de segurança (nada foi aplicado)            |
| 30     | Falha ao aplicar o SQL (transação revertida)              |
| 40     | Falha na conferência final do schema                      |
