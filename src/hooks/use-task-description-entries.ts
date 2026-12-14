import { useCallback, useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { useToast } from '@/hooks/use-toast'

/**
 * useTaskDescriptionEntries
 *
 * Carrega e manipula os "lançamentos" da descrição de uma tarefa
 * (tabela public.task_description_entries).
 *
 * Regras (client + servidor via RLS):
 * - qualquer usuário autenticado pode INSERIR lançamento;
 * - só Admin/Master pode EDITAR ou EXCLUIR lançamento antigo.
 * - cada lançamento leva assinatura: autor e datas de inserção/edição
 *   (preenchidas por trigger no banco).
 *
 * taskId só é válido quando é um id uuid real do Supabase (36 chars). Valores
 * provisórios ("none", ids temporários do mock/local) fazem a consulta falhar
 * no servidor (invalid input syntax for uuid) e disparavam o toast
 * "Não foi possível carregar os lançamentos da descrição" ao abrir o
 * formulário — por isso são tratados como "sem lançamentos", sem erro.
 */
export interface TaskDescriptionEntry {
  id: string
  task_id: string
  content: string
  created_by: string | null
  created_by_name: string | null
  created_at: string
  updated_by: string | null
  updated_by_name: string | null
  updated_at: string | null
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

/** Só ids uuid reais do Supabase são consultáveis; qualquer outra coisa, não. */
function isRealUuid(value?: string | null): value is string {
  return typeof value === 'string' && UUID_RE.test(value.trim())
}

export function useTaskDescriptionEntries(taskId?: string | null) {
  const { toast } = useToast()
  const [entries, setEntries] = useState<TaskDescriptionEntry[]>([])
  const [isLoading, setIsLoading] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const load = useCallback(async () => {
    if (!isRealUuid(taskId)) {
      // Tarefa ainda não persistida (id provisório/mock) ou id ausente: nada a
      // carregar — NÃO é erro, não deve disparar o toast de falha.
      setEntries([])
      setError(null)
      return
    }
    setIsLoading(true)
    try {
      const { data, error } = await supabase
        .from('task_description_entries' as any)
        .select('*')
        .eq('task_id', taskId)
        .order('created_at', { ascending: true })

      if (error) throw error
      setEntries((data as any) || [])
      setError(null)
    } catch (err: any) {
      console.error('Erro ao carregar lançamentos da descrição:', err)
      // Sinaliza o erro ao componente (que exibe inline, sem toast duplicado
      // e sem depender do ciclo de vida do toast global).
      setError('Não foi possível carregar os lançamentos da descrição.')
      setEntries([])
    } finally {
      setIsLoading(false)
    }
  }, [taskId])

  useEffect(() => {
    load()
  }, [load])

  /** Insere um novo lançamento (qualquer usuário). */
  const addEntry = useCallback(
    async (content: string): Promise<boolean> => {
      if (!isRealUuid(taskId)) return false
      const clean = content.trim()
      if (!clean) return false

      try {
        const { data, error } = await supabase
          .from('task_description_entries' as any)
          .insert({ task_id: taskId, content: clean })
          .select()
          .single()
        if (error) throw error
        setEntries((prev) => [...prev, data as any])
        return true
      } catch (err: any) {
        console.error('Erro ao inserir lançamento:', err)
        toast({
          title: 'Erro',
          description: err?.message || 'Não foi possível inserir o lançamento.',
          variant: 'destructive',
        })
        return false
      }
    },
    [taskId],
  )

  /** Edita um lançamento existente (só Admin/Master — bloqueado no servidor por RLS). */
  const updateEntry = useCallback(async (id: string, content: string): Promise<boolean> => {
    const clean = content.trim()
    if (!clean) return false
    try {
      const { data, error } = await supabase
        .from('task_description_entries' as any)
        .update({ content: clean })
        .eq('id', id)
        .select()
        .single()
      if (error) throw error
      setEntries((prev) => prev.map((e) => (e.id === id ? (data as any) : e)))
      return true
    } catch (err: any) {
      console.error('Erro ao editar lançamento:', err)
      toast({
        title: 'Erro',
        description: err?.message || 'Apenas Admin/Master pode editar lançamentos antigos.',
        variant: 'destructive',
      })
      return false
    }
  }, [])

  /** Exclui um lançamento (só Admin/Master — bloqueado no servidor por RLS). */
  const deleteEntry = useCallback(async (id: string): Promise<boolean> => {
    try {
      const { error } = await supabase
        .from('task_description_entries' as any)
        .delete()
        .eq('id', id)
      if (error) throw error
      setEntries((prev) => prev.filter((e) => e.id !== id))
      return true
    } catch (err: any) {
      console.error('Erro ao excluir lançamento:', err)
      toast({
        title: 'Erro',
        description: err?.message || 'Apenas Admin/Master pode excluir lançamentos antigos.',
        variant: 'destructive',
      })
      return false
    }
  }, [])

  return { entries, isLoading, error, reload: load, addEntry, updateEntry, deleteEntry }
}
