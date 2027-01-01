import { useState, useEffect } from 'react'
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from '@/components/ui/dialog'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Check } from 'lucide-react'
import useLegalStore from '@/stores/useLegalStore'
import { isTaskDone, canonicalTaskStatus } from '@/lib/taskStatus'
import { TaskDescriptionEntriesList } from '@/components/TaskDescriptionEntriesList'
import { TaskAuditHistory } from '@/components/TaskAuditHistory'
import { useTaskAudit } from '@/hooks/use-task-audit'
import { canEditPrazoLimite } from '@/lib/permissions'
import { canCompleteTask } from '@/lib/user-permissions'

const TASK_DRAFT_KEY = 'task_draft'

// Converte 'YYYY-MM-DD' (ou Date) para Date local meia-noite, evitando comparação de strings
// e problemas de fuso (new Date('YYYY-MM-DD') é UTC e pode deslocar um dia).
const parseDateOnly = (value: any): Date | null => {
  if (!value) return null
  if (value instanceof Date) {
    return isNaN(value.getTime())
      ? null
      : new Date(value.getFullYear(), value.getMonth(), value.getDate())
  }
  const str = String(value).trim()
  const m = str.match(/^(\d{4})-(\d{2})-(\d{2})/)
  if (m) {
    return new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]))
  }
  const d = new Date(str)
  return isNaN(d.getTime()) ? null : new Date(d.getFullYear(), d.getMonth(), d.getDate())
}

const loadDraft = (): Partial<any> | null => {
  try {
    const raw = localStorage.getItem(TASK_DRAFT_KEY)
    return raw ? JSON.parse(raw) : null
  } catch {
    return null
  }
}

const saveDraft = (data: any) => {
  try {
    localStorage.setItem(TASK_DRAFT_KEY, JSON.stringify(data))
  } catch {
    /* intentionally ignored */
  }
}

const clearDraft = () => {
  try {
    localStorage.removeItem(TASK_DRAFT_KEY)
  } catch {
    /* intentionally ignored */
  }
}

