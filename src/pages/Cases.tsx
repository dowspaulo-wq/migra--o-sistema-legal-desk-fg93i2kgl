import React, { useState, useEffect, useMemo } from 'react'
import { Link } from 'react-router-dom'
import { Card, CardContent } from '@/components/ui/card'
import { Input } from '@/components/ui/input'
import { Button } from '@/components/ui/button'
import { Badge } from '@/components/ui/badge'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Label } from '@/components/ui/label'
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
  Edit,
  Trash2,
  LayoutGrid,
  List,
  Star,
  Filter,
  ChevronDown,
  ChevronUp,
  Search,
  X,
} from 'lucide-react'
import { DatePicker } from '@/components/ui/date-picker'
import useLegalStore from '@/stores/useLegalStore'
import { toast } from '@/hooks/use-toast'
import { CaseDialog } from '@/components/CaseDialog'
import {
  normalizeStr,
  normalizeProcessNumber,
  getDetailedDuration,
  stripHtml,
  formatSafeDateTime,
} from '@/lib/utils'
import { downloadCSV } from '@/lib/export'
import { Download } from 'lucide-react'
import {
  getCaseStatusColor,
  getCaseStatusStyle,
  getCaseTypeColor,
  getCaseAlertLabel,
  getCaseAlertLabel as getAlertLabel,
} from '@/lib/case-status'
import { buildCasesWithFeesSet, CaseFeeBadge } from '@/components/CaseFeeBadge'
import { hasUserPermission } from '@/lib/user-permissions'
const initialFilters = {
  numero: '',
  clienteId: 'Todos',
  tipo: 'Todos',
  status: 'Todos',
  vara: '',
  comarca: '',
  estado: '',
  valorMin: '',
  valorMax: '',
  dataInicioDe: '',
  dataInicioAte: '',
  responsavelId: 'Todos',
  especial: 'Todos',
  classificacao: 'Todos',
  sistema: 'Todos',
}

