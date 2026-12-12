import { useCallback, useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase/client'

export type TaskAuditChange = {
  field: string
  from?: unknown
  to?: unknown
  fromText?: string | null
  toText?: string | null
}

export type TaskAuditEntry = {
  id: string
  task_id: string
  action: 'create' | 'update' | 'delete' | 'entry_create' | 'entry_update' | 'entry_delete'
  executed_by: string | null
  executed_by_name: string | null
  executed_by_email: string | null
  executed_at: string
  changes: TaskAuditChange[]
}

const FIELD_LABELS: Record<string, string> = {
  title: 'Título',
  description: 'Descrição',
  dueDate: 'Data de Vencimento',
  priority: 'Prioridade',
  status: 'Status',
  type: 'Tipo',
  responsibleId: 'Responsável',
  clientId: 'Cliente Relacionado',
  relatedProcessId: 'Processo Relacionado',
  internalNotes: 'Anotações Internas',
  prazoLimite: 'Prazo Limite',
  completed_by: 'Concluída por',
  created_by: 'Criada por',
  content: 'Conteúdo',
}

const STATIC_ACTIONS = new Set(['create', 'delete', 'entry_create', 'entry_delete'])

export function fieldLabel(field: string): string {
  return FIELD_LABELS[field] || field
}

export function isStaticAction(action: TaskAuditEntry['action']): boolean {
  return STATIC_ACTIONS.has(action)
}

/**
 * Carrega o histórico de auditoria ("assinaturas") de uma tarefa.
 * Os registros são gerados automaticamente por trigger no banco
 * (tabela task_audit, imutável — sem INSERT/UPDATE/DELETE pela interface).
 */
export function useTaskAudit(taskId: string | null | undefined) {
  const [entries, setEntries] = useState<TaskAuditEntry[]>([])
  const [isLoading, setIsLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const load = useCallback(async (id: string) => {
    setIsLoading(true)
    setError(null)
    try {
      const { data, error: err } = await supabase
        .from('task_audit')
        .select(
          'id, task_id, action, executed_by, executed_by_name, executed_by_email, executed_at, changes',
        )
        .eq('task_id', id)
        .order('executed_at', { ascending: true })
        .limit(200)

      if (err) throw err
      setEntries((data || []) as unknown as TaskAuditEntry[])
    } catch (err: any) {
      setError(err?.message || 'Erro ao carregar o histórico')
      setEntries([])
    } finally {
      setIsLoading(false)
    }
  }, [])

  useEffect(() => {
    if (taskId) {
      load(taskId)
    } else {
      setEntries([])
      setError(null)
    }
  }, [taskId, load])

  return { entries, isLoading, error, reload: () => taskId && load(taskId) }
}
