# RUN — Exclusão de Registros (Master/Admin) + Auditoria que Sobrevive à Tarefa no VPS

**Script:** `docs/vps/18-exclusao-auditoria-vps.sh`
**Versão:** v1.0.0
**Alvo:** VPS Hostinger `2.25.181.69` (EasyPanel / Supabase Self-Hosted)
**App:** https://sistema.advdouglaspsantos.com.br

---

## O que este script corrige

O banco self-hosted do VPS estava desatualizado em relação ao Supabase da nuvem
(`dagtlwojkqyivnjgveda`): o deploy do EasyPanel atualiza o **app**, mas nunca
aplica **migrations de banco**. Eram **duas** correções pendentes no VPS:

### 1. Exclusão de registros liberada para Master/Admin/delete_records (0.0.746)

As policies antigas de DELETE em `tasks`, `cases` e `clients` liberavam apenas
`role = 'Admin'`. Resultado: o **Master (Douglas)** tentava excluir um processo
(ex.: "Ação contra o Santander"), o PostgREST devolvia **0 linhas** sem erro,
o app removia o item localmente e ele **voltava ao recarregar a página**.

A migration `20261222120000_tasks_delete_policy_master.sql` cria a função
`public.can_delete_records_row()` (SECURITY DEFINER, `search_path` fixo,
EXECUTE only para authenticated) e recria as 3 policies de DELETE liberando
**Master**, **Admin** e quem tiver `permissions->>'delete_records' = 'true'`.

### 2. Auditoria que sobrevive à exclusão da tarefa (0.0.747)

Ao excluir um processo com tarefas que possuem histórico de auditoria, o erro
era:

> Não foi possível excluir — insert or update on table "task_audit" violates
> foreign key constraint "task_audit_task_id_fkey"

A FK `task_audit_task_id_fkey` era `ON DELETE CASCADE`: ela tentaria apagar os
registros de auditoria junto com a tarefa, mas o trigger
`trg_task_audit_immutable` bloqueia **todo** DELETE em `task_audit` — inclusive
o da própria cascata. A migration
`20261222221500_task_audit_survives_task_delete.sql` resolve removendo a FK: a
auditoria vira **tombstone** e sobrevive à tarefa. O trigger de imutabilidade
**não é tocado** e nenhum dado é alterado ou apagado.

---

## Comando único (copiar e colar no terminal do VPS, como root)

> ⚠️ **NÃO usar `curl | bash`** — scripts interativos falham nesse modo.
> Baixe o arquivo e rode com bash:

```bash
cd /root && curl -fsSL -o 18-exclusao-auditoria-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/18-exclusao-auditoria-vps.sh" && bash /root/18-exclusao-auditoria-vps.sh
```

---

## O que o script faz

| Etapa          | Ação                                                                                                                                                                                                                                   |
| -------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. Eleição     | Varre os contêineres Docker e elege o PostgreSQL de produção pela quantidade real de registros em `public.clients` e `public.cases` (nunca hardcode Doug/dpsjur, banco vazio)                                                          |
| 2. Dump        | `pg_dump --data-only --column-inserts` de `tasks`, `cases`, `clients`, `task_audit` e `profiles` para `/root/dpsjur-exclusao-auditoria-backup-<timestamp>.sql` (chmod 600). Falha no dump → aborta **antes** de alterar qualquer coisa |
| 3. SQL         | Aplica as duas correções via `docker cp` + `psql -f` em **transação única** (`BEGIN…COMMIT`, `ON_ERROR_STOP=1`): qualquer falha reverte tudo, sem aplicação parcial                                                                    |
| 4. PostgREST   | `NOTIFY pgrst, 'reload schema'` + restart do contêiner PostgREST quando encontrado                                                                                                                                                     |
| 5. Conferência | Verificação final com marcadores **CONFERIDO/[OK]/[FALHA]**; qualquer item faltando → **exit 40** dizendo qual item                                                                                                                    |

### Idempotência (rodar 2× não falha nem duplica)

- `can_delete_records_row()`: `CREATE OR REPLACE FUNCTION` (nunca duplica) + `REVOKE ALL FROM PUBLIC` + `GRANT EXECUTE` para `authenticated`;
- policies de DELETE: `DROP POLICY IF EXISTS` + `CREATE POLICY` (rodar 2× recria a mesma policy);
- FK `task_audit_task_id_fkey`: `DROP CONSTRAINT IF EXISTS` (se já removida, no-op);
- `REVOKE INSERT, UPDATE, DELETE ON task_audit FROM anon, authenticated` (reexecutar é no-op);
- o trigger `trg_task_audit_immutable` nunca é desativado nem recriado.

### Itens conferidos no final (todos devem dar CONFERIDO)

1. Função `can_delete_records_row` existe no schema `public`;
2. Policy `authenticated_delete_tasks` (DELETE) em `tasks`;
3. Policy `authenticated_delete_cases` (DELETE) em `cases`;
4. Policy `authenticated_delete_clients` (DELETE) em `clients`;
5. O qualificador das 3 policies referencia `can_delete_records_row`;
6. FK `task_audit_task_id_fkey` **ausente**;
7. Nenhum INSERT/UPDATE/DELETE direto de anon/authenticated em `task_audit`;
8. Trigger `trg_task_audit_immutable` presente e **habilitado**.

---

## Códigos de saída

| Código | Significado                                                                        |
| ------ | ---------------------------------------------------------------------------------- |
| 0      | Sucesso — tudo CONFERIDO                                                           |
| 10     | Docker não disponível                                                              |
| 11     | Nenhum contêiner PostgreSQL detectado                                              |
| 12     | Não foi possível eleger o banco de produção (ou `tasks`/`task_audit` inexistentes) |
| 20     | Falha no dump de segurança (nada foi alterado)                                     |
| 30     | Falha ao aplicar o SQL (transação revertida por inteiro)                           |
| 40     | Conferência final falhou (mensagem diz qual item)                                  |

---

## Como validar depois de rodar

1. Como Douglas (Master), em https://sistema.advdouglaspsantos.com.br, pressione **Ctrl+F5**;
2. Exclua o processo com tarefas auditadas: **sem toast vermelho** e o item **não volta** ao recarregar;
3. Exclua uma tarefa com histórico de auditoria: a exclusão deve funcionar;
4. O histórico de auditoria das tarefas excluídas permanece no banco (tombstone), consultável no TaskDialog enquanto a tarefa existir.

## Rollback

O dump de segurança em `/root` contém os **dados** das 5 tabelas. O schema
alterado (policies/FK) pode ser revertido executando o inverso do SQL do script
(recriar a FK e as policies antigas) — mas, se o objetivo era exatamente este
comportamento, mantenha como está.
