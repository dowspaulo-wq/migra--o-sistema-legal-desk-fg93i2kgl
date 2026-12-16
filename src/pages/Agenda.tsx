import { useState, useMemo, useEffect } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { Card, CardContent } from '@/components/ui/card'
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
  Gift,
  Video,
  Edit,
  Trash,
  LayoutGrid,
  List,
  Filter,
  MapPin,
  Calendar,
  RefreshCw,
  ChevronUp,
  ChevronDown,
  Search,
  X,
  CheckCircle2,
  Circle,
  Ban,
} from 'lucide-react'
import useLegalStore from '@/stores/useLegalStore'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { FullCalendar } from '@/components/FullCalendar'
import { AppointmentDialog } from '@/components/AppointmentDialog'
import { Badge } from '@/components/ui/badge'
import { parseSafeLocalDate, getPriorityColorClass, normalizeStr } from '@/lib/utils'
import { DatePicker } from '@/components/ui/date-picker'
import { MultiSelect } from '@/components/ui/multi-select'
import { toast } from '@/hooks/use-toast'
import { downloadCSV } from '@/lib/export'
import { Download } from 'lucide-react'
import { supabase } from '@/lib/supabase/client'

const initialFilters = {
  titulo: '',
  tipo: [] as string[],
  modalidade: 'Todos',
  prioridade: 'Todos',
  dataEventoDe: '',
  dataEventoAte: '',
  responsavelId: 'Todos',
  clienteId: 'Todos',
  processoId: 'Todos',
  status: 'Todos',
}