export default function Cases() {
  const store = useLegalStore()
  const { addCase, updateItem, deleteItem, isInitialLoading } = store
  const canDeleteRecords =
    hasUserPermission((store.state.currentUser as any)?.permissions, 'delete_records') ||
    (store.state.currentUser as any)?.role === 'Master'

  const [filters, setFilters] = useState(() => {
    try {
      return JSON.parse(sessionStorage.getItem('cases_filters') || 'null') || initialFilters
    } catch {
      return initialFilters
    }
  })

  const [appliedFilters, setAppliedFilters] = useState(() => {
    try {
      return JSON.parse(sessionStorage.getItem('cases_appliedFilters') || 'null') || initialFilters
    } catch {
      return initialFilters
    }
  })

  const state = useMemo(() => {
    const hasActiveFilters = Object.entries(appliedFilters).some(([k, v]) => {
      if (
        k === 'valorMin' ||
        k === 'valorMax' ||
        k === 'dataInicioDe' ||
        k === 'dataInicioAte' ||
        k === 'numero' ||
        k === 'vara' ||
        k === 'comarca' ||
        k === 'estado'
      )
        return v !== ''
      return v !== 'Todos'
    })

    if (!hasActiveFilters || !store.state.cases) return store.state

    const priority: Record<string, number> = {
      'Aguardando documentos': 1,
      'Em andamento': 2,
      Suspenso: 3,
      Concluído: 4,
    }

    const sortedCases = [...store.state.cases].sort((a, b) => {
      const pA = priority[a.status?.trim()] || 99
      const pB = priority[b.status?.trim()] || 99
      if (pA !== pB) return pA - pB
      return 0
    })

    return { ...store.state, cases: sortedCases }
  }, [store.state, appliedFilters])

  const [quickSearch, setQuickSearch] = useState(() => {
    return sessionStorage.getItem('cases_quickSearch') || ''
  })

  const [searchOpen, setSearchOpen] = useState(() => {
    try {
      return JSON.parse(sessionStorage.getItem('cases_searchOpen') || 'null') ?? true
    } catch {
      return true
    }
  })

  useEffect(() => {
    sessionStorage.setItem('cases_filters', JSON.stringify(filters))
  }, [filters])
  useEffect(() => {
    sessionStorage.setItem('cases_appliedFilters', JSON.stringify(appliedFilters))
  }, [appliedFilters])
  useEffect(() => {
    sessionStorage.setItem('cases_quickSearch', quickSearch)
  }, [quickSearch])
  useEffect(() => {
    sessionStorage.setItem('cases_searchOpen', JSON.stringify(searchOpen))
  }, [searchOpen])

  const [open, setOpen] = useState(false)
  const [editingCase, setEditingCase] = useState<any>(null)

  // Somente ativos; mantém o usuário já selecionado no filtro mesmo se inativo
  const sortedUsers = [...state.users]
    .filter((u) => u.is_active !== false || u.id === filters.responsavelId)
    .sort((a, b) => a.name.localeCompare(b.name))
  const sortedClients = [...state.clients].sort((a, b) => a.name.localeCompare(b.name))

  const casesWithFees = useMemo(() => {
    return buildCasesWithFeesSet(
      state.transactions || [],
      state.transactionCases || [],
      state.cases || [],
    )
  }, [state.transactions, state.transactionCases, state.cases])

  const caseTypesSettings = state.settings.caseTypes || []
  const sortedTypes = [...caseTypesSettings].sort((a: any, b: any) => {
    const labelA = typeof a === 'string' ? a : a.label
    const labelB = typeof b === 'string' ? b : b.label
    return labelA.localeCompare(labelB)
  })

  const caseStatusesSettings = state.settings.caseStatuses || []
  const sortedStatuses = [...caseStatusesSettings].sort((a: any, b: any) => {
    const labelA = typeof a === 'string' ? a : a.label
    const labelB = typeof b === 'string' ? b : b.label
    return labelA.localeCompare(labelB)
  })

  const getStatusColor = (status: string) => {
    return getCaseStatusColor(status, caseStatusesSettings)
  }

  const getStatusStyle = (status: string | null | undefined) => {
    return getCaseStatusStyle(status, caseStatusesSettings)
  }

  const filtered = state.cases.filter((c) => {
    if (state.currentUser.role !== 'Admin' && c.isRestricted) return false

    const client = state.clients.find((cl) => cl.id === c.clientId)
    const clientName = client?.name || ''

    if (quickSearch) {
      const search = normalizeStr(quickSearch)
      const searchNumber = normalizeProcessNumber(quickSearch)

      const matchNumber =
        normalizeProcessNumber(c.number).includes(searchNumber) ||
        normalizeStr(c.number).includes(search)
      const matchAdverse = c.adverseParty && normalizeStr(c.adverseParty).includes(search)
      const matchClient = normalizeStr(clientName).includes(search)

      if (!matchNumber && !matchAdverse && !matchClient) return false
    } else {
      if (c.parentId) return false
    }

    const f = appliedFilters
    if (f.numero && !normalizeProcessNumber(c.number).includes(normalizeProcessNumber(f.numero)))
      return false
    if (f.clienteId !== 'Todos' && c.clientId !== f.clienteId) return false
    if (f.tipo !== 'Todos' && c.type !== f.tipo) return false
    if (f.status !== 'Todos' && c.status !== f.status) return false
    if (f.vara && !normalizeStr(c.court).includes(normalizeStr(f.vara))) return false
    if (f.comarca && !normalizeStr(c.comarca).includes(normalizeStr(f.comarca))) return false
    if (f.estado && !normalizeStr(c.state).includes(normalizeStr(f.estado))) return false
    if (f.valorMin !== '' && c.value < Number(f.valorMin)) return false
    if (f.valorMax !== '' && c.value > Number(f.valorMax)) return false
    if (f.dataInicioDe && (!c.startDate || c.startDate < f.dataInicioDe)) return false
    if (f.dataInicioAte && (!c.startDate || c.startDate > f.dataInicioAte)) return false
    if (f.responsavelId !== 'Todos' && c.responsibleId !== f.responsavelId) return false
    if (f.classificacao !== 'Todos' && (c.classification || 'SB') !== f.classificacao) return false
    if (f.sistema !== 'Todos' && c.system !== f.sistema) return false
    if (f.especial !== 'Todos') {
      const isEspecial = f.especial === 'Sim'
      if (!!c.isSpecial !== isEspecial) return false
    }
    return true
  })

  const handleOpen = (c?: any) => {
    setEditingCase(c || null)
    setOpen(true)
  }

  const handleSave = (fd: any) => {
    if (editingCase) {
      updateItem('cases', editingCase.id, {
        ...editingCase,
        ...fd,
        noFees: Boolean(fd.noFees ?? editingCase.noFees ?? false),
      })
      toast({ title: 'Atualizado' })
    } else {
      if (state.cases.some((c) => c.number === fd.number))
        return toast({ title: 'Erro', description: 'Número já existe', variant: 'destructive' })
      addCase(fd)
    }
  }

  const getTypeColor = (type: string) => {
    return getCaseTypeColor(type, caseTypesSettings)
  }

  return (
    <div className="space-y-6">
      <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center gap-4">
        <div>
          <h1 className="text-3xl font-bold tracking-tight">Processos</h1>
          <p className="text-muted-foreground">Gestão de casos judiciais.</p>
        </div>
        <div className="flex flex-col sm:flex-row w-full sm:w-auto items-center gap-2">
          <div className="relative flex-1 w-full sm:w-80">
            <Search className="absolute left-2.5 top-2.5 h-4 w-4 text-muted-foreground" />
            <Input
              placeholder="Pesquisar número, autor ou réu..."
              className="pl-8"
              value={quickSearch}
              onChange={(e) => setQuickSearch(e.target.value)}
            />
          </div>
          <Button
            variant="outline"
            onClick={() => {
              const exportData = filtered.map((c) => {
                const client = state.clients.find((cl) => cl.id === c.clientId)
                const resp = state.users.find((u) => u.id === c.responsibleId)
                return {
                  Número: c.number,
                  Cliente: client?.name || '',
                  'Parte Adversa': c.adverseParty || '',
                  Tipo: c.type || '',
                  Status: c.status || '',
                  Classificação: c.classification || 'SB',
                  Vara: c.court || '',
                  Comarca: c.comarca?.toUpperCase() || '',
                  Estado: c.state?.toUpperCase() || '',
                  Valor: c.value || 0,
                  'Data Início': c.startDate || '',
                  Responsável: resp?.name || '',
                  Especial: c.isSpecial ? 'Sim' : 'Não',
                  Descrição: c.description || '',
                }
              })
              downloadCSV(exportData, 'processos.csv')
            }}
            className="w-full sm:w-auto shrink-0"
          >
            <Download className="mr-2 h-4 w-4" /> Exportar
          </Button>
          <Button onClick={() => handleOpen()} className="w-full sm:w-auto shrink-0">
            <Plus className="mr-2 h-4 w-4" /> Novo Processo
          </Button>
        </div>
      </div>

      <CaseDialog
        open={open}
        onOpenChange={setOpen}
        data={editingCase}
        onSave={handleSave}
        users={state.users}
        clients={state.clients}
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
                Número do Processo
              </Label>
              <Input
                placeholder="0000000-00.0000.0.00.0000"
                value={filters.numero}
                onChange={(e) => setFilters({ ...filters, numero: e.target.value })}
              />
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
                Tipo de Processo
              </Label>
              <Select
                value={filters.tipo}
                onValueChange={(v) => setFilters({ ...filters, tipo: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos os tipos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos os tipos</SelectItem>
                  {sortedTypes.map((t: any) => {
                    const label = typeof t === 'string' ? t : t.label
                    return (
                      <SelectItem key={label} value={label}>
                        {label}
                      </SelectItem>
                    )
                  })}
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
                  <SelectValue placeholder="Todos os status" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos os status</SelectItem>
                  {sortedStatuses.map((s: any) => {
                    const label = typeof s === 'string' ? s : s.label
                    return (
                      <SelectItem key={label} value={label}>
                        {label}
                      </SelectItem>
                    )
                  })}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Classificação</Label>
              <Select
                value={filters.classificacao}
                onValueChange={(v) => setFilters({ ...filters, classificacao: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos</SelectItem>
                  <SelectItem value="SB">SB</SelectItem>
                  <SelectItem value="DPS">DPS</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Sistema</Label>
              <Select
                value={filters.sistema}
                onValueChange={(v) => setFilters({ ...filters, sistema: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos</SelectItem>
                  {state.caseSystems?.map((sys: any) => (
                    <SelectItem key={sys.id} value={sys.name}>
                      {sys.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Vara</Label>
              <Input
                placeholder="Ex: 1ª Vara Cível"
                value={filters.vara}
                onChange={(e) => setFilters({ ...filters, vara: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Comarca</Label>
              <Input
                placeholder="Ex: São Paulo"
                value={filters.comarca}
                onChange={(e) => setFilters({ ...filters, comarca: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">Estado</Label>
              <Input
                placeholder="Ex: SP"
                value={filters.estado}
                onChange={(e) => setFilters({ ...filters, estado: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Valor da Causa (Mín)
              </Label>
              <Input
                type="number"
                placeholder="0.00"
                value={filters.valorMin}
                onChange={(e) => setFilters({ ...filters, valorMin: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Valor da Causa (Máx)
              </Label>
              <Input
                type="number"
                placeholder="0.00"
                value={filters.valorMax}
                onChange={(e) => setFilters({ ...filters, valorMax: e.target.value })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Data Início (De)
              </Label>
              <DatePicker
                value={filters.dataInicioDe}
                onChange={(v) => setFilters({ ...filters, dataInicioDe: v })}
              />
            </div>
            <div className="space-y-1.5">
              <Label className="text-xs font-semibold text-muted-foreground">
                Data Início (Até)
              </Label>
              <DatePicker
                value={filters.dataInicioAte}
                onChange={(v) => setFilters({ ...filters, dataInicioAte: v })}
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
              <Label className="text-xs font-semibold text-muted-foreground">
                Processo Especial
              </Label>
              <Select
                value={filters.especial}
                onValueChange={(v) => setFilters({ ...filters, especial: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Todos" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="Todos">Todos</SelectItem>
                  <SelectItem value="Sim">Sim</SelectItem>
                  <SelectItem value="Não">Não</SelectItem>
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

      <Card className="shadow-sm">
        <CardContent className="p-4">
          <Tabs defaultValue="list">
            <div className="flex flex-col sm:flex-row justify-between items-start sm:items-center mb-4 gap-2">
              <p className="text-sm font-medium text-muted-foreground">
                {isInitialLoading
                  ? 'Carregando processos...'
                  : `${filtered.length} processo(s) encontrado(s)`}
              </p>
              <TabsList>
                <TabsTrigger value="list">
                  <List className="h-4 w-4 mr-2" /> Lista
                </TabsTrigger>
                <TabsTrigger value="grid">
                  <LayoutGrid className="h-4 w-4 mr-2" /> Grade
                </TabsTrigger>
              </TabsList>
            </div>
            {isInitialLoading ? (
              <div className="py-12 flex flex-col items-center justify-center gap-3 text-muted-foreground">
                <div className="h-8 w-8 rounded-full border-4 border-primary border-t-transparent animate-spin" />
                <p className="text-sm font-medium">Carregando lista de processos...</p>
              </div>
            ) : (
              <>
                <TabsContent value="list" className="grid gap-3">
                  {filtered.map((c) => {
                    const client = state.clients.find((cl) => cl.id === c.clientId)
                    const resp = state.users.find((u) => u.id === c.responsibleId)
                    const creator = c.created_by
                      ? state.users.find((u) => u.id === c.created_by)
                      : resp
                    const createdFormatted = c.created_at ? formatSafeDateTime(c.created_at) : null

                    return (
                      <div
                        key={c.id}
                        className="border p-4 rounded-lg flex flex-col md:flex-row justify-between gap-4 hover:opacity-90 transition-colors bg-card"
                        style={getStatusStyle(c.status)}
                      >
                        <div className="w-full">
                          <div
                            className="flex items-center gap-2 mb-1 flex-wrap"
                            data-native-system-icon="true"
                          >
                            <Link
                              to={`/processos/${c.id}`}
                              className="text-lg font-bold text-primary hover:underline flex items-center gap-2"
                            >
                              {(() => {
                                const sys = state.caseSystems?.find((s) => s.name === c.system)
                                if (sys?.image_url) {
                                  return (
                                    <img
                                      src={sys.image_url}
                                      alt={sys.name}
                                      className="w-5 h-5 object-contain shrink-0"
                                      title={sys.name}
                                    />
                                  )
                                }
                                return null
                              })()}
                              {c.number}
                            </Link>{' '}
                            <CaseFeeBadge hasFees={casesWithFees.has(c.id)} noFees={c.noFees} />
                            {c.isSpecial && (
                              <Star className="h-4 w-4 fill-yellow-400 text-yellow-400" />
                            )}
                            {c.isProblematic && (
                              <span className="text-base leading-none" title="Problemático">
                                💩
                              </span>
                            )}
                            {c.isRestricted && (
                              <span
                                className="text-base leading-none"
                                title="Visibilidade Interna Restrita"
                              >
                                🔒
                              </span>
                            )}
                            <Badge variant="outline">{c.status}</Badge>
                            <Badge variant="secondary" className="text-[10px]">
                              {c.classification || 'SB'}
                            </Badge>
                            <Badge
                              style={{ backgroundColor: getTypeColor(c.type) }}
                              className="text-white border-0 hover:opacity-90"
                            >
                              {c.type}
                            </Badge>
                            {c.parentId && (
                              <Badge variant="secondary" className="text-[10px]">
                                Subprocesso
                              </Badge>
                            )}
                            {c.noFees && (
                              <span className="text-base leading-none" title="Não gera honorários">
                                🚫
                              </span>
                            )}
                          </div>
                          {(creator?.name || createdFormatted) && (
                            <p className="text-[11px] text-muted-foreground">
                              {creator?.name ? `Criado por: ${creator.name}` : ''}
                              {creator?.name && createdFormatted ? ' • ' : ''}
                              {createdFormatted ? `Criado em: ${createdFormatted}` : ''}
                            </p>
                          )}
                          <p className="text-sm font-medium mt-1">
                            {client ? (
                              <Link
                                to={`/clientes/${client.id}`}
                                className="hover:underline text-primary"
                              >
                                {client.name}
                              </Link>
                            ) : (
                              '—'
                            )}{' '}
                            <span className="text-muted-foreground text-xs">({c.position})</span> x{' '}
                            {c.adverseParty}
                          </p>
                          <div className="flex items-center gap-2 mt-2 text-xs text-muted-foreground">
                            <p>
                              Vara: {c.court} •{' '}
                              {c.status && normalizeStr(c.status).includes('concluido')
                                ? `Tramitou durante ${getDetailedDuration(c.startDate, c.updatedAt, c.status)}`
                                : `Tramitando há ${getDetailedDuration(c.startDate, c.updatedAt, c.status)}`}
                            </p>
                            {resp && (
                              <span
                                className="px-2 py-0.5 rounded-full font-medium ml-auto"
                                style={{
                                  backgroundColor: `${resp.color}20`,
                                  color: resp.color,
                                  border: `1px solid ${resp.color}40`,
                                }}
                              >
                                Resp: {resp.name.split(' ')[0]}
                              </span>
                            )}
                          </div>
                          {c.description && (
                            <p
                              className="text-sm text-muted-foreground mt-2 line-clamp-2"
                              title={stripHtml(c.description)}
                            >
                              {stripHtml(c.description)}
                            </p>
                          )}
                          {c.alerts && (
                            <div className="flex gap-1 flex-wrap mt-2">
                              {c.alerts.split(',').map((a) => (
                                <Badge
                                  key={a}
                                  variant="secondary"
                                  className="text-[10px] bg-red-50 text-red-700 border-red-200"
                                >
                                  {getAlertLabel(a)}
                                </Badge>
                              ))}
                            </div>
                          )}
                        </div>
                        <div className="flex items-center gap-2">
                          <Button variant="outline" size="sm" onClick={() => handleOpen(c)}>
                            <Edit className="h-4 w-4" />
                          </Button>
                          {canDeleteRecords && (
                            <AlertDialog>
                              <AlertDialogTrigger asChild>
                                <Button
                                  variant="outline"
                                  size="sm"
                                  className="text-red-500 hover:bg-red-50 bg-white"
                                  title="Excluir"
                                >
                                  <Trash2 className="h-4 w-4" />
                                </Button>
                              </AlertDialogTrigger>
                              <AlertDialogContent>
                                <AlertDialogHeader>
                                  <AlertDialogTitle>Excluir Processo?</AlertDialogTitle>
                                  <AlertDialogDescription>
                                    Esta ação não pode ser desfeita. Isso excluirá o processo
                                    permanentemente, além de tarefas e compromissos atrelados.
                                  </AlertDialogDescription>
                                </AlertDialogHeader>
                                <AlertDialogFooter>
                                  <AlertDialogCancel>Cancelar</AlertDialogCancel>
                                  <AlertDialogAction
                                    className="bg-red-600 hover:bg-red-700"
                                    onClick={() => deleteItem('cases', c.id)}
                                  >
                                    Excluir
                                  </AlertDialogAction>
                                </AlertDialogFooter>
                              </AlertDialogContent>
                            </AlertDialog>
                          )}
                        </div>
                      </div>
                    )
                  })}
                </TabsContent>
                <TabsContent
                  value="grid"
                  className="grid grid-cols-1 md:grid-cols-2 lg:grid-cols-3 gap-4"
                >
                  {filtered.map((c) => {
                    const client = state.clients.find((cl) => cl.id === c.clientId)
                    const resp = state.users.find((u) => u.id === c.responsibleId)
                    const creator = c.created_by
                      ? state.users.find((u) => u.id === c.created_by)
                      : resp
                    const createdFormatted = c.created_at ? formatSafeDateTime(c.created_at) : null
                    const typeColor = getTypeColor(c.type)

                    return (
                      <Card
                        key={c.id}
                        className="relative overflow-hidden group border"
                        style={getStatusStyle(c.status)}
                      >
                        <CardContent className="p-4 pt-5 space-y-3">
                          <div
                            className="flex justify-between items-start gap-2"
                            data-native-system-icon="true"
                          >
                            <Link
                              to={`/processos/${c.id}`}
                              className="font-bold text-primary hover:underline text-sm break-all flex items-start gap-2"
                            >
                              {(() => {
                                const sys = state.caseSystems?.find((s) => s.name === c.system)
                                if (sys?.image_url) {
                                  return (
                                    <img
                                      src={sys.image_url}
                                      alt={sys.name}
                                      className="w-4 h-4 object-contain shrink-0 mt-0.5"
                                      title={sys.name}
                                    />
                                  )
                                }
                                return null
                              })()}
                              {c.number}
                            </Link>
                            <div className="flex items-center gap-1 shrink-0">
                              <CaseFeeBadge hasFees={casesWithFees.has(c.id)} noFees={c.noFees} />
                              {c.isProblematic && (
                                <span className="text-base leading-none" title="Problemático">
                                  💩
                                </span>
                              )}
                              {c.isSpecial && (
                                <Star className="h-4 w-4 fill-yellow-400 text-yellow-400" />
                              )}
                              {c.isRestricted && (
                                <span
                                  className="text-base leading-none"
                                  title="Visibilidade Interna Restrita"
                                >
                                  🔒
                                </span>
                              )}
                            </div>
                          </div>
                          <div className="flex gap-2 flex-wrap">
                            <Badge variant="outline">{c.status}</Badge>
                            <Badge variant="secondary" className="text-[10px]">
                              {c.classification || 'SB'}
                            </Badge>
                            <Badge
                              style={{ backgroundColor: typeColor }}
                              className="text-white border-0 hover:opacity-90"
                            >
                              {c.type}
                            </Badge>
                            {c.parentId && (
                              <Badge variant="secondary" className="text-[10px]">
                                Subprocesso
                              </Badge>
                            )}
                            {c.noFees && (
                              <span className="text-base leading-none" title="Não gera honorários">
                                🚫
                              </span>
                            )}
                          </div>
                          {(creator?.name || createdFormatted) && (
                            <p className="text-[11px] text-muted-foreground">
                              {creator?.name ? `Criado por: ${creator.name}` : ''}
                              {creator?.name && createdFormatted ? ' • ' : ''}
                              {createdFormatted ? `Criado em: ${createdFormatted}` : ''}
                            </p>
                          )}
                          <div className="text-sm space-y-1">
                            <p>
                              <span className="text-muted-foreground">Cliente:</span>{' '}
                              {client ? (
                                <Link
                                  to={`/clientes/${client.id}`}
                                  className="hover:underline text-primary"
                                >
                                  {client.name}
                                </Link>
                              ) : (
                                '—'
                              )}
                            </p>
                            <p>
                              <span className="text-muted-foreground">Adversa:</span>{' '}
                              {c.adverseParty}
                            </p>
                            <p className="flex items-center gap-1">
                              <span className="text-muted-foreground">Resp:</span>{' '}
                              {resp ? (
                                <span
                                  className="text-[10px] px-2 py-0.5 rounded-full font-medium"
                                  style={{
                                    backgroundColor: `${resp.color}20`,
                                    color: resp.color,
                                    border: `1px solid ${resp.color}40`,
                                  }}
                                >
                                  {resp.name}
                                </span>
                              ) : (
                                '—'
                              )}
                            </p>
                            <p>
                              <span className="text-muted-foreground">
                                {c.status && normalizeStr(c.status).includes('concluido')
                                  ? 'Tramitou durante:'
                                  : 'Tramitando há:'}
                              </span>{' '}
                              {getDetailedDuration(c.startDate, c.updatedAt, c.status)}
                            </p>
                            {c.description && (
                              <p
                                className="text-xs text-muted-foreground line-clamp-2 mt-1"
                                title={stripHtml(c.description)}
                              >
                                {stripHtml(c.description)}
                              </p>
                            )}
                          </div>
                          {c.alerts && (
                            <div className="flex gap-1 flex-wrap pt-1">
                              {c.alerts.split(',').map((a) => (
                                <Badge
                                  key={a}
                                  variant="secondary"
                                  className="text-[10px] bg-red-50 text-red-700 border-red-200"
                                >
                                  {getAlertLabel(a)}
                                </Badge>
                              ))}
                            </div>
                          )}

                          <div className="flex gap-2 pt-2 border-t mt-3">
                            <Button
                              variant="outline"
                              size="sm"
                              className="w-full bg-white"
                              onClick={() => handleOpen(c)}
                            >
                              <Edit className="h-4 w-4 mr-2" /> Editar
                            </Button>
                            {canDeleteRecords && (
                              <AlertDialog>
                                <AlertDialogTrigger asChild>
                                  <Button
                                    variant="outline"
                                    size="sm"
                                    className="text-red-500 hover:bg-red-50 shrink-0 bg-white"
                                    title="Excluir"
                                  >
                                    <Trash2 className="h-4 w-4" />
                                  </Button>
                                </AlertDialogTrigger>
                                <AlertDialogContent>
                                  <AlertDialogHeader>
                                    <AlertDialogTitle>Excluir Processo?</AlertDialogTitle>
                                    <AlertDialogDescription>
                                      Esta ação não pode ser desfeita. Isso excluirá o processo
                                      permanentemente, além de tarefas e compromissos atrelados.
                                    </AlertDialogDescription>
                                  </AlertDialogHeader>
                                  <AlertDialogFooter>
                                    <AlertDialogCancel>Cancelar</AlertDialogCancel>
                                    <AlertDialogAction
                                      className="bg-red-600 hover:bg-red-700"
                                      onClick={() => deleteItem('cases', c.id)}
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
              </>
            )}
          </Tabs>
        </CardContent>
      </Card>
    </div>
  )
}