export function TaskDialog({
  open,
  onOpenChange,
  data,
  onSave,
  onDelete,
  users,
  currentUser,
  clients,
  cases,
  settings,
}: any) {
  const { state } = useLegalStore()
  const effectiveUser = currentUser || state?.currentUser
  const currentUserRole = (effectiveUser?.role || state?.currentUser?.role || '')
    .trim()
    .toLowerCase()
  const isAdmin = ['admin', 'adm'].includes(currentUserRole) || canEditPrazoLimite(effectiveUser)
  const canEditPrazo = canEditPrazoLimite(effectiveUser)

  const [formData, setFormData] = useState<any>({})
  const [errors, setErrors] = useState<Record<string, string>>({})
  const [submitAttempted, setSubmitAttempted] = useState(false)

  // Histórico de auditoria (assinaturas): carregado automaticamente para tarefas existentes
  const isExistingTask = open && !formData.isNew && !!data?.id
  const audit = useTaskAudit(isExistingTask ? data?.id : null)
  const reloadAudit = audit.reload
  // Versão do histórico: incrementada após cada salvamento para recarregar
  // a auditoria (o registro novo é gravado por trigger no banco, e sem isso
  // o histórico exibia só as entradas carregadas na abertura do diálogo).
  const [auditVersion, setAuditVersion] = useState(0)
  useEffect(() => {
    if (open && !formData.isNew && data?.id) {
      reloadAudit()
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [open, data?.id, auditVersion])

  useEffect(() => {
    if (open && data) {
      setErrors({})
      setSubmitAttempted(false)
      if (data.isNew) {
        const draft = loadDraft()
        if (draft) {
          setFormData({
            id: undefined,
            title: draft.title || '',
            description: draft.description || '',
            dueDate: draft.dueDate || '',
            prazoLimite: draft.prazoLimite || '',
            status: 'Pendente',
            priority: draft.priority || 'Baixa',
            responsibleId: draft.responsibleId || '',
            relatedProcessId: data.lockedProcessId || draft.relatedProcessId || '',
            type: draft.type || 'Outro',
            clientId: data.lockedClientId || draft.clientId || '',
            internalNotes: draft.internalNotes || '',
            isNew: true,
          })
          return
        }
      }

      setFormData({
        id: data.id,
        title: data.title || '',
        description: data.description || '',
        dueDate: data.dueDate || '',
        prazoLimite: data.prazoLimite || '',
        status: canonicalTaskStatus(data.status || 'Pendente'),
        priority: data.priority || 'Baixa',
        responsibleId: data.responsibleId || '',
        relatedProcessId: data.relatedProcessId || '',
        type: data.type || 'Outro',
        clientId: data.clientId || '',
        internalNotes: data.internalNotes || '',
        isNew: data.isNew || false,
      })
    }
  }, [open, data])

  useEffect(() => {
    if (open && formData.isNew && formData.title !== undefined) {
      saveDraft({
        title: formData.title,
        description: formData.description,
        dueDate: formData.dueDate,
        prazoLimite: formData.prazoLimite,
        priority: formData.priority,
        responsibleId: formData.responsibleId,
        relatedProcessId: formData.relatedProcessId,
        type: formData.type,
        clientId: formData.clientId,
        internalNotes: formData.internalNotes,
      })
    }
  }, [formData, open])

  const validateFields = (current: any) => {
    const errs: Record<string, string> = {}
    if (!current.title || !current.title.trim()) {
      errs.title = 'Título é obrigatório.'
    }
    if (!current.dueDate || !current.dueDate.trim()) {
      errs.dueDate = 'Data de vencimento é obrigatória.'
    }
    if (!current.priority || !current.priority.trim()) {
      errs.priority = 'Prioridade é obrigatória.'
    }
    if (!current.status || !current.status.trim()) {
      errs.status = 'Status é obrigatório.'
    }
    if (!current.type || !current.type.trim()) {
      errs.type = 'Tipo de tarefa é obrigatório.'
    }
    if (!current.responsibleId || !current.responsibleId.trim()) {
      errs.responsibleId = 'Responsável é obrigatório.'
    }
    if (!current.clientId || current.clientId === 'none' || !String(current.clientId).trim()) {
      errs.clientId = 'Cliente relacionado é obrigatório.'
    }
    // Tarefas do tipo Onboarding são vinculadas SOMENTE ao cliente, sem exigir processo
    const isOnboarding =
      String(current.type || '')
        .trim()
        .toLowerCase() === 'onboarding'
    if (
      !isOnboarding &&
      (!current.relatedProcessId ||
        current.relatedProcessId === 'none' ||
        !String(current.relatedProcessId).trim())
    ) {
      errs.relatedProcessId = 'Processo relacionado é obrigatório.'
    }
    // Trava: Data de Vencimento deve ser anterior ou igual ao Prazo limite.
    // Prazo limite vazio => validação não se aplica.
    const prazoLimite = String(current.prazoLimite || '').trim()
    if (prazoLimite && current.dueDate) {
      const due = parseDateOnly(current.dueDate)
      const prazo = parseDateOnly(prazoLimite)
      if (due && prazo && due.getTime() > prazo.getTime()) {
        errs.prazoLimite = 'A Data de Vencimento não pode ser posterior ao Prazo limite.'
      }
    }
    return errs
  }

  const handleFieldChange = (field: string, value: any) => {
    const updated = { ...formData, [field]: value }
    setFormData(updated)
    if (submitAttempted) {
      setErrors(validateFields(updated))
    }
  }

  const handleSave = () => {
    setSubmitAttempted(true)
    const errs = validateFields(formData)
    setErrors(errs)
    if (Object.keys(errs).length > 0) {
      return
    }

    const { isNew, ...rawPayload } = formData
    const payload = { ...rawPayload }

    // Normaliza campos UUID: strings vazias, apenas espaços ou 'none' tornam-se null
    const normalizeUuid = (val: any) => {
      if (val === undefined || val === null) return null
      const str = String(val).trim()
      if (!str || str === 'none' || str === 'undefined' || str === 'null') return null
      return str
    }

    payload.clientId = normalizeUuid(payload.clientId)
    payload.relatedProcessId = normalizeUuid(payload.relatedProcessId)
    payload.responsibleId = normalizeUuid(payload.responsibleId)

    // Prazo limite: editável somente por Admin/Master — Colaborador não altera o valor existente
    if (!canEditPrazo) {
      payload.prazoLimite = data?.prazoLimite || null
    }
    if ('created_by' in payload) {
      payload.created_by = normalizeUuid(payload.created_by)
    }
    if ('completed_by' in payload) {
      payload.completed_by = normalizeUuid(payload.completed_by)
    }

    if (payload.status) {
      payload.status = canonicalTaskStatus(payload.status)
    }
    if (isNew) clearDraft()
    onSave(payload)
    onOpenChange(false)
    // Recarrega o histórico de auditoria após salvar: o registro novo é gravado
    // por trigger no banco e sem isso a lista exibia só as entradas antigas.
    if (!isNew && data?.id) {
      setAuditVersion((v) => v + 1)
    }
  }

  const handleCancel = () => {
    if (formData.isNew) clearDraft()
    onOpenChange(false)
  }

  const isCompleted = isTaskDone(formData.status)
  const isOnboardingType =
    String(formData.type || '')
      .trim()
      .toLowerCase() === 'onboarding'

  // Lista de tipos de tarefa: se for uma tarefa Onboarding existente ou gerada, inclui 'Onboarding' na lista
  const availableTaskTypes = (() => {
    const base = settings?.taskTypes || ['Outro']
    if (isOnboardingType && !base.includes('Onboarding')) {
      return ['Onboarding', ...base]
    }
    return base
  })()

  const availableUsers = (users || [])
    .filter((u: any) => {
      // Usuário ativo
      if (u.is_active !== false) return true
      // Preserva usuário atual atribuído mesmo se inativo para não corromper dado ao abrir/salvar
      if (formData.responsibleId && u.id === formData.responsibleId) return true
      return false
    })
    .sort((a: any, b: any) => (a.name || '').localeCompare(b.name || ''))

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-2xl max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>{formData.isNew ? 'Nova Tarefa' : 'Editar Tarefa'}</DialogTitle>
        </DialogHeader>

        <div className="grid gap-4 py-4">
          {!formData.isNew && (
            <div className="flex justify-between items-center bg-slate-50 p-3 rounded-md border">
              <span className="text-sm font-medium text-slate-700">Status da Tarefa</span>
              {(() => {
                const currentUserId = state.currentUser?.id || ''
                const canComplete = canCompleteTask(
                  (state.currentUser as any)?.permissions,
                  currentUserId,
                  formData.responsibleId,
                )

                if (!canComplete && !isCompleted) {
                  return (
                    <div className="text-sm text-red-600 font-medium">
                      Você não pode concluir tarefas de outro colaborador.
                    </div>
                  )
                }

                return (
                  <Button
                    variant={isCompleted ? 'default' : 'outline'}
                    className={isCompleted ? 'bg-green-600 hover:bg-green-700 text-white' : ''}
                    onClick={() =>
                      setFormData((prev: any) => ({
                        ...prev,
                        status: isCompleted ? 'Pendente' : 'Concluída',
                      }))
                    }
                  >
                    <Check className="h-4 w-4 mr-2" />
                    {isCompleted ? 'Concluída' : 'Marcar como Concluída'}
                  </Button>
                )
              })()}
            </div>
          )}

          <div className="space-y-2">
            <Label className="flex items-center gap-1 font-medium">
              Título <span className="text-red-500 font-bold">*</span>
            </Label>
            <Input
              value={formData.title}
              onChange={(e) => handleFieldChange('title', e.target.value)}
              className={errors.title ? 'border-red-500 focus-visible:ring-red-500' : ''}
              placeholder="Digite o título da tarefa..."
            />
            {errors.title && <p className="text-xs text-red-500 font-medium">{errors.title}</p>}
          </div>

          <div className="grid grid-cols-2 gap-4">
            <div className="space-y-2">
              <Label className="flex items-center gap-1 font-medium">
                Data de Vencimento <span className="text-red-500 font-bold">*</span>
              </Label>
              <Input
                type="date"
                value={formData.dueDate}
                onChange={(e) => handleFieldChange('dueDate', e.target.value)}
                className={errors.dueDate ? 'border-red-500 focus-visible:ring-red-500' : ''}
              />
              {errors.dueDate && (
                <p className="text-xs text-red-500 font-medium">{errors.dueDate}</p>
              )}
            </div>
            <div className="space-y-2">
              <Label htmlFor="task-prazo-limite" className="flex items-center gap-1 font-medium">
                Prazo limite
                {!canEditPrazo && (
                  <span className="text-xs text-muted-foreground font-normal">
                    (somente Admin/Master edita)
                  </span>
                )}
              </Label>
              <Input
                id="task-prazo-limite"
                type="date"
                value={formData.prazoLimite || ''}
                onChange={(e) => handleFieldChange('prazoLimite', e.target.value)}
                disabled={!canEditPrazo}
                className={errors.prazoLimite ? 'border-red-500 focus-visible:ring-red-500' : ''}
              />
              {errors.prazoLimite && (
                <p className="text-xs text-red-500 font-medium">{errors.prazoLimite}</p>
              )}
            </div>
            <div className="space-y-2">
              <Label className="flex items-center gap-1 font-medium">
                Prioridade <span className="text-red-500 font-bold">*</span>
              </Label>
              <Select
                value={formData.priority}
                onValueChange={(v) => handleFieldChange('priority', v)}
              >
                <SelectTrigger
                  className={errors.priority ? 'border-red-500 focus-visible:ring-red-500' : ''}
                >
                  <SelectValue placeholder="Selecione..." />
                </SelectTrigger>
                <SelectContent>
                  {['Baixa', 'Média', 'Alta', 'Urgente'].map((p) => (
                    <SelectItem key={p} value={p}>
                      {p}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              {errors.priority && (
                <p className="text-xs text-red-500 font-medium">{errors.priority}</p>
              )}
            </div>
          </div>

          <div className="grid grid-cols-2 gap-4">
            <div className="space-y-2">
              <Label className="flex items-center gap-1 font-medium">
                Status <span className="text-red-500 font-bold">*</span>
              </Label>
              <Select
                value={formData.status}
                onValueChange={(v) => handleFieldChange('status', v)}
                disabled={
                  isCompleted ||
                  (() => {
                    const respUser = users?.find((u: any) => u.id === formData.responsibleId)
                    const isColaborador = !isAdmin
                    const isRespAdmin = ['admin', 'adm'].includes(
                      (respUser?.role || '').toLowerCase(),
                    )
                    return isColaborador && isRespAdmin
                  })()
                }
              >
                <SelectTrigger
                  className={errors.status ? 'border-red-500 focus-visible:ring-red-500' : ''}
                >
                  <SelectValue placeholder="Selecione..." />
                </SelectTrigger>
                <SelectContent>
                  {(() => {
                    const baseStatuses: string[] =
                      settings?.taskStatuses && settings.taskStatuses.length > 0
                        ? settings.taskStatuses
                        : ['Pendente', 'Em andamento', 'Atrasada']

                    // Mapeia para status canônico e deduplica mantendo a ordem
                    const list: string[] = []
                    const seen = new Set<string>()

                    for (const s of baseStatuses) {
                      const canon = canonicalTaskStatus(s)
                      const key = canon.toLowerCase()
                      if (!seen.has(key)) {
                        seen.add(key)
                        list.push(canon)
                      }
                    }

                    // Garante 'Pendente' e 'Concluída' como opções conhecidas
                    if (!seen.has('pendente')) {
                      seen.add('pendente')
                      list.unshift('Pendente')
                    }
                    if (!seen.has('concluida')) {
                      seen.add('concluida')
                      list.push('Concluída')
                    }

                    // Se a tarefa tiver um status customizado que ainda não está na lista, adiciona
                    if (formData.status) {
                      const currentCanon = canonicalTaskStatus(formData.status)
                      const currentKey = currentCanon.toLowerCase()
                      if (!seen.has(currentKey)) {
                        seen.add(currentKey)
                        list.push(currentCanon)
                      }
                    }

                    return list.map((s) => (
                      <SelectItem key={s} value={s}>
                        {s}
                      </SelectItem>
                    ))
                  })()}
                </SelectContent>
              </Select>
              {errors.status && <p className="text-xs text-red-500 font-medium">{errors.status}</p>}
            </div>
            <div className="space-y-2">
              <Label className="flex items-center gap-1 font-medium">
                Tipo <span className="text-red-500 font-bold">*</span>
              </Label>
              <Select value={formData.type} onValueChange={(v) => handleFieldChange('type', v)}>
                <SelectTrigger
                  className={errors.type ? 'border-red-500 focus-visible:ring-red-500' : ''}
                >
                  <SelectValue placeholder="Selecione..." />
                </SelectTrigger>
                <SelectContent>
                  {availableTaskTypes.map((t: string) => (
                    <SelectItem key={t} value={t}>
                      {t}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
              {errors.type && <p className="text-xs text-red-500 font-medium">{errors.type}</p>}
            </div>
          </div>

          <div className="space-y-2">
            <Label className="flex items-center gap-1 font-medium">
              Responsável <span className="text-red-500 font-bold">*</span>
            </Label>
            <Select
              value={formData.responsibleId}
              onValueChange={(v) => handleFieldChange('responsibleId', v)}
            >
              <SelectTrigger
                className={errors.responsibleId ? 'border-red-500 focus-visible:ring-red-500' : ''}
              >
                <SelectValue placeholder="Selecione..." />
              </SelectTrigger>
              <SelectContent>
                {availableUsers.map((u: any) => (
                  <SelectItem key={u.id} value={u.id}>
                    {u.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {errors.responsibleId && (
              <p className="text-xs text-red-500 font-medium">{errors.responsibleId}</p>
            )}
          </div>

          <div className="space-y-2">
            <Label className="flex items-center gap-1 font-medium">
              Cliente Relacionado <span className="text-red-500 font-bold">*</span>
            </Label>
            <Select
              value={formData.clientId || 'none'}
              onValueChange={(v) => {
                const nextClient = v === 'none' ? '' : v
                const updated: any = { ...formData, clientId: nextClient }
                // Se o processo atual não pertencer ao novo cliente, limpa
                if (updated.relatedProcessId) {
                  const currCase = cases?.find((c: any) => c.id === updated.relatedProcessId)
                  if (currCase && currCase.clientId !== nextClient) {
                    updated.relatedProcessId = ''
                  }
                }
                setFormData(updated)
                if (submitAttempted) {
                  setErrors(validateFields(updated))
                }
              }}
              disabled={!!data?.lockedClientId}
            >
              <SelectTrigger
                className={errors.clientId ? 'border-red-500 focus-visible:ring-red-500' : ''}
              >
                <SelectValue placeholder="Selecione um cliente..." />
              </SelectTrigger>
              <SelectContent>
                {clients?.map((c: any) => (
                  <SelectItem key={c.id} value={c.id}>
                    {c.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {errors.clientId && (
              <p className="text-xs text-red-500 font-medium">{errors.clientId}</p>
            )}
          </div>

          <div className="space-y-2">
            <Label className="flex items-center gap-1 font-medium">
              Processo Relacionado{' '}
              {isOnboardingType ? (
                <span className="text-xs text-muted-foreground font-normal">
                  (Opcional para tarefas de Onboarding)
                </span>
              ) : (
                <span className="text-red-500 font-bold">*</span>
              )}
            </Label>
            <Select
              value={formData.relatedProcessId || 'none'}
              onValueChange={(v) => {
                const nextProcess = v === 'none' ? '' : v
                const updated: any = { ...formData, relatedProcessId: nextProcess }
                if (nextProcess && (!updated.clientId || updated.clientId === 'none')) {
                  const selCase = cases?.find((c: any) => c.id === nextProcess)
                  if (selCase?.clientId) {
                    updated.clientId = selCase.clientId
                  }
                }
                setFormData(updated)
                if (submitAttempted) {
                  setErrors(validateFields(updated))
                }
              }}
              disabled={!!data?.lockedProcessId}
            >
              <SelectTrigger
                className={
                  errors.relatedProcessId ? 'border-red-500 focus-visible:ring-red-500' : ''
                }
              >
                <SelectValue
                  placeholder={
                    isOnboardingType
                      ? 'Nenhum processo (somente cliente)'
                      : 'Selecione um processo...'
                  }
                />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="none">
                  {isOnboardingType
                    ? 'Nenhum processo (apenas cliente)'
                    : 'Sem processo relacionado'}
                </SelectItem>
                {(formData.clientId && formData.clientId !== 'none'
                  ? cases?.filter((c: any) => c.clientId === formData.clientId)
                  : cases
                )?.map((c: any) => (
                  <SelectItem key={c.id} value={c.id}>
                    {c.number}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            {errors.relatedProcessId && (
              <p className="text-xs text-red-500 font-medium">{errors.relatedProcessId}</p>
            )}
          </div>

          <div className="space-y-2">
            <Label className="font-medium">Descrição</Label>
            {formData.isNew ? (
              <Textarea
                value={formData.description || ''}
                onChange={(e) => handleFieldChange('description', e.target.value)}
                placeholder="Descrição da tarefa (opcional)..."
                rows={4}
              />
            ) : (
              <TaskDescriptionEntriesList taskId={data?.id} legacyDescription={data?.description} />
            )}
          </div>

          {/* Histórico de lançamentos ("assinaturas"): gerado automaticamente pelo sistema,
              somente leitura — sem campo editável pelo usuário */}
          {!formData.isNew && (
            <div className="space-y-2 border-t pt-4">
              <Label className="font-medium">Histórico</Label>
              <TaskAuditHistory
                entries={audit.entries}
                isLoading={audit.isLoading}
                error={audit.error}
                users={users}
                clients={clients}
                cases={cases}
                onReload={reloadAudit}
              />
            </div>
          )}
        </div>

        <DialogFooter className="flex justify-between w-full sm:justify-between">
          {!formData.isNew && onDelete && isAdmin ? (
            <Button
              variant="destructive"
              onClick={() => {
                if (confirm('Deseja realmente excluir esta tarefa?')) {
                  onDelete(formData.id)
                  onOpenChange(false)
                }
              }}
            >
              Excluir
            </Button>
          ) : (
            <div />
          )}
          <div className="flex gap-2">
            <Button variant="outline" onClick={handleCancel}>
              Cancelar
            </Button>
            <Button onClick={handleSave}>Salvar</Button>
          </div>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  )
}
