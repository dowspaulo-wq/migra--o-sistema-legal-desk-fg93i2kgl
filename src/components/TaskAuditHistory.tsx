import { useMemo } from 'react'
import { RefreshCw } from 'lucide-react'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Skeleton } from '@/components/ui/skeleton'
import { fieldLabel, type TaskAuditChange, type TaskAuditEntry } from '@/hooks/use-task-audit'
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

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

// Campos cujo valor é um id de usuário — exibimos o NOME em vez do UUID cru.
// Fallback: o valor original (ex.: usuário excluído do sistema).
const USER_FIELDS = new Set(['responsibleId', 'completed_by', 'created_by'])

type ResolveCtx = {
  users?: any[]
  clients?: any[]
  cases?: any[]
}

function displayValue(field: string, value: unknown, ctx: ResolveCtx): string {
  if (value === null || value === undefined) return ''
  const raw = typeof value === 'string' ? value : JSON.stringify(value)
  if (!UUID_RE.test(raw)) return raw

  if (USER_FIELDS.has(field)) {
    const user = ctx.users?.find((u: any) => u.id === raw)
    if (user?.name) return user.name
  }
  if (field === 'clientId') {
    const client = ctx.clients?.find((c: any) => c.id === raw)
    if (client?.name) return client.name
  }
  if (field === 'relatedProcessId') {
    const proc = ctx.cases?.find((c: any) => c.id === raw)
    if (proc?.number || proc?.process_name) return proc.number || proc.process_name
  }
  // Registro antigo/órfão: sem nome resolvido, mantém o valor cru em vez de sumir
  return raw
}

function changeLabel(change: TaskAuditChange, ctx: ResolveCtx): string {
  const label = fieldLabel(change.field)

  // Valor novo somente (criação da tarefa / campo preenchido pela 1ª vez)
  if (change.from === undefined || change.from === null) {
    return `${label}: ${displayValue(change.field, change.toText ?? change.to, ctx)}`
  }

  // Valor removido (ex.: exclusão da tarefa ou campo zerado)
  if (change.to === undefined || change.to === null) {
    if (change.fromText && !change.toText) {
      return `${label}: ${displayValue(change.field, change.fromText, ctx)}`
    }
    return `${label}: valor removido (antes: ${displayValue(change.field, change.fromText ?? change.from, ctx)})`
  }

  // Edição: anterior → novo
  return `${label}: ${displayValue(change.field, change.fromText ?? change.from, ctx)} → ${displayValue(change.field, change.toText ?? change.to, ctx)}`
}

type TaskAuditHistoryProps = {
  entries: TaskAuditEntry[]
  isLoading?: boolean
  error?: string | null
  users?: any[]
  clients?: any[]
  cases?: any[]
  onReload?: () => void
}

export function TaskAuditHistory({
  entries,
  isLoading,
  error,
  users,
  clients,
  cases,
  onReload,
}: TaskAuditHistoryProps) {
  const ctx = useMemo<ResolveCtx>(() => ({ users, clients, cases }), [users, clients, cases])

  const sorted = useMemo(
    () => [...entries].sort((a, b) => a.executed_at.localeCompare(b.executed_at)),
    [entries],
  )

  return (
    <div className="space-y-1 py-2">
      <div className="flex justify-end">
        {onReload ? (
          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="h-7 gap-1.5 text-xs text-muted-foreground"
            onClick={onReload}
            disabled={isLoading}
          >
            <RefreshCw className="h-3.5 w-3.5" aria-hidden="true" />
            Atualizar
          </Button>
        ) : null}
      </div>
      {isLoading ? (
        <div className="space-y-2 py-2">
          <Skeleton className="h-4 w-3/4" />
          <Skeleton className="h-4 w-1/2" />
          <Skeleton className="h-4 w-2/3" />
        </div>
      ) : error ? (
        <p className="py-2 text-sm text-destructive">{error}</p>
      ) : !sorted.length ? (
        <p className="py-2 text-sm text-muted-foreground">Nenhum lançamento registrado ainda.</p>
      ) : (
        <ol className="space-y-3 pb-2">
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
                      {changeLabel(change, ctx)}
                    </li>
                  ))}
                </ul>
              ) : null}
            </li>
          ))}
        </ol>
      )}
    </div>
  )
}
