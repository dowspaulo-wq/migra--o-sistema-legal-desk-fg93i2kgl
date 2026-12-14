-- 20261214120000_reload_pgrst_schema_cache.sql
--
-- Força o reload do cache de schema do PostgREST (pgrst).
--
-- Contexto: a migration 20261212110000_task_audit.sql criou a tabela
-- public.task_audit no projeto cloud dagtlwojkqyivnjgveda, mas o PostgREST
-- ainda respondia "Could not find the table 'public.task_audit' in the schema
-- cache" ao abrir o formulário de uma tarefa. Recarregar o schema cache faz o
-- endpoint REST enxergar a tabela sem reiniciar o serviço.
--
-- Observação: o PostgreSQL não aceita NOTIFY dentro de uma transação? Aceita —
-- mas o executor de migrations roda cada arquivo em transação própria, e o
-- NOTIFY é entregue no commit, que é exatamente o que queremos (o pgrst
-- recarrega ao receber a notificação).

NOTIFY pgrst, 'reload schema';
