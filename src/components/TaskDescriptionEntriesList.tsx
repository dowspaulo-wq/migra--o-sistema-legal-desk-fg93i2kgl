import { useEffect, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Textarea } from '@/components/ui/textarea'
import { Label } from '@/components/ui/label'
import {
  Dialog,
  DialogContent,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from '@/components/ui/dialog'
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from '@/components/ui/alert-dialog'
import { Plus, Pencil, Trash2, Loader2, AlertCircle } from 'lucide-react'
import { formatSafeDateTime, stripHtml } from '@/lib/utils'
import { Alert, AlertDescription, AlertTitle } from '@/components/ui/alert'
import { canEditTaskEntry } from '@/lib/permissions'
import {
  useTaskDescriptionEntries,
  type TaskDescriptionEntry,
} from '@/hooks/use-task-description-entries'
import useLegalStore from '@/stores/useLegalStore'

interface TaskDescriptionEntriesListProps {
  taskId?: string | null
  /** Texto antigo da descrição (coluna tasks.description) — exibido como 1º lançamento, sem apagar. */
  legacyDescription?: string | null
}

/**
 * Lista cronológica de lançamentos da descrição da tarefa
 * (substitui o textarea livre; tabela task_description_entries).
 *
 * Regras: qualquer usuário ADICIONA; editar/excluir lançamento antigo é só Admin/Master
 * (canEditTaskEntry — bloqueado também no servidor por RLS).
 */
export function TaskDescriptionEntriesList({
  taskId,
  legacyDescription,
}: TaskDescriptionEntriesListProps) {
  const { state } = useLegalStore()
  const currentUser = state?.currentUser
  const canEditOld = canEditTaskEntry(currentUser)

  const { entries, isLoading, error, reload, addEntry, updateEntry, deleteEntry } =
    useTaskDescriptionEntries(taskId)

  const [newContent, setNewContent] = useState('')
  const [isSaving, setIsSaving] = useState(false)
  const [editingId, setEditingId] = useState<string | null>(null)
  const [editContent, setEditContent] = useState('')
  const [deletingEntry, setDeletingEntry] = useState<TaskDescriptionEntry | null>(null)

  // Quando o diálogo abre (taskId muda), limpa o rascunho do novo lançamento
  useEffect(() => {
    setNewContent('')
    setEditingId(null)
  }, [taskId])

  // Texto antigo da descrição em HTML cru (ex.: de editor rico) também é exibido limpo.
  const legacyRaw = (legacyDescription || '').trim()
  const hasLegacy = Boolean(legacyRaw)
  const legacyText = /<[^>]+>|&[a-z]+;/i.test(legacyRaw) ? stripHtml(legacyRaw) : legacyRaw

  const handleAdd = async () => {
    const clean = newContent.trim()
    if (!clean || !taskId || isSaving) return
    setIsSaving(true)
    const ok = await addEntry(clean)
    setIsSaving(false)
    if (ok) {
      setNewContent('')
      reload()
    }
  }

  const handleStartEdit = (entry: TaskDescriptionEntry) => {
    setEditingId(entry.id)
    setEditContent(entry.content)
  }

  /**
   * Lançamentos antigos podem ter sido gravados com marcação HTML (ex.: de um
   * editor rico) — o CSS inline de Tailwind (--tw-*) vira texto visível na
   * listagem, como no bug relatado. Renderiza sempre como texto puro.
   */
  const entryText = (entry: TaskDescriptionEntry) => {
    const raw = entry.content || ''
    return /<[^>]+>|&[a-z]+;/i.test(raw) ? stripHtml(raw) : raw
  }

  const handleSaveEdit = async () => {
    if (!editingId) return
    const ok = await updateEntry(editingId, editContent)
    if (ok) {
      setEditingId(null)
      setEditContent('')
      reload()
    }
  }

  const handleConfirmDelete = async () => {
    if (!deletingEntry) return
    const ok = await deleteEntry(deletingEntry.id)
    setDeletingEntry(null)
    if (ok) reload()
  }

  const signature = (entry: TaskDescriptionEntry) => {
    if (entry.updated_at && (entry.updated_by || entry.updated_by_name)) {
      return `Editado por ${entry.updated_by_name || 'Usuário'} em ${formatSafeDateTime(entry.updated_at)}`
    }
    return `Inserido por ${entry.created_by_name || 'Usuário'} em ${formatSafeDateTime(entry.created_at)}`
  }

  return (
    <div className="space-y-3">
      {/* Conteúdo antigo da descrição (texto livre) aparece como 1º lançamento, assinado pelo sistema */}
      {hasLegacy && (
        <div className="rounded-md border bg-muted/40 p-3 text-sm space-y-1">
          <p className="whitespace-pre-wrap">{legacyText}</p>
          <p className="text-xs text-muted-foreground">Inserido por sistema</p>
        </div>
      )}

      {isLoading && entries.length === 0 && !hasLegacy && (
        <div className="flex items-center gap-2 text-sm text-muted-foreground">
          <Loader2 className="h-4 w-4 animate-spin" /> Carregando lançamentos...
        </div>
      )}

      {!isLoading && !error && entries.length === 0 && !hasLegacy && (
        <p className="text-sm text-muted-foreground">Nenhum lançamento ainda.</p>
      )}

      {error && (
        <Alert variant="destructive" role="alert">
          <AlertCircle className="h-4 w-4" />
          <AlertTitle>Não foi possível carregar os lançamentos da descrição.</AlertTitle>
          <AlertDescription>
            Verifique sua conexão e tente novamente.
            <Button type="button" variant="outline" size="sm" className="ml-2" onClick={reload}>
              Tentar novamente
            </Button>
          </AlertDescription>
        </Alert>
      )}

      <ul className="space-y-2" aria-busy={isLoading}>
        {entries.map((entry) => (
          <li key={entry.id} className="rounded-md border p-3 text-sm space-y-1">
            {editingId === entry.id ? (
              <div className="space-y-2">
                <Textarea
                  aria-label="Editar lançamento"
                  value={editContent}
                  onChange={(e) => setEditContent(e.target.value)}
                  rows={4}
                />
                <div className="flex gap-2 justify-end">
                  <Button
                    type="button"
                    variant="outline"
                    size="sm"
                    onClick={() => {
                      setEditingId(null)
                      setEditContent('')
                    }}
                  >
                    Cancelar
                  </Button>
                  <Button type="button" size="sm" onClick={handleSaveEdit}>
                    Salvar
                  </Button>
                </div>
              </div>
            ) : (
              <>
                <p className="whitespace-pre-wrap">{entryText(entry)}</p>
                <div className="flex items-center justify-between gap-2">
                  <p className="text-xs text-muted-foreground">{signature(entry)}</p>
                  {canEditOld && (
                    <div className="flex gap-1 shrink-0">
                      <Button
                        type="button"
                        variant="ghost"
                        size="icon"
                        className="h-7 w-7"
                        aria-label="Editar lançamento"
                        title="Editar"
                        onClick={() => handleStartEdit(entry)}
                      >
                        <Pencil className="h-3.5 w-3.5" />
                      </Button>
                      <Button
                        type="button"
                        variant="ghost"
                        size="icon"
                        className="h-7 w-7 text-red-500"
                        aria-label="Excluir lançamento"
                        title="Excluir"
                        onClick={() => setDeletingEntry(entry)}
                      >
                        <Trash2 className="h-3.5 w-3.5" />
                      </Button>
                    </div>
                  )}
                </div>
              </>
            )}
          </li>
        ))}
      </ul>

      <div className="space-y-2">
        <Label htmlFor="new-task-entry">Novo lançamento</Label>
        <Textarea
          id="new-task-entry"
          value={newContent}
          onChange={(e) => setNewContent(e.target.value)}
          placeholder="Escreva um lançamento para a descrição da tarefa..."
          rows={3}
        />
        <div className="flex justify-end">
          <Button
            type="button"
            size="sm"
            onClick={handleAdd}
            disabled={isSaving || !newContent.trim() || !taskId}
          >
            {isSaving ? (
              <Loader2 className="h-4 w-4 mr-2 animate-spin" />
            ) : (
              <Plus className="h-4 w-4 mr-2" />
            )}
            Adicionar lançamento
          </Button>
        </div>
      </div>

      <AlertDialog open={!!deletingEntry} onOpenChange={(o) => !o && setDeletingEntry(null)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Excluir lançamento?</AlertDialogTitle>
            <AlertDialogDescription>
              Esta ação removerá o lançamento permanentemente.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction
              className="bg-red-600 hover:bg-red-700"
              onClick={handleConfirmDelete}
            >
              Excluir
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  )
}