export default function Agenda() {
  const { state, addAppointment, updateItem, deleteItem, reloadAppointments } = useLegalStore()
  const [searchParams, setSearchParams] = useSearchParams()
  const [filters, setFilters] = useState(initialFilters)
  const [appliedFilters, setAppliedFilters] = useState(initialFilters)
  const [quickSearch, setQuickSearch] = useState('')
  const [showCanceled, setShowCanceled] = useState(true)
  const [searchOpen, setSearchOpen] = useState(false)
  const [open, setOpen] = useState(false)
  const [editingItem, setEditingItem] = useState<any>(null)
  const [isSyncing, setIsSyncing] = useState(false)
  const [calendarDate, setCalendarDate] = useState(new Date())

  useEffect(() => {
    if (searchParams.size > 0) {
      const newFilters = { ...initialFilters }
      if (searchParams.has('resp')) newFilters.responsavelId = searchParams.get('resp')!
      if (searchParams.has('dateFrom')) newFilters.dataEventoDe = searchParams.get('dateFrom')!
      if (searchParams.has('dateUntil')) newFilters.dataEventoAte = searchParams.get('dateUntil')!
      if (searchParams.has('type')) newFilters.tipo = searchParams.get('type')!.split(',')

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
  const sortedCases = [...state.cases].sort((a, b) => a.number.localeCompare(b.number))

  const allTypes = useMemo(() => {
    const types = new Set<string>(['Aniversário'])
    for (const t of (state.settings.appointmentTypes as any[]) || []) {
      types.add(typeof t === 'string' ? t : t?.label || '')
    }
    return Array.from(types).sort((a, b) => a.localeCompare(b))
  }, [state.settings.appointmentTypes])

  const handleOpen = (item?: any) => {
    if (item?.itemType === 'birthday') {
      window.location.href = `/clientes/${item.clientId}`
      return
    }
    setEditingItem(item || null)
    setOpen(true)
  }

  const handleSave = (fd: any) => {
    if (editingItem) updateItem('appointments', editingItem.id, fd)
    else addAppointment(fd)
  }

  const handleDelete = (item: any) => {
    deleteItem('appointments', item.id)
    if (item.googleEventId && (state.settings as any).googleCalendarTokens) {
      supabase.functions
        .invoke('google-calendar', {
          body: { action: 'deleteEvent', eventId: item.googleEventId },
        })
        .catch((err) => console.error('Erro ao excluir no Google:', err))
    }
  }

  const handleGoogleSync = async () => {
    setIsSyncing(true)
    try {
      const settings = (state.settings as any) || {}
      const hasTokens = !!settings?.googleCalendarTokens
      const currentClientId = settings?.googleClientId?.trim() || ''
      const currentClientSecret = settings?.googleClientSecret?.trim() || ''

      const extractFunctionError = async (invokeError: any): Promise<string> => {
        let msg = invokeError?.message || 'Erro ao comunicar com o servidor'
        let status = (invokeError as any)?.status || (invokeError as any)?.context?.status

        const ctx = (invokeError as any)?.context
        if (ctx) {
          try {
            if (typeof ctx.json === 'function') {
              const body = await ctx.json().catch(() => null)
              if (body?.error) {
                msg = body.error
              } else if (body?.message) {
                msg = body.message
              }
            } else if (typeof ctx.text === 'function') {
              const text = await ctx.text().catch(() => '')
              if (text) {
                try {
                  const parsed = JSON.parse(text)
                  if (parsed?.error) {
                    msg = parsed.error
                  } else if (parsed?.message) {
                    msg = parsed.message
                  }
                } catch {
                  if (text.length < 300) msg = text
                }
              }
            }
          } catch {
            // fallback
          }
        }

        const statusPrefix = status ? `[HTTP ${status}] ` : ''
        return `${statusPrefix}${msg}`
      }

      if (!hasTokens) {
        const redirectUri = `${window.location.origin}/google-callback`
        const headers: Record<string, string> = {}
        if (currentClientId) headers['x-google-client-id'] = currentClientId
        if (currentClientSecret) headers['x-google-client-secret'] = currentClientSecret

        const { data, error } = await supabase.functions.invoke('google-calendar', {
          body: {
            action: 'getAuthUrl',
            redirectUri,
            clientId: currentClientId || undefined,
            clientSecret: currentClientSecret || undefined,
          },
          headers,
        })

        if (error) {
          const detail = await extractFunctionError(error)

          if (
            (detail.includes('non-2xx') ||
              detail.includes('Edge Function returned a non-2xx status code')) &&
            currentClientId
          ) {
            const scope = encodeURIComponent(
              'https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/calendar.events https://www.googleapis.com/auth/calendar.readonly',
            )
            const directAuthUrl = `https://accounts.google.com/o/oauth2/v2/auth?client_id=${encodeURIComponent(
              currentClientId,
            )}&redirect_uri=${encodeURIComponent(
              redirectUri,
            )}&response_type=code&scope=${scope}&access_type=offline&prompt=consent`
            window.location.href = directAuthUrl
            return
          }

          throw new Error(detail)
        }

        if (data?.error) {
          throw new Error(data.error)
        }

        if (data?.url) {
          window.location.href = data.url
          return
        }

        if (currentClientId) {
          const scope = encodeURIComponent(
            'https://www.googleapis.com/auth/calendar https://www.googleapis.com/auth/calendar.events https://www.googleapis.com/auth/calendar.readonly',
          )
          const directAuthUrl = `https://accounts.google.com/o/oauth2/v2/auth?client_id=${encodeURIComponent(
            currentClientId,
          )}&redirect_uri=${encodeURIComponent(
            redirectUri,
          )}&response_type=code&scope=${scope}&access_type=offline&prompt=consent`
          window.location.href = directAuthUrl
          return
        }

        throw new Error('URL de autenticação do Google não foi retornada.')
      } else {
        const { data, error } = await supabase.functions.invoke('google-calendar', {
          body: {
            action: 'sync',
            appointments: state.appointments.map((a: any) => ({
              id: a.id,
              title: a.title,
              date: a.date,
              time: a.time,
              description: a.description,
              modality: a.modality,
              type: a.type,
              clientId: a.clientId,
              processId: a.processId,
              googleEventId: a.googleEventId,
              updated_at: a.updated_at,
              google_synced_at: a.google_synced_at,
            })),
          },
        })

        if (error) {
          const detail = await extractFunctionError(error)
          throw new Error(detail)
        }

        if (data?.error) {
          throw new Error(data.error)
        }

        const exportedCount = data?.exportedToGoogle ?? 0
        const createdCount = data?.importCreatedCount ?? 0
        const updatedCount = data?.importUpdatedCount ?? 0
        const linkedCount = data?.importLinkedCount ?? 0
        const importedTotal = data?.importedFromGoogle ?? createdCount + updatedCount + linkedCount

        let finalDesc = data?.message || ''
        if (!finalDesc) {
          if (exportedCount > 0 && createdCount > 0) {
            finalDesc = `${exportedCount} compromisso(s) enviado(s) ao Google Agenda e ${createdCount} novo(s) importado(s) para o sistema.`
          } else if (exportedCount > 0) {
            finalDesc = `${exportedCount} compromisso(s) enviado(s) com sucesso ao Google Agenda.`
          } else if (createdCount > 0) {
            finalDesc = `${createdCount} evento(s) novo(s) importado(s) do Google Agenda para o sistema.`
          } else if (importedTotal > 0) {
            finalDesc = `${importedTotal} evento(s) existente(s) foram atualizados ou vinculados.`
          } else {
            finalDesc =
              'Nenhum novo compromisso a sincronizar. O Google Agenda e o DPSjur já estão atualizados.'
          }
        }

        toast({
          title: 'Sincronização Concluída',
          description: finalDesc,
        })

        // Recarrega appointments do banco na store imediatamente
        await reloadAppointments()

        // Dá reload suave após 1.2s para garantir consistência total de qualquer cálculo
        setTimeout(() => {
          window.location.reload()
        }, 1200)
      }
    } catch (err: any) {
      const rawMsg = err?.message || 'Ocorreu um erro ao sincronizar com o Google.'

      toast({
        title: 'Falha na Sincronização',
        description: rawMsg,
        variant: 'destructive',
      })

      if (
        rawMsg.toLowerCase().includes('expirou') ||
        rawMsg.toLowerCase().includes('revogada') ||
        rawMsg.toLowerCase().includes('não está conectada') ||
        rawMsg.toLowerCase().includes('invalid_grant')
      ) {
        if (state.settings?.id) {
          updateItem('settings', state.settings.id, { googleCalendarTokens: null })
        }
      }
    } finally {
      setIsSyncing(false)
    }
  }

  const allItems = useMemo(() => {
    const currentYear = new Date().getFullYear()
    const virtualBirthdays: any[] = []

    state.clients.forEach((client) => {
      // Exibir aniversário apenas para clientes Pessoa Física (PF) e que não optaram por ocultar
      const isPF = client.type === 'PF'
      const hideBirthday = !!client.hide_birthday
      if (isPF && client.birthday && !hideBirthday) {
        const parts = client.birthday.split('T')[0].split('-')
        if (parts.length === 3) {
          const m = parts[1]
          const d = parts[2]
          const isLeapDay = m === '02' && d === '29'

          for (let y = currentYear - 2; y <= currentYear + 5; y++) {
            let ny = y
            let nm = m
            let nd = d
            if (isLeapDay && !((ny % 4 === 0 && ny % 100 !== 0) || ny % 400 === 0)) {
              nd = '28'
            }
            virtualBirthdays.push({
              id: `bday-${client.id}-${ny}`,
              title: `Aniversário`,
              date: `${ny}-${nm}-${nd}`,
              time: '08:00',
              type: 'Aniversário',
              priority: 'Baixa',
              responsibleId: client.responsibleId,
              clientId: client.id,
              processId: null,
              itemType: 'birthday',
              client: client,
              status: 'Pendente',
            })
          }
        }
      }
    })

    return [
      ...state.appointments.map((a) => ({
        ...a,
        itemType: 'appointment',
        client: state.clients.find((c) => c.id === a.clientId),
      })),
      ...virtualBirthdays,
    ].sort((a, b) => new Date(a.date).getTime() - new Date(b.date).getTime())
  }, [state.appointments, state.clients])

  const filtered = allItems.filter((i) => {
    if (quickSearch && !normalizeStr(i.title).includes(normalizeStr(quickSearch))) return false
    const f = appliedFilters
    if (f.titulo && !normalizeStr(i.title).includes(normalizeStr(f.titulo))) return false
    const itemType = i.type || 'Vazio'
    if (f.tipo.length > 0 && !f.tipo.includes(itemType)) return false
    if (f.modalidade !== 'Todos' && (i as any).modality !== f.modalidade) return false
    if (f.prioridade !== 'Todos' && (i as any).priority !== f.prioridade) return false

    const itemDate = i.date.split('T')[0]
    if (f.dataEventoDe && itemDate < f.dataEventoDe) return false
    if (f.dataEventoAte && itemDate > f.dataEventoAte) return false

    if (f.responsavelId !== 'Todos' && (i as any).responsibleId !== f.responsavelId) return false
    if (f.clienteId !== 'Todos' && (i as any).clientId !== f.clienteId) return false
    if (f.processoId !== 'Todos' && (i as any).processId !== f.processoId) return false
    if (f.status !== 'Todos' && (i as any).status !== f.status) return false

    const isCanceled = (i as any).status === 'Cancelado'
    if (!showCanceled && isCanceled) return false

    return true
  })

  const listItems = filtered

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4">
        <div>
          <h1 className="text-3xl font-bold tracking-tight">Agenda</h1>
          <p className="text-muted-foreground">Gerencie seus compromissos e eventos.</p>
        </div>
        <div className="flex flex-col sm:flex-row gap-2 w-full sm:w-auto">
          <div className="relative flex-1 sm:w-56">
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
            onClick={handleGoogleSync}
            disabled={isSyncing}
            className="flex-1 sm:flex-none"
          >
            {isSyncing ? (
              <RefreshCw className="mr-2 h-4 w-4 animate-spin" />
            ) : (
              <Calendar className="mr-2 h-4 w-4" />
            )}
            Sincronizar
          </Button>
          <Button
            variant="outline"
            onClick={() => {
              const exportData = filtered.map((a) => {
                const resp = state.users.find((u) => u.id === (a as any).responsibleId)
                const client = state.clients.find((c) => c.id === (a as any).clientId)
                const process = state.cases.find((c) => c.id === (a as any).processId)
                return {
                  Título: a.title,
                  Data: a.date,
                  Hora: (a as any).time || '',
                  Tipo: a.type || '',
                  Modalidade: (a as any).modality || '',
                  Prioridade: (a as any).priority || '',
                  Status: a.status || '',
                  Cliente: client?.name || '',
                  Processo: process?.number || '',
                  Responsável: resp?.name || '',
                  Descrição: (a as any).description || '',
                }
              })
              downloadCSV(exportData, 'agenda.csv')
            }}
            className="flex-1 sm:flex-none shrink-0"
          >
            <Download className="mr-2 h-4 w-4" /> Exportar
          </Button>
          <Button onClick={() => handleOpen()} className="flex-1 sm:flex-none shrink-0">
            <Plus className="mr-2 h-4 w-4" /> Novo Compromisso
          </Button>
        </div>
      </div>

      <AppointmentDialog
        open={open}
        onOpenChange={setOpen}
        data={editingItem}
        onSave={handleSave}
        onDelete={handleDelete}
        users={state.users}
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
                Título do Compromisso
              </Label>
              <Input
                placeholder="Buscar por título..."
                value={filters.titulo}
                onChange={(e) => setFilters({ ...filters, titulo: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Tipo de Compromisso
              </Label>
              <MultiSelect
                options={allTypes}
                values={filters.tipo}
                onChange={(v) => setFilters({ ...filters, tipo: v })}
                placeholder="Todos os tipos"
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Modalidade</Label>
              <Select
                value={filters.modalidade}
                onValueChange={(v) => setFilters({ ...filters, modalidade: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todas" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todas</SelectItem>
                  <SelectItem value="Presencial">Presencial</SelectItem>
                  <SelectItem value="Virtual">Virtual</SelectItem>
                </SelectContent>
              </Select>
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
              <Label className="text-xs font-semibold text-muted-foreground">
                Data do Evento (De)
              </Label>
              <DatePicker
                value={filters.dataEventoDe}
                onChange={(v) => setFilters({ ...filters, dataEventoDe: v })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Data do Evento (Até)
              </Label>
              <DatePicker
                value={filters.dataEventoAte}
                onChange={(v) => setFilters({ ...filters, dataEventoAte: v })}
              />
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
              <Label className="text-xs font-semibold text-muted-foreground">Processo</Label>
              <Select
                value={filters.processoId}
                onValueChange={(v) => setFilters({ ...filters, processoId: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos os processos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos os processos</SelectItem>
                  {sortedCases.map((c) => (
                    <SelectItem key={c.id} value={c.id}>
                      {c.number}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Status</Label>
              <Select
                value={filters.status}
                onValueChange={(v) => setFilters({ ...filters, status: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos os status</SelectItem>
                  <SelectItem value="Pendente">Pendente</SelectItem>
                  <SelectItem value="Concluído">Concluído</SelectItem>
                  <SelectItem value="Cancelado">Cancelado</SelectItem>
                </SelectContent>
              </Select>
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

      <Tabs defaultValue="calendar">
        <div className="flex flex-col md:flex-row justify-between items-start md:items-center mb-4 gap-4">
          <div className="flex items-center gap-4 flex-wrap">
            <p className="text-sm font-medium text-muted-foreground">
              {filtered.length} compromisso(s) encontrado(s)
            </p>
            <label className="flex items-center gap-2 text-xs font-medium text-slate-600 dark:text-slate-300 cursor-pointer bg-muted/40 hover:bg-muted/70 px-2.5 py-1.5 rounded-md border transition-colors select-none">
              <input
                type="checkbox"
                checked={showCanceled}
                onChange={(e) => setShowCanceled(e.target.checked)}
                className="h-3.5 w-3.5 rounded border-gray-300 text-primary focus:ring-primary"
              />
              <span>Mostrar cancelados</span>
            </label>
          </div>
          <TabsList className="w-full md:w-auto">
            <TabsTrigger value="list" className="flex-1 md:flex-none">
              <List className="h-4 w-4 mr-2" /> Lista
            </TabsTrigger>
            <TabsTrigger value="calendar" className="flex-1 md:flex-none">
              <LayoutGrid className="h-4 w-4 mr-2" /> Calendário
            </TabsTrigger>
          </TabsList>
        </div>

        <TabsContent value="calendar">
          <FullCalendar
            items={filtered}
            currentDate={calendarDate}
            onDateChange={setCalendarDate}
            onDayClick={() => {}}
            renderItem={(item) => {
              if (item.type === 'Aniversário')
                return (
                  <div
                    key={item.id}
                    onClick={(e) => {
                      e.stopPropagation()
                      handleOpen(item)
                    }}
                    className="text-[10px] p-1 bg-pink-100 text-pink-800 border border-pink-200 rounded flex items-center gap-1 mb-1 truncate cursor-pointer hover:bg-pink-200"
                    title={`${item.title} - ${item.client?.name}`}
                  >
                    <Gift className="h-3 w-3 shrink-0" /> {item.client?.name.split(' ')[0]}
                  </div>
                )
              const resp = state.users.find((u) => u.id === (item as any).responsibleId)
              const isFeriado = item.type === 'Feriado'

              let typeColor = ''
              const appTypes = (state.settings.appointmentTypes as any[]) || []
              const tObj = appTypes.find(
                (t: any) => (typeof t === 'string' ? t : t?.label) === item.type,
              )
              if (tObj && typeof tObj === 'object' && 'color' in tObj && tObj.color) {
                typeColor = tObj.color
              }

              const isCanceled = item.status === 'Cancelado'
              const isDone = item.status === 'Concluído'

              const bgColor = isCanceled
                ? '#94a3b8'
                : typeColor || (isFeriado ? '#ef4444' : resp?.color || '#cbd5e1')

              const clientName = item.client?.name || 'Sem cliente'
              const respName = resp?.name.split(' ')[0] || ''

              let titleFull = item.title
              if (clientName !== 'Sincronização Google' && clientName !== 'Sem cliente') {
                if (!titleFull.includes(clientName)) {
                  titleFull += ` - ${clientName}`
                }
              }
              if (respName) {
                titleFull += ` - ${respName}`
              }

              return (
                <div
                  key={item.id}
                  onClick={(e) => {
                    e.stopPropagation()
                    handleOpen(item)
                  }}
                  className={`text-[10px] p-1.5 flex flex-col rounded cursor-pointer mb-1 truncate ${
                    isFeriado ? 'text-white font-bold' : ''
                  } ${isCanceled ? 'opacity-50 bg-slate-100 dark:bg-slate-800' : isDone ? 'opacity-60' : ''}`}
                  style={{
                    backgroundColor: isCanceled ? '#f1f5f9' : isFeriado ? bgColor : `${bgColor}20`,
                    borderLeft: `3px solid ${bgColor}`,
                    color: isCanceled ? '#64748b' : isFeriado ? '#fff' : '#333',
                  }}
                  title={isCanceled ? `[CANCELADO] ${titleFull}` : titleFull}
                >
                  <div className="flex justify-between items-start gap-1 w-full">
                    <span
                      className={`font-semibold shrink-0 flex items-center gap-1 ${
                        isCanceled || isDone ? 'line-through' : ''
                      }`}
                    >
                      {(item as any).time}
                      {isCanceled && (
                        <span className="text-[9px] font-bold text-rose-700 bg-rose-100 px-1 py-0.2 rounded">
                          CANCELADO
                        </span>
                      )}
                      {(item as any).modality === 'Presencial' && (
                        <span title="Presencial">
                          <MapPin className="h-2.5 w-2.5 text-green-600" />
                        </span>
                      )}
                      {(item as any).modality === 'Virtual' && (
                        <span title="Virtual">
                          <Video className="h-2.5 w-2.5 text-purple-600" />
                        </span>
                      )}
                    </span>
                  </div>
                  <span
                    className={`truncate mt-0.5 ${
                      isCanceled
                        ? 'line-through italic text-muted-foreground'
                        : isDone
                          ? 'line-through text-muted-foreground'
                          : ''
                    }`}
                  >
                    {titleFull}
                  </span>
                </div>
              )
            }}
          />
        </TabsContent>

        <TabsContent value="list" className="grid gap-3">
          {listItems.length === 0 ? (
            <div className="text-center p-8 text-muted-foreground bg-muted/20 rounded-lg border border-dashed mt-4">
              Nenhum compromisso encontrado com os filtros atuais.
            </div>
          ) : (
            listItems.map((a: any) => {
              const resp = state.users.find((u) => u.id === a.responsibleId)
              const client = state.clients.find((c) => c.id === a.clientId)
              const process = state.cases.find((c) => c.id === a.processId)
              const localDate = parseSafeLocalDate(a.date)
              const isCanceled = a.status === 'Cancelado'
              const isDone = a.status === 'Concluído'
              const isBirthday = a.type === 'Aniversário'

              const appTypes = (state.settings.appointmentTypes as any[]) || []
              const tObj = appTypes.find(
                (t: any) => (typeof t === 'string' ? t : t?.label) === a.type,
              )
              const typeColor =
                tObj && typeof tObj === 'object' && 'color' in tObj && tObj.color
                  ? tObj.color
                  : undefined

              return (
                <Card
                  key={a.id}
                  className={`shadow-sm hover:opacity-80 cursor-pointer ${
                    isCanceled
                      ? 'opacity-60 bg-slate-50/70 dark:bg-slate-900/30 border-l-4'
                      : isDone
                        ? 'opacity-60 border-l-4'
                        : 'border-l-4'
                  }`}
                  style={
                    isCanceled
                      ? { borderLeftColor: '#f43f5e' }
                      : typeColor && !isDone
                        ? { borderLeftColor: typeColor }
                        : isDone
                          ? { borderLeftColor: '#22c55e' }
                          : { borderLeftColor: 'hsl(var(--primary))' }
                  }
                  onClick={() => handleOpen(a)}
                >
                  <CardContent className="p-4 flex justify-between items-center gap-4">
                    <div className="flex items-start gap-4 w-full">
                      {!isBirthday && (
                        <button
                          onClick={(e) => {
                            e.stopPropagation()
                            if (isCanceled) {
                              updateItem('appointments', a.id, { status: 'Pendente' })
                            } else {
                              updateItem('appointments', a.id, {
                                status: isDone ? 'Pendente' : 'Concluído',
                              })
                            }
                          }}
                          className="mt-1 text-muted-foreground hover:text-primary transition-colors"
                          title={
                            isCanceled
                              ? 'Compromisso cancelado. Clique para reabrir.'
                              : isDone
                                ? 'Compromisso concluído. Clique para reabrir.'
                                : 'Marcar como concluído'
                          }
                        >
                          {isCanceled ? (
                            <Ban className="h-5 w-5 text-rose-500" />
                          ) : isDone ? (
                            <CheckCircle2 className="h-5 w-5 text-green-500" />
                          ) : (
                            <Circle className="h-5 w-5" />
                          )}
                        </button>
                      )}

                      <div className="text-center bg-muted p-2 rounded-lg min-w-[70px]">
                        <p className="text-xs font-bold uppercase">
                          {localDate.toLocaleDateString('pt-BR', { month: 'short' })}
                        </p>
                        <p className="text-xl font-black text-primary">{localDate.getDate()}</p>
                      </div>

                      <div className="flex-1 w-full">
                        <div
                          className={`font-bold text-lg flex items-center gap-2 flex-wrap ${
                            isCanceled
                              ? 'line-through text-muted-foreground italic'
                              : isDone
                                ? 'line-through text-muted-foreground'
                                : ''
                          }`}
                        >
                          {a.title}
                          {isBirthday && <Gift className="h-4 w-4 text-pink-500" />}
                          {isCanceled && (
                            <Badge
                              variant="outline"
                              className="bg-rose-50 text-rose-700 border-rose-300 font-semibold"
                            >
                              Cancelado
                            </Badge>
                          )}
                          {a.modality === 'Presencial' && (
                            <span title="Presencial">
                              <MapPin className="h-4 w-4 text-green-600" />
                            </span>
                          )}
                          {a.modality === 'Virtual' && (
                            <span title="Virtual">
                              <Video className="h-4 w-4 text-purple-600" />
                            </span>
                          )}
                          <Badge
                            variant="outline"
                            style={
                              typeColor
                                ? {
                                    backgroundColor: `${typeColor}20`,
                                    color: typeColor,
                                    borderColor: `${typeColor}40`,
                                  }
                                : {}
                            }
                          >
                            {a.type}
                          </Badge>
                          {a.modality && (
                            <Badge variant="secondary" className="bg-muted text-muted-foreground">
                              {a.modality}
                            </Badge>
                          )}
                          {isDone && !isCanceled && (
                            <Badge
                              variant="outline"
                              className="bg-green-50 text-green-700 border-green-200"
                            >
                              Concluído
                            </Badge>
                          )}
                        </div>
                        <p className="text-sm text-muted-foreground mt-1 flex items-center gap-2 flex-wrap">
                          <span>Horário: {a.time}</span>
                          {!isBirthday && (
                            <Badge
                              variant="outline"
                              className={`text-[10px] ${getPriorityColorClass(a.priority)}`}
                            >
                              {a.priority || 'Sem prioridade'}
                            </Badge>
                          )}
                          {resp && (
                            <span
                              className="text-xs px-2 py-0.5 rounded-full font-medium ml-auto"
                              style={{
                                backgroundColor: `${resp.color}20`,
                                color: resp.color,
                                border: `1px solid ${resp.color}40`,
                              }}
                            >
                              Resp: {resp.name}
                            </span>
                          )}
                        </p>
                        <p className="text-xs text-muted-foreground mt-1">
                          Cliente:{' '}
                          <span className="font-medium">
                            {client?.name === 'Sincronização Google'
                              ? 'Google Calendar'
                              : client?.name || 'Não vinculado'}
                          </span>
                          {process && (
                            <span>
                              {' '}
                              • Proc:{' '}
                              <Link
                                to={`/processos/${process.id}`}
                                onClick={(e) => e.stopPropagation()}
                                className="hover:underline text-primary font-medium ml-1"
                              >
                                {process.number}
                              </Link>
                            </span>
                          )}
                        </p>
                      </div>
                    </div>

                    {!isBirthday && (
                      <div className="flex gap-2">
                        <Button
                          variant="ghost"
                          size="icon"
                          onClick={(e) => {
                            e.stopPropagation()
                            handleOpen(a)
                          }}
                        >
                          <Edit className="h-4 w-4" />
                        </Button>
                        {state.currentUser.role === 'Admin' && (
                          <AlertDialog>
                            <AlertDialogTrigger asChild>
                              <Button
                                variant="ghost"
                                size="icon"
                                className="text-red-500"
                                onClick={(e) => e.stopPropagation()}
                              >
                                <Trash className="h-4 w-4" />
                              </Button>
                            </AlertDialogTrigger>
                            <AlertDialogContent onClick={(e) => e.stopPropagation()}>
                              <AlertDialogHeader>
                                <AlertDialogTitle>Excluir Compromisso?</AlertDialogTitle>
                                <AlertDialogDescription>
                                  Esta ação removerá o compromisso permanentemente do sistema.
                                </AlertDialogDescription>
                              </AlertDialogHeader>
                              <AlertDialogFooter>
                                <AlertDialogCancel>Cancelar</AlertDialogCancel>
                                <AlertDialogAction
                                  className="bg-red-600 hover:bg-red-700"
                                  onClick={() => handleDelete(a)}
                                >
                                  Excluir
                                </AlertDialogAction>
                              </AlertDialogFooter>
                            </AlertDialogContent>
                          </AlertDialog>
                        )}
                      </div>
                    )}
                  </CardContent>
                </Card>
              )
            })
          )}
        </TabsContent>
      </Tabs>
    </div>
  )
}
