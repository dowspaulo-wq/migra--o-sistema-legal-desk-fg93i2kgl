import { useEffect, useState } from 'react'
import { supabase } from '@/lib/supabase/client'
import { formatSafeDateTime, stripHtml } from '@/lib/utils'

/**
 * Carga em LOTE dos lançamentos da descrição das tarefas
 * (tabela public.task_description_entries) para exibição nos cards
 * das listas de tarefas (aba Tarefas do processo e tela geral de Tarefas),
 * ANTES de abrir o diálogo da tarefa.
 *
 * Performance: UMA consulta por lista carregada — select ... in (ids) —
 * compartilhada com todos os cards da página (nada de consulta por tarefa).
 *
 * Assinatura e renderização de texto puro espelham o que o diálogo mostra
 * (TaskDescriptionEntriesList): lançamentos antigos com HTML de editor rico
 * são exibidos como texto limpo (stripHtml).
 */
export interface TaskEntriesByTask {
  [taskId: string]: {
    content: string
    created_by_name: string | null
    created_at: string
    updated_by_name: string | null
    updated_at: string | null
  }[]
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

function isRealUuid(value?: string | null): value is string {
  return typeof value === 'string' && UUID_RE.test(value.trim())
}

/** Texto puro de um lançamento (HTML de editor rico vira texto, como no diálogo). */
export function taskEntryPlainText(content?: string | null): string {
  const raw = (content || '').trim()
  return /<[^>]+>|&[a-z]+;/i.test(raw) ? stripHtml(raw) : raw
}

/** Assinatura do lançamento, igual à do diálogo ("Inserido por X em dd/mm/aaaa, hh:mm"). */
export function taskEntrySignature(entry: {
  created_by_name: string | null
  created_at: string
  updated_by_name?: string | null
  updated_at?: string | null
}): string {
  if (entry.updated_at && (entry.updated_by_name || entry.updated_at)) {
    return `Editado por ${entry.updated_by_name || 'Usuário'} em ${formatSafeDateTime(entry.updated_at)}`
  }
  return `Inserido por ${entry.created_by_name || 'Usuário'} em ${formatSafeDateTime(entry.created_at)}`
}

/**
 * Busca os lançamentos das tarefas da lista em UMA consulta.
 * `version` força o recarregamento (invalidação) quando o diálogo
 * adiciona/edita/exclui um lançamento e é fechado.
 */
export function useTasksDescriptionEntries(
  taskIds: string[],
  version: number = 0,
): { entriesByTask: TaskEntriesByTask; isLoading: boolean } {
  const [entriesByTask, setEntriesByTask] = useState<TaskEntriesByTask>({})
  const [isLoading, setIsLoading] = useState(false)

  const idsKey = taskIds.filter(isRealUuid).sort().join(',')

  useEffect(() => {
    const ids = idsKey ? idsKey.split(',') : []
    if (ids.length === 0) {
      setEntriesByTask({})
      return
    }

    let cancelled = false
    setIsLoading(true)
    ;(async () => {
      try {
        const { data, error } = await supabase
          .from('task_description_entries' as any)
          .select('task_id, content, created_by_name, created_at, updated_by_name, updated_at')
          .in('task_id', ids)
          .order('created_at', { ascending: true })

        if (cancelled) return
        if (error) throw error

        const map: TaskEntriesByTask = {}
        for (const row of (data as any) || []) {
          const tid = (row as any).task_id as string
          if (!map[tid]) map[tid] = []
          map[tid].push(row)
        }
        setEntriesByTask(map)
      } catch (err) {
        console.error('Erro ao carregar lançamentos das tarefas:', err)
        if (!cancelled) setEntriesByTask({})
      } finally {
        if (!cancelled) setIsLoading(false)
      }
    })()

    return () => {
      cancelled = true
    }
  }, [idsKey, version])

  return { entriesByTask, isLoading }
}
