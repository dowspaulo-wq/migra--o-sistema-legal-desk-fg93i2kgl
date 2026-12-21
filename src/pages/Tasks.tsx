import { useState, useEffect, useMemo } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { Card, CardContent } from '@/components/ui/card'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Collapsible, CollapsibleContent, CollapsibleTrigger } from '@/components/ui/collapsible'
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from '@/components/ui/alert-dialog'
import {
  Plus,
  Trash,
  Edit,
  LayoutGrid,
  List,
  CheckCircle2,
  Circle,
  Filter,
  ChevronDown,
  ChevronUp,
  Search,
  X,
} from 'lucide-react'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import useLegalStore from '@/stores/useLegalStore'
import { TaskDialog } from '@/components/TaskDialog'
import { FullCalendar } from '@/components/FullCalendar'
import {
  formatSafeLocalDate,
  formatSafeDateTime,
  getPriorityColorClass,
  normalizeStr,
  stripHtml,
} from '@/lib/utils'
import { downloadCSV } from '@/lib/export'
import { Download } from 'lucide-react'
import { DatePicker } from '@/components/ui/date-picker'
import { MultiSelect } from '@/components/ui/multi-select'
import { Tooltip, TooltipContent, TooltipTrigger } from '@/components/ui/tooltip'
import { isTaskDone, canonicalTaskStatus } from '@/lib/taskStatus'
import { useTasksDescriptionEntries } from '@/hooks/use-tasks-description-entries'
import { TaskDescriptionEntriesPreview } from '@/components/TaskDescriptionEntriesPreview'
import { canEditPrazoLimite } from '@/lib/permissions'
import { canCompleteTask } from '@/lib/user-permissions'
import { hasUserPermission } from '@/lib/user-permissions'
import { AlarmClock } from 'lucide-react'

const getTaskTypeStyle = (type: string) => {
  const t = (type || '').toLowerCase()
  if (t.includes('petições') || t.includes('peticionar')) {
    return {
      bg: 'bg-blue-50',
      text: 'text-blue-700',
      border: 'border-blue-200',
      hex: '#eff6ff',
      hexBorder: '#bfdbfe',
    }
  }
  if (t.includes('redigir inicial')) {
    return {
      bg: 'bg-green-50',
      text: 'text-green-700',
      border: 'border-green-200',
      hex: '#f0fdf4',
      hexBorder: '#bbf7d0',
    }
  }
  if (t.includes('recorrer')) {
    return {
      bg: 'bg-amber-50',
      text: 'text-amber-700',
      border: 'border-amber-200',
      hex: '#fffbeb',
      hexBorder: '#fde68a',
    }
  }
  if (t.includes('revisão/protocolo') || t.includes('revisao/protocolo')) {
    return {
      bg: 'bg-purple-50',
      text: 'text-purple-700',
      border: 'border-purple-200',
      hex: '#faf5ff',
      hexBorder: '#e9d5ff',
    }
  }
  if (t.includes('onboarding')) {
    return {
      bg: 'bg-sky-50',
      text: 'text-sky-700',
      border: 'border-sky-200',
      hex: '#f0f9ff',
      hexBorder: '#bae6fd',
    }
  }
  return {
    bg: 'bg-slate-50',
    text: 'text-slate-700',
    border: 'border-slate-200',
    hex: '#f8fafc',
    hexBorder: '#e2e8f0',
  }
}

const initialFilters = {
  titulo: '',
  status: [] as string[],
  prioridade: 'Todos',
  tipo: 'Todos',
  responsavelId: 'Todos',
  clienteId: 'Todos',
  numeroProcesso: '',
  dataVencimentoDe: '',
  dataVencimentoAte: '',
  statusNot: [] as string[],
  typeIn: [] as string[],
  typeNot: [] as string[],
}

