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

// Campos cujo valor é um id de usuário — resolvido para o NOME ao carregar.
const USER_ID_FIELDS = new Set(['responsibleId', 'completed_by', 'created_by'])

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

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
 *
 * Ids de usuário gravados em `changes` (ex.: responsibleId, completed_by) são
 * resolvidos para o NOME do usuário (tabela profiles). Quando o usuário não
 * existe mais, mantém o id original como fallback.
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
      let list = (data || []) as unknown as TaskAuditEntry[]

      // Resolve ids de usuário em changes para nomes (uma consulta para todos os ids)
      const ids = new Set<string>()
      for (const e of list) {
        for (const ch of e.changes || []) {
          for (const v of [ch.fromText ?? ch.from, ch.toText ?? ch.to]) {
            if (typeof v === 'string' && UUID_RE.test(v)) ids.add(v)
          }
        }
      }
      if (ids.size > 0) {
        const { data: users, error: usersErr } = await supabase
          .from('profiles')
          .select('id, name')
          .in('id', [...ids])
        if (!usersErr && users) {
          const nameById = new Map(users.map((u: any) => [u.id, u.name]))
          list = list.map((e) => ({
            ...e,
            changes: (e.changes || []).map((ch) => ({
              ...ch,
              fromText: resolveText(ch.fromText ?? ch.from, nameById),
              toText: resolveText(ch.toText ?? ch.to, nameById),
            })),
          }))
        }
      }

      setEntries(list)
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

function resolveText(v: unknown, nameById: Map<string, string>): string | null | undefined {
  if (typeof v !== 'string') return v as string | null | undefined
  if (!UUID_RE.test(v)) return v
  return nameById.get(v) ?? v
}

// Reexportado para uso interno dos componentes (campo cujo valor é id de usuário)
export const TASK_AUDIT_USER_FIELDS = USER_ID_FIELDS
