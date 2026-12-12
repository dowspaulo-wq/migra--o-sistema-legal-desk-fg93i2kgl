import { useMemo } from 'react'
import { Badge } from '@/components/ui/badge'
import { Skeleton } from '@/components/ui/skeleton'
import {
  fieldLabel,
  isStaticAction,
  type TaskAuditChange,
  type TaskAuditEntry,
} from '@/hooks/use-task-audit'
import { formatSafeDateTime } from '@/lib/utils'

const ACTION_LABELS: Record<TaskAuditEntry['action'], string> = {
  create: 'Tarefa criada',
  update: 'Tarefa editada',
  delete: 'Tarefa excluída',
  entry_create: 'Lançamento de descrição adicionado',
  entry_update: 'Lançamento de descrição editado',
  entry_delete: 'Lançamento de descrição excluído',
}

const ACTION_VARIANTS: Record<
  TaskAuditEntry['action'],
  'default' | 'secondary' | 'destructive' | 'outline'
> = {
  create: 'default',
  update: 'secondary',
  delete: 'destructive',
  entry_create: 'default',
  entry_update: 'secondary',
  entry_delete: 'destructive',
}

function changeLabel(change: TaskAuditChange): string {
  const label = fieldLabel(change.field)

  if (isStaticAction('create') || change.from === undefined || change.from === null) {
    const to = change.toText ?? change.to
    return `${label}: ${typeof to === 'string' ? to : JSON.stringify(to)}`
  }

  if (change.to === undefined || change.to === null) {
    return `${label}: valor removido (antes: ${change.fromText ?? change.from})`
  }

  const from = change.fromText ?? change.from
  const to = change.toText ?? change.to
  const fmt = (v: unknown) => (typeof v === 'string' ? v : JSON.stringify(v))
  return `${label}: ${fmt(from)} → ${fmt(to)}`
}

type TaskAuditHistoryProps = {
  entries: TaskAuditEntry[]
  isLoading?: boolean
  error?: string | null
}

export function TaskAuditHistory({ entries, isLoading, error }: TaskAuditHistoryProps) {
  const sorted = useMemo(
    () => [...entries].sort((a, b) => a.executed_at.localeCompare(b.executed_at)),
    [entries],
  )

  if (isLoading) {
    return (
      <div className="space-y-2 py-2">
        <Skeleton className="h-4 w-3/4" />
        <Skeleton className="h-4 w-1/2" />
        <Skeleton className="h-4 w-2/3" />
      </div>
    )
  }

  if (error) {
    return <p className="py-2 text-sm text-destructive">{error}</p>
  }

  if (!sorted.length) {
    return <p className="py-2 text-sm text-muted-foreground">Nenhum lançamento registrado ainda.</p>
  }

  return (
    <ol className="space-y-3 py-2">
      {sorted.map((entry) => (
        <li key={entry.id} className="border-l-2 border-muted pl-3">
          <div className="flex flex-wrap items-center gap-2">
            <Badge variant={ACTION_VARIANTS[entry.action]}>{ACTION_LABELS[entry.action]}</Badge>
            <span className="text-xs text-muted-foreground">
              {formatSafeDateTime(entry.executed_at)}
            </span>
          </div>
          <p className="mt-1 text-sm">
            <span className="font-medium">{entry.executed_by_name || 'Usuário'}</span>
            {entry.executed_by_email ? (
              <span className="text-muted-foreground"> ({entry.executed_by_email})</span>
            ) : null}
          </p>
          {entry.changes?.length ? (
            <ul className="mt-1 space-y-0.5">
              {entry.changes.map((change, idx) => (
                <li key={idx} className="text-xs text-muted-foreground">
                  {changeLabel(change)}
                </li>
              ))}
            </ul>
          ) : null}
        </li>
      ))}
    </ol>
  )
}
