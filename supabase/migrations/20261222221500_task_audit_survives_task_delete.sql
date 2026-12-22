-- Correção do erro ao excluir processo/tarefa com histórico de auditoria:
--   "insert or update on table "task_audit" violates foreign key constraint
--    "task_audit_task_id_fkey""
--
-- Causa: a FK task_audit.task_id → tasks ON DELETE CASCADE apaga os registros de
-- auditoria junto com a tarefa, mas o trigger de imutabilidade
-- (trg_task_audit_immutable, 20261212110000) bloqueia TODO DELETE em task_audit —
-- inclusive o DELETE gerado pela própria cascata da FK. Resultado: excluir
-- processo (com tarefas auditadas) ou tarefa auditada falha no banco.
--
-- Solução escolhida: a auditoria sobrevive à tarefa (tombstone).
-- 1. A FK é removida: nada em cascata apaga task_audit, e o histórico de uma
--    tarefa excluída continua preservado no banco (imutável).
-- 2. O trigger de imutabilidade permanece exatamente como está: UPDATE e DELETE
--    diretos continuam bloqueados ("registros de auditoria sao imutaveis").
-- 3. O RLS de task_audit continua sem policies de escrita para authenticated;
--    como defesa em profundidade, os privilégios diretos de INSERT/UPDATE/DELETE
--    são revogados de anon/authenticated (o log é gravado pelo trigger
--    SECURITY DEFINER, que roda com os privilégios do owner e não é afetado).
--
-- Nenhum dado é alterado ou apagado: os registros existentes
-- (incluindo o de teste "TESTE AUDITORIA EDITADO") permanecem intactos.

ALTER TABLE public.task_audit
  DROP CONSTRAINT IF EXISTS task_audit_task_id_fkey;

REVOKE INSERT, UPDATE, DELETE ON public.task_audit FROM anon, authenticated;
