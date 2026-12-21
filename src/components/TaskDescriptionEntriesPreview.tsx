import { taskEntryPlainText, taskEntrySignature } from '@/hooks/use-tasks-description-entries'

interface TaskDescriptionEntriesPreviewProps {
  entries:
    | {
        content: string
        created_by_name: string | null
        created_at: string
        updated_by_name?: string | null
        updated_at?: string | null
      }[]
    | undefined
}

/**
 * Lançamentos da descrição da tarefa exibidos NO CARD da lista
 * (aba Tarefas do processo e tela geral de Tarefas), antes de abrir o diálogo.
 *
 * Visualmente distinguível do texto fixo da descrição: linha fina separadora
 * e estilo levemente mais claro. Mesma assinatura do diálogo
 * ("Inserido por X em dd/mm/aaaa, hh:mm"), texto sempre puro (sem HTML cru).
 */
export function TaskDescriptionEntriesPreview({ entries }: TaskDescriptionEntriesPreviewProps) {
  if (!entries || entries.length === 0) return null

  return (
    <div className="mt-2 border-t border-border/40 pt-2 space-y-1.5">
      {entries.map((entry, i) => {
        const text = taskEntryPlainText(entry.content)
        return (
          <div key={`${entry.created_at}-${i}`} className="space-y-0.5">
            <p className="whitespace-pre-wrap text-xs text-muted-foreground break-words">{text}</p>
            <p className="text-[11px] text-muted-foreground">{taskEntrySignature(entry)}</p>
          </div>
        )
      })}
    </div>
  )
}