export default function Tasks() {
  const { state, updateItem, deleteItem, addTask } = useLegalStore()
  // Permissão de excluir registros (só o dono tem por padrão). Lida do state
  // inteiro para não congelar o currentUser do 1º render.
  const canDeleteRecords =
    (state.currentUser as any)?.role === 'Master' ||
    hasUserPermission((state.currentUser as any)?.permissions, 'delete_records')
  const [searchParams, setSearchParams] = useSearchParams()
  const [filters, setFilters] = useState(initialFilters)
  const [appliedFilters, setAppliedFilters] = useState(initialFilters)
  const [quickSearch, setQuickSearch] = useState('')
  const [searchOpen, setSearchOpen] = useState(false)
  const [open, setOpen] = useState(false)
  const [editingItem, setEditingItem] = useState<any>(null)
  // Invalida/recarrega os lançamentos exibidos nos cards ao fechar o diálogo
  const [taskEntriesVersion, setTaskEntriesVersion] = useState(0)

  useEffect(() => {
    if (searchParams.size > 0) {
      const newFilters = { ...initialFilters } as any

      if (searchParams.has('resp')) newFilters.responsavelId = searchParams.get('resp')!
      if (searchParams.has('status')) newFilters.status = searchParams.get('status')!.split(',')
      if (searchParams.has('statusNot'))
        newFilters.statusNot = searchParams.get('statusNot')!.split(',')
      if (searchParams.has('type')) newFilters.tipo = searchParams.get('type')!
      if (searchParams.has('typeIn')) newFilters.typeIn = searchParams.get('typeIn')!.split(',')
      if (searchParams.has('typeNot')) newFilters.typeNot = searchParams.get('typeNot')!.split(',')
      if (searchParams.has('dateUntil'))
        newFilters.dataVencimentoAte = searchParams.get('dateUntil')!
      if (searchParams.has('dateFrom')) newFilters.dataVencimentoDe = searchParams.get('dateFrom')!

      setFilters(newFilters)
      setAppliedFilters(newFilters)
      setSearchOpen(true)

      setSearchParams({}, { replace: true })
    }
  }, [searchParams, setSearchParams])

  // Somente ativos; mantém o usuário já selecionado no filtro mesmo se inativo
  const sortedUsers = [...state.users]
    .filter((u) => u.is_active !== false || u.id === filters.responsavelId)
    .sort((a, b) => a.name.localeCompare(b.name))
  const sortedClients = [...state.clients].sort((a, b) => a.name.localeCompare(b.name))
  const sortedTypes = [...(state.settings.taskTypes || [])].sort((a, b) => a.localeCompare(b))
  const sortedStatuses = (() => {
    const raw = state.settings.taskStatuses || ['Pendente', 'Em andamento', 'Atrasada', 'Concluída']
    const set = new Set<string>()
    for (const s of raw) {
      set.add(canonicalTaskStatus(s))
    }
    set.add('Pendente')
    set.add('Concluída')
    for (const t of state.tasks) {
      if (t.status) set.add(canonicalTaskStatus(t.status))
    }
    return Array.from(set).sort((a, b) => a.localeCompare(b))
  })()

  const filtered = state.tasks.filter((t) => {
    if (quickSearch && !normalizeStr(t.title).includes(normalizeStr(quickSearch))) return false
    const f = appliedFilters as any
    if (f.titulo && !normalizeStr(t.title).includes(normalizeStr(f.titulo))) return false

    const taskCanon = canonicalTaskStatus(t.status)
    if (
      f.status &&
      f.status.length > 0 &&
      !f.status.some(
        (st: string) =>
          canonicalTaskStatus(st).toLowerCase() === taskCanon.toLowerCase() ||
          st.toLowerCase() === (t.status || '').toLowerCase(),
      )
    )
      return false
    if (
      f.statusNot &&
      f.statusNot.length > 0 &&
      f.statusNot.some(
        (s: string) =>
          canonicalTaskStatus(s).toLowerCase() === taskCanon.toLowerCase() ||
          (t.status || '').toLowerCase() === s.toLowerCase(),
      )
    )
      return false

    if (f.prioridade !== 'Todos' && t.priority !== f.prioridade) return false

    if (f.tipo !== 'Todos' && t.type !== f.tipo) return false
    if (
      f.typeIn &&
      f.typeIn.length > 0 &&
      !f.typeIn.some((s: string) => t.type.toLowerCase() === s.toLowerCase())
    )
      return false
    if (
      f.typeNot &&
      f.typeNot.length > 0 &&
      f.typeNot.some((s: string) => t.type.toLowerCase() === s.toLowerCase())
    )
      return false

    if (f.responsavelId !== 'Todos' && t.responsibleId !== f.responsavelId) return false
    if (f.clienteId !== 'Todos' && t.clientId !== f.clienteId) return false
    if (f.numeroProcesso) {
      const c = state.cases.find((x) => x.id === t.relatedProcessId)
      if (!c || !normalizeStr(c.number).includes(normalizeStr(f.numeroProcesso))) return false
    }
    if (f.dataVencimentoDe && (!t.dueDate || t.dueDate < f.dataVencimentoDe)) return false
    if (f.dataVencimentoAte && (!t.dueDate || t.dueDate > f.dataVencimentoAte)) return false
    return true
  })

  // Lançamentos da descrição exibidos nos cards: carga em LOTE (uma consulta
  // para todas as tarefas da lista), recarregada ao fechar o diálogo da tarefa.
  const taskIds = useMemo(
    () => filtered.map((t) => t.id),
    [state.tasks, appliedFilters, quickSearch],
  )
  const { entriesByTask } = useTasksDescriptionEntries(taskIds, taskEntriesVersion)

  const handleOpen = (item?: any) => {
    setEditingItem(item || null)
    setOpen(true)
  }
  const handleSave = (fd: any) => {
    if (editingItem) {
      const isFinishing = isTaskDone(fd.status)
      const wasDone = isTaskDone(editingItem.status)
      const updatePayload: any = { ...fd, status: canonicalTaskStatus(fd.status) }
      if (isFinishing && !wasDone) {
        updatePayload.completed_by = state.currentUser?.id || null
      } else if (!isFinishing && wasDone) {
        updatePayload.completed_by = null
      }
      updateItem('tasks', editingItem.id, updatePayload)
    } else {
      addTask(fd)
    }
  }

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4">
        <div>
          <h1 className="text-3xl font-bold tracking-tight">Tarefas</h1>
          <p className="text-muted-foreground">Controle de atividades e prazos.</p>
        </div>
        <div className="flex flex-col sm:flex-row w-full sm:w-auto items-center gap-2">
          <div className="relative flex-1 w-full sm:w-64">
            <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
            <Input
              placeholder="Pesquisar título..."
              className="pl-8"
              value={quickSearch}
              onChange={(e) => setQuickSearch(e.target.value)}
            />
          </div>
          <Button
            variant="outline"
            onClick={() => {
              const exportData = filtered.map((t) => {
                const client = state.clients.find((c) => c.id === t.clientId)
                const c = state.cases.find((x) => x.id === t.relatedProcessId)
                const resp = state.users.find((u) => u.id === t.responsibleId)
                return {
                  Título: t.title,
                  Tipo: t.type,
                  Status: t.status,
                  Prioridade: t.priority,
                  Vencimento: t.dueDate || '',
                  'Prazo limite': (t as any).prazoLimite || '',
                  Cliente: client?.name || '',
                  Processo: c?.number || '',
                  Responsável: resp?.name || '',
                  Descrição: t.description || '',
                  'Notas Internas': t.internalNotes || '',
                }
              })
              downloadCSV(exportData, 'tarefas.csv')
            }}
            className="w-full sm:w-auto shrink-0"
          >
            <Download className="mr-2 h-4 w-4" /> Exportar
          </Button>
          <Button onClick={() => handleOpen()} className="w-full sm:w-auto shrink-0">
            <Plus className="mr-2 h-4 w-4" /> Nova Tarefa
          </Button>
        </div>
      </div>

      <TaskDialog
        open={open}
        onOpenChange={(v: boolean) => {
          setOpen(v)
          if (!v) {
            // Ao fechar o diálogo, recarrega os lançamentos exibidos nos cards
            setTaskEntriesVersion((v0) => v0 + 1)
          }
        }}
        data={editingItem}
        onSave={handleSave}
        users={state.users}
        currentUser={state.currentUser}
        clients={state.clients}
        cases={state.cases}
        settings={state.settings}
      />

      <Collapsible
        open={searchOpen}
        onOpenChange={setSearchOpen}
        className="bg-card border rounded-lg shadow-sm"
      >
        <CollapsibleTrigger asChild>
          <div className="flex items-center justify-between p-4 cursor-pointer hover:bg-muted/50 transition-colors rounded-t-lg">
            <div className="flex items-center gap-2 font-bold text-primary">
              <Filter className="h-5 w-5" />
              Pesquisa Avançada
            </div>
            {searchOpen ? <ChevronUp className="h-5 w-5" /> : <ChevronDown className="h-5 w-5" />}
          </div>
        </CollapsibleTrigger>
        <CollapsibleContent className="px-4 pb-4">
          <div className="border-t pt-4 grid grid-cols-1 md:grid-cols-2 lg:grid-cols-4 gap-4">
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Título da Tarefa
              </Label>
              <Input
                placeholder="Buscar por título..."
                value={filters.titulo}
                onChange={(e) => setFilters({ ...filters, titulo: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Status</Label>
              <MultiSelect
                options={sortedStatuses}
                values={filters.status}
                onChange={(v) => setFilters({ ...filters, status: v })}
                placeholder="Todos os status"
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Prioridade</Label>
              <Select
                value={filters.prioridade}
                onValueChange={(v) => setFilters({ ...filters, prioridade: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todas" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todas</SelectItem>
                  <SelectItem value="Baixa">Baixa</SelectItem>
                  <SelectItem value="Média">Média</SelectItem>
                  <SelectItem value="Alta">Alta</SelectItem>
                  <SelectItem value="Urgente">Urgente</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Tipo de Tarefa</Label>
              <Select
                value={filters.tipo}
                onValueChange={(v) => setFilters({ ...filters, tipo: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos os tipos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos os tipos</SelectItem>
                  {sortedTypes.map((t) => (
                    <SelectItem key={t} value={t}>
                      {t}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Colaborador Responsável
              </Label>
              <Select
                value={filters.responsavelId}
                onValueChange={(v) => setFilters({ ...filters, responsavelId: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos</SelectItem>
                  {sortedUsers.map((u) => (
                    <SelectItem key={u.id} value={u.id}>
                      {u.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Cliente</Label>
              <Select
                value={filters.clienteId}
                onValueChange={(v) => setFilters({ ...filters, clienteId: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos os clientes" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos os clientes</SelectItem>
                  {sortedClients.map((c) => (
                    <SelectItem key={c.id} value={c.id}>
                      {c.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Número do Processo
              </Label>
              <Input
                placeholder="0000000-00.0000.0.00.0000"
                value={filters.numeroProcesso}
                onChange={(e) => setFilters({ ...filters, numeroProcesso: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Data de Vencimento (De)
              </Label>
              <DatePicker
                value={filters.dataVencimentoDe}
                onChange={(v) => setFilters({ ...filters, dataVencimentoDe: v })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Data de Vencimento (Até)
              </Label>
              <DatePicker
                value={filters.dataVencimentoAte}
                onChange={(v) => setFilters({ ...filters, dataVencimentoAte: v })}
              />
            </div>
          </div>
          <div className="flex justify-end gap-2 pt-4 mt-4 border-t">
            <Button
              variant="outline"
              onClick={() => {
                setFilters(initialFilters)
                setAppliedFilters(initialFilters)
                setQuickSearch('')
              }}
            >
              <X className="mr-2 h-4 w-4" /> Limpar Filtros
            </Button>
            <Button
              onClick={() => setAppliedFilters(filters)}
              className="bg-primary text-primary-foreground"
            >
              <Search className="mr-2 h-4 w-4" /> Pesquisar
            </Button>
          </div>
        </CollapsibleContent>
      </Collapsible>

      <Tabs defaultValue="list">
        <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center mb-4 gap-2">
          <p className="text-sm font-medium text-muted-foreground">
            {filtered.length} tarefa(s) encontrada(s)
          </p>
          <TabsList>
            <TabsTrigger value="list">
              <List className="h-4 w-4 mr-2" /> Lista
            </TabsTrigger>
            <TabsTrigger value="calendar">
              <LayoutGrid className="h-4 w-4 mr-2" /> Calendário
            </TabsTrigger>
          </TabsList>
        </div>

        <TabsContent value="list" className="grid gap-3">
          {filtered.map((t) => {
            const client = state.clients.find((c) => c.id === t.clientId)
            const c = state.cases.find((x) => x.id === t.relatedProcessId)
            const resp = state.users.find((u) => u.id === t.responsibleId)
            const creator = t.created_by ? state.users.find((u) => u.id === t.created_by) : null
            const completer = t.completed_by
              ? state.users.find((u) => u.id === t.completed_by)
              : null
            const isDone = isTaskDone(t.status)

            const canComplete = canCompleteTask(
              state.currentUser?.permissions,
              state.currentUser?.id,
              t.responsibleId,
            )

            const tStyle = getTaskTypeStyle(t.type)

            return (
              <Card
                key={t.id}
                className={`shadow-sm border-l-4 ${tStyle.bg} ${isDone ? 'opacity-60 border-l-green-500' : ''}`}
                style={
                  !isDone
                    ? { borderLeftColor: tStyle.hexBorder, borderColor: tStyle.hexBorder }
                    : {}
                }
              >
                <CardContent className="p-4 flex items-center justify-between gap-4">
                  <div className="flex items-start gap-4 w-full">
                    {canComplete ? (
                      <button
                        onClick={() =>
                          updateItem('tasks', t.id, {
                            status: canonicalTaskStatus(isDone ? 'Pendente' : 'Concluída'),
                            completed_by: isDone ? null : state.currentUser?.id || null,
                          })
                        }
                        className="mt-1 text-muted-foreground hover:text-primary transition-colors"
                      >
                        {isDone ? (
                          <CheckCircle2 className="h-5 w-5 text-green-500" />
                        ) : (
                          <Circle className="h-5 w-5" />
                        )}
                      </button>
                    ) : (
                      <Tooltip>
                        <TooltipTrigger asChild>
                          <button
                            disabled
                            className="mt-1 text-muted-foreground/50 cursor-not-allowed"
                          >
                            {isDone ? (
                              <CheckCircle2 className="h-5 w-5 text-green-500/50" />
                            ) : (
                              <Circle className="h-5 w-5" />
                            )}
                          </button>
                        </TooltipTrigger>
                        <TooltipContent>
                          <p>Você não pode concluir tarefas de outros colaboradores.</p>
                        </TooltipContent>
                      </Tooltip>
                    )}
                    <div className="flex-1 w-full">
                      <p
                        className={`font-bold ${isDone ? 'line-through text-muted-foreground' : ''}`}
                      >
                        {t.title}{' '}
                        <Badge
                          variant="outline"
                          className={`ml-2 text-[10px] ${tStyle.bg} ${tStyle.text} border-transparent shadow-none`}
                        >
                          {t.type}
                        </Badge>
                      </p>
                      <p className="text-xs text-muted-foreground mt-1">
                        Cliente:{' '}
                        <span className="font-medium">{client?.name || 'Não vinculado'}</span> •
                        Processo:{' '}
                        {c ? (
                          <Link
                            to={`/processos/${c.id}`}
                            className="text-primary hover:underline font-semibold ml-1"
                            onClick={(e) => e.stopPropagation()}
                          >
                            {c.number}
                          </Link>
                        ) : (
                          <span className="italic ml-1">Não vinculado</span>
                        )}
                      </p>
                      <div className="flex flex-wrap gap-2 text-xs mt-2 items-center">
                        <Badge
                          variant="secondary"
                          className={`text-[10px] bg-white ${
                            isDone ? 'bg-green-50 text-green-700 border-green-200' : ''
                          }`}
                        >
                          {canonicalTaskStatus(t.status)}
                        </Badge>
                        <Badge
                          variant="outline"
                          className={`text-[10px] bg-white ${getPriorityColorClass(t.priority)}`}
                        >
                          {t.priority || 'Sem prioridade'}
                        </Badge>
                        <span className="text-muted-foreground ml-2 font-semibold">
                          Vence: {formatSafeLocalDate(t.dueDate)}
                        </span>
                        {(t as any).prazoLimite && (
                          <Tooltip>
                            <TooltipTrigger asChild>
                              <Badge
                                variant="outline"
                                className="text-[10px] bg-white flex items-center gap-1"
                              >
                                <AlarmClock className="h-3 w-3" />
                                Prazo limite: {formatSafeLocalDate((t as any).prazoLimite)}
                              </Badge>
                            </TooltipTrigger>
                            <TooltipContent>
                              <p>Prazo limite definido por Admin/Master</p>
                            </TooltipContent>
                          </Tooltip>
                        )}
                        {t.created_at && (
                          <span className="text-muted-foreground text-[11px]">
                            • Criada em: {formatSafeDateTime(t.created_at)}
                          </span>
                        )}
                        <div className="ml-auto flex items-center gap-1.5 flex-wrap">
                          {creator ? (
                            <span
                              className="flex items-center gap-1 px-2 py-0.5 rounded-full text-xs font-medium bg-white"
                              style={{
                                color: creator.color,
                                border: `1px solid ${creator.color}40`,
                              }}
                            >
                              Criada por: {creator.name.split(' ')[0]}
                            </span>
                          ) : (
                            <span className="flex items-center gap-1 px-2 py-0.5 rounded-full text-xs font-medium bg-white text-muted-foreground border border-slate-200">
                              Criada por: —
                            </span>
                          )}
                          {isDone && completer && (
                            <span
                              className="flex items-center gap-1 px-2 py-0.5 rounded-full text-xs font-medium bg-white"
                              style={{
                                color: completer.color,
                                border: `1px solid ${completer.color}40`,
                              }}
                            >
                              Concluída por: {completer.name.split(' ')[0]}
                            </span>
                          )}
                          {resp && (
                            <span
                              className="flex items-center gap-1 px-2 py-0.5 rounded-full text-xs font-medium bg-white"
                              style={{
                                color: resp.color,
                                border: `1px solid ${resp.color}40`,
                              }}
                            >
                              Resp: {resp.name.split(' ')[0]}
                            </span>
                          )}
                        </div>
                      </div>
                      <TaskDescriptionEntriesPreview entries={entriesByTask[t.id]} />
                    </div>
                  </div>
                  <div className="flex gap-2">
                    <Button
                      variant="ghost"
                      size="icon"
                      onClick={() => handleOpen(t)}
                      title="Editar"
                    >
                      <Edit className="h-4 w-4" />
                    </Button>
                    {canDeleteRecords && (
                      <AlertDialog>
                        <AlertDialogTrigger asChild>
                          <Button
                            variant="ghost"
                            size="icon"
                            className="text-red-500"
                            title="Excluir"
                          >
                            <Trash className="h-4 w-4" />
                          </Button>
                        </AlertDialogTrigger>
                        <AlertDialogContent>
                          <AlertDialogHeader>
                            <AlertDialogTitle>Excluir Tarefa?</AlertDialogTitle>
                            <AlertDialogDescription>
                              Esta ação removerá a tarefa permanentemente do sistema.
                            </AlertDialogDescription>
                          </AlertDialogHeader>
                          <AlertDialogFooter>
                            <AlertDialogCancel>Cancelar</AlertDialogCancel>
                            <AlertDialogAction
                              className="bg-red-600 hover:bg-red-700"
                              onClick={() => deleteItem('tasks', t.id)}
                            >
                              Excluir
                            </AlertDialogAction>
                          </AlertDialogFooter>
                        </AlertDialogContent>
                      </AlertDialog>
                    )}
                  </div>
                </CardContent>
              </Card>
            )
          })}
        </TabsContent>
        <TabsContent value="calendar">
          <FullCalendar
            items={filtered.map((x) => ({ ...x, date: x.dueDate || '' }))}
            renderItem={(t) => {
              const resp = state.users.find((u) => u.id === t.responsibleId)
              const c = state.cases.find((x) => x.id === t.relatedProcessId)
              const isDone = isTaskDone(t.status)
              const tStyle = getTaskTypeStyle(t.type)

              return (
                <div
                  key={t.id}
                  onClick={() => handleOpen(t)}
                  className={`text-[10px] p-1.5 border rounded mb-1 cursor-pointer hover:opacity-90 ${isDone ? 'opacity-50' : ''}`}
                  style={{
                    backgroundColor: tStyle.hex,
                    borderLeftWidth: '3px',
                    borderLeftColor: tStyle.hexBorder,
                    borderColor: tStyle.hexBorder,
                  }}
                >
                  <div className="font-bold flex justify-between items-start gap-1">
                    <span
                      className={`truncate ${tStyle.text} ${isDone ? 'line-through text-muted-foreground' : ''}`}
                    >
                      {t.type}
                    </span>{' '}
                    {resp && (
                      <span
                        className="text-[8px] px-1 py-0.5 rounded truncate max-w-[50px] shrink-0"
                        style={{ backgroundColor: resp.color, color: '#fff' }}
                        title={resp.name}
                      >
                        {resp.name.split(' ')[0]}
                      </span>
                    )}
                  </div>
                  <div
                    className={`truncate mt-0.5 font-medium ${isDone ? 'line-through text-muted-foreground' : 'text-slate-600'}`}
                    title={c?.number || t.title}
                  >
                    {c?.number || t.title}
                  </div>
                </div>
              )
            }}
          />
        </TabsContent>
      </Tabs>
    </div>
  )
}
