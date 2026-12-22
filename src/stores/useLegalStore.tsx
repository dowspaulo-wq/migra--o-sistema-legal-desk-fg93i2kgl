import React, {
  createContext,
  useContext,
  useState,
  useEffect,
  ReactNode,
  useCallback,
} from 'react'
import {
  LegalState as BaseLegalState,
  initialData,
  Client,
  Case,
  Task,
  Appointment,
  User,
  Transaction,
  PaymentPlan,
} from '../lib/mockData'

export interface Supplier {
  id: string
  name: string
  document?: string
  email?: string
  phone?: string
  status: string
  group_name?: string | null
  created_at?: string
}

export interface CaseSystem {
  id: string
  name: string
  image_url: string | null
  created_at?: string
}

export interface TransactionCase {
  id: string
  transaction_id: string
  case_id: string
  created_at: string
}

export interface LegalState extends BaseLegalState {
  suppliers: Supplier[]
  caseSystems: CaseSystem[]
  transactionCases: TransactionCase[]
  paymentPlans: PaymentPlan[]
}
import { toast } from '@/hooks/use-toast'
import { supabase } from '@/lib/supabase/client'
import { useAuth } from '@/hooks/use-auth'
import { normalizeStr, calculateInstallmentDate } from '@/lib/utils'
import { isNonFinancialFeeType, isSuccessFeeType } from '@/lib/fee-types'
import { canonicalTaskStatus } from '@/lib/taskStatus'
import { AutomationTriggerEvent, AutomationDueType } from '@/lib/mockData'

interface LegalContextType {
  state: LegalState
  isInitialLoading: boolean
  isReloading: boolean
  reloadAllData: () => Promise<void>
  updateItem: (table: string, id: string, changes: any) => void
  deleteItem: (table: string, id: string) => Promise<boolean>
  addLog: (action: string, entity: string, details: string) => void
  addClient: (client: Omit<Client, 'id'>) => Promise<Client | null>
  generateOnboardingTasks: (clientId: string, responsibleId?: string | null) => Promise<Task[]>
  generateCaseOnboardingTasks: (
    caseId: string,
    clientId: string,
    responsibleId?: string | null,
    caseNumber?: string | null,
  ) => Promise<Task[]>
  addCase: (newCase: Omit<Case, 'id' | 'updatedAt'>) => void
  addTask: (task: Omit<Task, 'id'>) => void
  executeAutomationRules: (
    event: AutomationTriggerEvent,
    context: {
      clientId?: string | null
      caseId?: string | null
      caseType?: string | null
      newCaseStatus?: string | null
      completedTaskType?: string | null
      responsibleId?: string | null
      targetName?: string | null
    },
  ) => Promise<Task[]>
  addAppointment: (app: Omit<Appointment, 'id'>) => void
  addTransaction: (t: Omit<Transaction, 'id'> | Omit<Transaction, 'id'>[]) => void
  addSupplier: (s: Omit<Supplier, 'id'>) => void
  addPetition: (p: Omit<any, 'id' | 'created_at'>) => void
  reloadTransactions: () => Promise<void>
  reloadAppointments: () => Promise<void>
  reloadPaymentPlans: () => Promise<void>
  addClientFee: (fee: {
    amount: number
    description: string
    date: string
    clientId: string
    caseIds: string[]
    bankAccount?: string
    status?: string
    installments?: number
    paymentMethod?: string
    feeType?: string
    percentage?: number
  }) => Promise<void>
  addPaymentPlan: (plan: {
    clientId: string
    processId?: string | null
    title: string
    installmentAmount: number
    installmentsCount: number
    periodicity?: string
    firstDueDate: string
    feePercentage: number
    bankAccount?: string
    paymentMethod?: string
    notes?: string
  }) => Promise<{ plan: PaymentPlan; transactions: Transaction[] } | null>
  markRepasseAsDone: (transactionId: string) => Promise<void>
  deletePaymentPlan: (id: string) => Promise<void>
  updateUser: (id: string, changes: Partial<User>) => void
  addUser: (user: any) => void
  renameType: (table: string, column: string, oldVal: string, newVal: string) => void
  setAppointmentTypes: (types: string[]) => Promise<void>
}

const LegalContext = createContext<LegalContextType | undefined>(undefined)

export function LegalStoreProvider({ children }: { children: ReactNode }) {
  const { user } = useAuth()
  const [state, setState] = useState<LegalState>({
    ...initialData,
    suppliers: [],
    caseSystems: [],
    transactionCases: [],
    paymentPlans: [],
  })

  const loadingInitialDataRef = React.useRef(false)
  const initialDataLoadedForUserRef = React.useRef<string | null>(null)
  const [isInitialLoading, setIsInitialLoading] = useState(true)
  const [isReloading, setIsReloading] = useState(false)

  // Função auxiliar de busca paginada e segura para qualquer tabela
  const fetchAllTableRows = async (t: string): Promise<{ data: any[]; error: any }> => {
    const allRows: any[] = []
    const pageSize = 1000
    let from = 0
    const maxPages = 50 // Proteção absoluta contra loops infinitos de paginação

    for (let page = 0; page < maxPages; page++) {
      try {
        const fetchPromise = supabase
          .from(t as any)
          .select('*')
          .range(from, from + pageSize - 1)

        const timeoutPromise = new Promise<{ data: any[] | null; error: any }>((resolve) =>
          setTimeout(
            () => resolve({ data: null, error: new Error(`Timeout na página ${page} de ${t}`) }),
            10000,
          ),
        )

        const { data, error } = await Promise.race([fetchPromise, timeoutPromise])

        if (error) {
          console.warn(`Erro ao buscar página ${page} da tabela ${t}:`, error)
          return { data: allRows, error }
        }

        if (data && Array.isArray(data) && data.length > 0) {
          allRows.push(...data)
          if (data.length < pageSize) {
            break
          }
          from += pageSize
        } else {
          break
        }
      } catch (pageErr) {
        console.warn(`Exceção ao buscar página ${page} da tabela ${t}:`, pageErr)
        return { data: allRows, error: pageErr }
      }
    }

    return { data: allRows, error: null }
  }

  const queryWithTimeout = async (t: string) => {
    try {
      const timeoutPromise = new Promise<{ data: any[]; error: any }>((resolve) =>
        setTimeout(() => resolve({ data: [], error: new Error(`Timeout loading ${t}`) }), 20000),
      )
      return await Promise.race([fetchAllTableRows(t), timeoutPromise])
    } catch (e) {
      console.warn(`Error or timeout fetching table ${t}:`, e)
      return { data: [], error: e }
    }
  }

  const safeSortDateDesc = (arr: any[], field: string) => {
    return (arr || []).sort(
      (a: any, b: any) => new Date(b?.[field] || 0).getTime() - new Date(a?.[field] || 0).getTime(),
    )
  }

  const buildCurrentUser = (authUser: any, userProfile: any) => {
    const userEmailLower = (authUser.email || '').toLowerCase()
    const isDouglas =
      userEmailLower === 'advdouglaspsantos@gmail.com' ||
      userEmailLower === 'dowspaulo@gmail.com' ||
      authUser.id === '6501af65-cd6c-43c3-958a-3091ce93ba78'

    return userProfile
      ? {
          ...initialData.currentUser,
          ...userProfile,
          id: authUser.id,
          email: userProfile.email || authUser.email || '',
          role:
            isDouglas || userProfile.role === 'Admin' || userEmailLower.includes('admin')
              ? 'Admin'
              : userProfile.role || 'User',
          canViewFinance: isDouglas || userProfile.canViewFinance || userProfile.role === 'Admin',
          is_active: userProfile.is_active ?? true,
        }
      : {
          ...initialData.currentUser,
          id: authUser.id,
          email: authUser.email || '',
          name: isDouglas
            ? 'Douglas'
            : authUser.user_metadata?.name || authUser.email?.split('@')[0] || 'User',
          role: isDouglas || userEmailLower.includes('admin') ? 'Admin' : 'User',
          canViewFinance: isDouglas || userEmailLower.includes('admin'),
          is_active: true,
        }
  }

  // Carregamento resiliente e progressivo de dados para o usuário autenticado
  const performLoad = useCallback(async (targetUser: any, isExplicitReload = false) => {
    if (!targetUser) return

    if (isExplicitReload) {
      setIsReloading(true)
    }

    try {
      // 1. Resolver o perfil do usuário
      let userProfile: any = null
      let profileFetchAttempts = 0
      const maxProfileAttempts = 3

      while (!userProfile && profileFetchAttempts < maxProfileAttempts) {
        profileFetchAttempts++
        try {
          const timeoutPromise = new Promise<{ data: any; error: any }>((resolve) =>
            setTimeout(
              () => resolve({ data: null, error: new Error('Timeout profile check') }),
              8000,
            ),
          )
          const res = await Promise.race([
            Promise.resolve(
              supabase.from('profiles').select('*').eq('id', targetUser.id).maybeSingle(),
            ),
            timeoutPromise,
          ])

          if (res.data) {
            userProfile = res.data
            break
          }
        } catch (err) {
          console.warn(`Attempt ${profileFetchAttempts} to fetch user profile failed:`, err)
        }

        if (!userProfile && profileFetchAttempts < maxProfileAttempts) {
          await new Promise((r) => setTimeout(r, 1000))
        }
      }

      // Se o usuário foi desativado explicitamente
      if (userProfile && (userProfile.is_active === false || userProfile.role === 'Inativo')) {
        try {
          await supabase.auth.signOut()
        } catch (signOutErr) {
          console.error('Error on sign out inactive user:', signOutErr)
        }
        window.location.href = '/login?inactive=1'
        return
      }

      const currentUser = buildCurrentUser(targetUser, userProfile)

      // Atualiza o currentUser
      setState((prev) => ({
        ...prev,
        currentUser,
      }))

      // GRUPO 1: Tabelas essenciais do sistema DPSjur
      // (profiles, clients, cases, transactions, tasks, appointments)
      const [profilesRes, clientsRes, casesRes, tasksRes, apptsRes, txnsRes] = await Promise.all([
        queryWithTimeout('profiles'),
        queryWithTimeout('clients'),
        queryWithTimeout('cases'),
        queryWithTimeout('tasks'),
        queryWithTimeout('appointments'),
        queryWithTimeout('transactions'),
      ])

      let profiles = profilesRes?.data || []
      if (currentUser.id && !profiles.some((p: any) => p.id === currentUser.id)) {
        profiles = [currentUser, ...profiles]
      }

      const loadedClients = safeSortDateDesc(clientsRes?.data || [], 'created_at')
      const loadedCases = (casesRes?.data || []).sort(
        (a: any, b: any) =>
          new Date(b?.updatedAt || b?.created_at || 0).getTime() -
          new Date(a?.updatedAt || a?.created_at || 0).getTime(),
      )
      const loadedTasks = safeSortDateDesc(tasksRes?.data || [], 'created_at')
      const loadedAppointments = (apptsRes?.data || []).sort(
        (a: any, b: any) => new Date(a?.date || 0).getTime() - new Date(b?.date || 0).getTime(),
      )
      const loadedTransactions = safeSortDateDesc(txnsRes?.data || [], 'date')

      // GRAVAÇÃO IMEDIATA DO GRUPO ESSENCIAL NO ESTADO (NUNCA descarta por isMounted)
      setState((prev) => ({
        ...prev,
        currentUser,
        users: profiles.length > 0 ? profiles : prev.users,
        clients:
          loadedClients.length > 0
            ? loadedClients
            : prev.clients.length > 0
              ? prev.clients
              : loadedClients,
        cases:
          loadedCases.length > 0 ? loadedCases : prev.cases.length > 0 ? prev.cases : loadedCases,
        tasks:
          loadedTasks.length > 0 ? loadedTasks : prev.tasks.length > 0 ? prev.tasks : loadedTasks,
        appointments:
          loadedAppointments.length > 0
            ? loadedAppointments
            : prev.appointments.length > 0
              ? prev.appointments
              : loadedAppointments,
        transactions:
          loadedTransactions.length > 0
            ? loadedTransactions
            : prev.transactions.length > 0
              ? prev.transactions
              : loadedTransactions,
      }))

      // Libera a tela de carregamento inicial assim que as essenciais terminam!
      setIsInitialLoading(false)
      if (loadedClients.length > 0 || loadedCases.length > 0) {
        initialDataLoadedForUserRef.current = targetUser.id
      }

      // GRUPO 2: Tabelas auxiliares / secundárias
      // (settings, transaction_cases, suppliers, case_systems, petitions, logs, whatsapp_messages, payment_plans)
      const [
        settingsRes,
        txCasesRes,
        suppliersRes,
        caseSystemsRes,
        petitionsRes,
        logsRes,
        whatsappRes,
        paymentPlansRes,
      ] = await Promise.all([
        queryWithTimeout('settings'),
        queryWithTimeout('transaction_cases'),
        queryWithTimeout('suppliers'),
        queryWithTimeout('case_systems'),
        queryWithTimeout('petitions'),
        queryWithTimeout('logs'),
        queryWithTimeout('whatsapp_messages'),
        queryWithTimeout('payment_plans'),
      ])

      const dbSettings = settingsRes?.data?.[0]
      const mergedSettings = {
        ...initialData.settings,
        ...(dbSettings || {}),
        id: dbSettings?.id || 'default',
      }

      if (mergedSettings.asaasApiKey || mergedSettings.asaasApiUrl) {
        import('@/services/asaas').then(({ setCachedAsaasConfig }) => {
          setCachedAsaasConfig({
            apiKey: mergedSettings.asaasApiKey,
            apiUrl: mergedSettings.asaasApiUrl,
          })
        })
      }

      if (mergedSettings.appointmentTypes?.some((t: any) => typeof t === 'string')) {
        const colors = [
          '#ef4444',
          '#f97316',
          '#f59e0b',
          '#84cc16',
          '#22c55e',
          '#10b981',
          '#06b6d4',
          '#0ea5e9',
          '#3b82f6',
          '#6366f1',
          '#8b5cf6',
          '#a855f7',
          '#d946ef',
          '#ec4899',
          '#f43f5e',
        ]
        mergedSettings.appointmentTypes = mergedSettings.appointmentTypes.map(
          (t: any, i: number) => {
            if (typeof t === 'object') return t
            return { label: t, color: colors[i % colors.length] }
          },
        )
        if (mergedSettings.id !== 'default') {
          supabase
            .from('settings')
            .update({ appointmentTypes: mergedSettings.appointmentTypes })
            .eq('id', mergedSettings.id)
            .then()
        }
      }

      const loadedTransactionCases = txCasesRes?.data || []
      const loadedSuppliers = safeSortDateDesc(suppliersRes?.data || [], 'created_at')
      const loadedCaseSystems = safeSortDateDesc(caseSystemsRes?.data || [], 'created_at')
      const loadedPetitions = petitionsRes?.data || []
      const loadedLogs = safeSortDateDesc(logsRes?.data || [], 'created_at')
      const loadedWhatsapp = safeSortDateDesc(whatsappRes?.data || [], 'created_at')
      const loadedPaymentPlans = safeSortDateDesc(paymentPlansRes?.data || [], 'created_at')

      // APLICAÇÃO PROGRESSIVA DO GRUPO AUXILIAR NO ESTADO
      setState((prev) => ({
        ...prev,
        settings: mergedSettings,
        transactionCases:
          loadedTransactionCases.length > 0
            ? loadedTransactionCases
            : prev.transactionCases.length > 0
              ? prev.transactionCases
              : loadedTransactionCases,
        suppliers:
          loadedSuppliers.length > 0
            ? loadedSuppliers
            : prev.suppliers.length > 0
              ? prev.suppliers
              : loadedSuppliers,
        caseSystems:
          loadedCaseSystems.length > 0
            ? loadedCaseSystems
            : prev.caseSystems.length > 0
              ? prev.caseSystems
              : loadedCaseSystems,
        petitions:
          loadedPetitions.length > 0
            ? loadedPetitions
            : prev.petitions.length > 0
              ? prev.petitions
              : loadedPetitions,
        logs: loadedLogs.length > 0 ? loadedLogs : prev.logs.length > 0 ? prev.logs : loadedLogs,
        whatsappMessages:
          loadedWhatsapp.length > 0
            ? loadedWhatsapp
            : prev.whatsappMessages.length > 0
              ? prev.whatsappMessages
              : loadedWhatsapp,
        paymentPlans:
          loadedPaymentPlans.length > 0
            ? loadedPaymentPlans
            : prev.paymentPlans.length > 0
              ? prev.paymentPlans
              : loadedPaymentPlans,
      }))
    } catch (err) {
      console.error('Failed to load initial data', err)
      // Garante fallback do currentUser sem zerar dados anteriores
      setState((prev) => ({
        ...prev,
        currentUser: prev.currentUser.id ? prev.currentUser : buildCurrentUser(targetUser, null),
      }))
    } finally {
      setIsInitialLoading(false)
      setIsReloading(false)
      loadingInitialDataRef.current = false
    }
  }, [])

  useEffect(() => {
    if (!user) {
      initialDataLoadedForUserRef.current = null
      setIsInitialLoading(false)
      return
    }

    // Se já carregamos os dados para este usuário com sucesso, não refaça o carregamento
    // completo inicial a cada reavaliação de efeito ou atualização de sessão
    if (initialDataLoadedForUserRef.current === user.id) {
      setIsInitialLoading(false)
      return
    }

    if (loadingInitialDataRef.current) {
      return
    }
    loadingInitialDataRef.current = true
    setIsInitialLoading(true)

    performLoad(user, false)
  }, [user, performLoad])

  const reloadAllData = useCallback(async () => {
    if (!user) return
    loadingInitialDataRef.current = true
    await performLoad(user, true)
  }, [user, performLoad])

  const addLog = useCallback(
    async (action: string, entity: string, details: string) => {
      if (!state.currentUser.name) return
      const newLog = {
        action,
        entity,
        user: state.currentUser.name,
        date: new Date().toISOString(),
        details,
      }
      const { data } = await supabase.from('logs').insert(newLog).select().single()
      if (data) setState((prev) => ({ ...prev, logs: [data, ...prev.logs].slice(0, 100) }))
    },
    [state.currentUser.name],
  )

  // Exclui no backend e só remove do estado local depois da confirmação.
  // O DELETE com RLS que não libera a linha retorna 0 linhas SEM erro: por isso
  // exigimos o retorno das linhas excluídas antes de fingir sucesso.
  const deleteItem = useCallback(
    async (table: string, id: string): Promise<boolean> => {
      const failDelete = (description: string) => {
        toast({ title: 'Não foi possível excluir', description, variant: 'destructive' })
        return false
      }

      if (table === 'transactions') {
        const { error: linkError } = await supabase
          .from('transaction_cases')
          .delete()
          .eq('transaction_id', id)
        if (linkError) return failDelete(linkError.message)
      }

      const { data, error } = await supabase
        .from(table as any)
        .delete()
        .eq('id', id)
        .select('id')
      if (error) return failDelete(error.message)
      if (!data || data.length === 0) {
        return failDelete(
          'Você não tem permissão para excluir este registro, ou ele já foi removido. Atualize a página e tente novamente.',
        )
      }

      setState((prev) => {
        const newState = {
          ...prev,
          [table]: (prev[table as keyof LegalState] as any[]).filter((item) => item.id !== id),
        }

        // Cascata local espelhando as FKs ON DELETE CASCADE do banco
        if (table === 'clients') {
          newState.cases = prev.cases.filter((c) => c.clientId !== id)
          newState.tasks = prev.tasks.filter((t) => t.clientId !== id)
          newState.appointments = prev.appointments.filter((a) => a.clientId !== id)
          newState.transactions = prev.transactions.filter((t) => t.clientId !== id)
        }
        if (table === 'cases') {
          newState.tasks = prev.tasks.filter((t) => t.relatedProcessId !== id)
          newState.appointments = prev.appointments.filter((a) => a.processId !== id)
          newState.transactions = prev.transactions.filter((t) => t.processId !== id)
        }
        if (table === 'transactions') {
          newState.transactionCases = (prev.transactionCases || []).filter(
            (tc) => tc.transaction_id !== id,
          )
        }
        return newState
      })
      addLog('Excluir', table, `Registro ${id} removido`)
      return true
    },
    [addLog],
  )

  // Motor adicional de Regras de Automação customizadas (Item 1)
  // Coexiste com as automações existentes e nunca altera o comportamento padrão caso não haja regras ativas
  const executeAutomationRules = useCallback(
    async (
      event: AutomationTriggerEvent,
      context: {
        clientId?: string | null
        caseId?: string | null
        caseType?: string | null
        newCaseStatus?: string | null
        completedTaskType?: string | null
        responsibleId?: string | null
        targetName?: string | null
      },
    ): Promise<Task[]> => {
      try {
        const allRules = state.settings?.automationRules || []
        // Filtra apenas regras ativas para o evento correspondente
        const activeRules = allRules.filter((r) => {
          if (!r.active) return false
          if (r.triggerEvent !== event) return false

          // Condição opcional de status do processo
          if (event === 'case_status_changed') {
            if (!r.caseStatusTrigger || !context.newCaseStatus) return false
            if (
              r.caseStatusTrigger.trim().toLowerCase() !==
              context.newCaseStatus.trim().toLowerCase()
            ) {
              return false
            }
          }

          // Condição opcional de tipo de processo
          if (r.caseTypeTrigger && r.caseTypeTrigger.trim()) {
            if (!context.caseType) return false
            if (r.caseTypeTrigger.trim().toLowerCase() !== context.caseType.trim().toLowerCase()) {
              return false
            }
          }

          // Condição opcional de tipo de tarefa concluída
          if (event === 'task_completed' && r.taskTypeTrigger && r.taskTypeTrigger.trim()) {
            if (!context.completedTaskType) return false
            if (
              r.taskTypeTrigger.trim().toLowerCase() !==
              context.completedTaskType.trim().toLowerCase()
            ) {
              return false
            }
          }

          return true
        })

        if (activeRules.length === 0) {
          return []
        }

        const creatorId = state.currentUser?.id || user?.id || null
        const targetClientId = context.clientId || null
        const targetCaseId = context.caseId || null
        const fallbackResp = context.responsibleId || creatorId || null

        // Busca tarefas existentes abertas para trava de duplicidade
        let query = supabase.from('tasks').select('*')
        if (targetClientId) {
          query = query.eq('clientId', targetClientId)
        }
        if (targetCaseId) {
          query = query.eq('relatedProcessId', targetCaseId)
        }
        const { data: dbExisting } = await query

        const isStatusDone = (status?: string | null) => {
          const norm = (status || '').trim().toLowerCase()
          return norm === 'concluída' || norm === 'concluido' || norm === 'concluida'
        }

        const openTaskTitleKeys = new Set<string>()
        for (const t of dbExisting || []) {
          if (!isStatusDone(t.status)) {
            openTaskTitleKeys.add((t.title || '').trim().toLowerCase())
          }
        }
        for (const t of state.tasks || []) {
          const matchClient = !targetClientId || t.clientId === targetClientId
          const matchCase = !targetCaseId || t.relatedProcessId === targetCaseId
          if (matchClient && matchCase && !isStatusDone(t.status)) {
            openTaskTitleKeys.add((t.title || '').trim().toLowerCase())
          }
        }

        const calculateDueDate = (days: number, type?: AutomationDueType) => {
          const now = new Date()
          const targetDays = Math.max(0, Number(days) || 0)
          if (type === 'business_days') {
            let added = 0
            const curr = new Date(now)
            while (added < targetDays) {
              curr.setDate(curr.getDate() + 1)
              const dayOfWeek = curr.getDay()
              // 0 = Domingo, 6 = Sábado
              if (dayOfWeek !== 0 && dayOfWeek !== 6) {
                added++
              }
            }
            return curr.toISOString().split('T')[0]
          }
          // calendar_days por padrão
          const curr = new Date(now)
          curr.setDate(curr.getDate() + targetDays)
          return curr.toISOString().split('T')[0]
        }

        // Executar uma regra de cada vez em try/catch para isolar falhas
        const createdTasks: Task[] = []

        for (const rule of activeRules) {
          try {
            const key = (rule.taskTitle || '').trim().toLowerCase()
            if (openTaskTitleKeys.has(key)) {
              continue // Idempotência: não duplicar tarefa aberta da mesma regra
            }

            const dueDate = calculateDueDate(rule.dueDays, rule.dueType)
            const taskType =
              rule.taskType && rule.taskType.trim() ? rule.taskType.trim() : 'Automação'

            const payload = {
              title: rule.taskTitle,
              description:
                rule.taskDescription ||
                `Gerado automaticamente pela regra "${rule.title}" no evento ${rule.triggerEvent}`,
              clientId: targetClientId,
              relatedProcessId: targetCaseId,
              status: 'pendente',
              priority: rule.taskPriority || 'Média',
              type: taskType,
              dueDate,
              // 'creator': o colaborador logado que disparou a automação; sem usuário logado,
              // cai no responsável do registro. Regras sem responsibleMode seguem como antes.
              responsibleId:
                rule.responsibleMode === 'creator'
                  ? state.currentUser?.id || user?.id || context.responsibleId || null
                  : rule.responsibleId || fallbackResp,
              created_by: creatorId,
            }

            const { data, error } = await supabase
              .from('tasks')
              .insert(payload as any)
              .select()
              .single()

            if (error) {
              console.error(`Erro ao criar tarefa para regra "${rule.title}":`, error)
              continue
            }

            if (data) {
              openTaskTitleKeys.add(key)
              createdTasks.push(data as Task)
            }
          } catch (ruleErr) {
            console.error(`Exceção ao processar regra de automação "${rule.title}":`, ruleErr)
          }
        }

        if (createdTasks.length > 0) {
          setState((prev) => {
            const existingIds = new Set(prev.tasks.map((t) => t.id))
            const fresh = createdTasks.filter((t) => !existingIds.has(t.id))
            return {
              ...prev,
              tasks: [...fresh, ...prev.tasks],
            }
          })
        }

        return createdTasks
      } catch (err) {
        console.error('Falha inesperada no motor de regras de automação:', err)
        return []
      }
    },
    [state.settings?.automationRules, state.tasks, state.currentUser?.id, user?.id],
  )

  const updateItem = useCallback(
    async (table: string, id: string, changes: any) => {
      if (changes === null || changes._delete) return deleteItem(table, id)

      let originalItem: any

      if (table === 'settings') {
        const previousSettings = state.settings
        setState((prev) => ({ ...prev, settings: { ...prev.settings, ...changes } }))
        if (changes.asaasApiKey !== undefined || changes.asaasApiUrl !== undefined) {
          import('@/services/asaas').then(({ setCachedAsaasConfig }) => {
            setCachedAsaasConfig({
              apiKey:
                changes.asaasApiKey !== undefined
                  ? changes.asaasApiKey
                  : previousSettings.asaasApiKey,
              apiUrl:
                changes.asaasApiUrl !== undefined
                  ? changes.asaasApiUrl
                  : previousSettings.asaasApiUrl,
            })
          })
        }

        try {
          if (id && id !== 'default') {
            const { error } = await supabase
              .from(table as any)
              .update(changes as any)
              .eq('id', id)
            if (error) throw error
          } else {
            const { data, error } = await supabase
              .from(table as any)
              .insert(changes as any)
              .select('id')
              .single()
            if (error) throw error
            if (data && 'id' in data)
              setState((prev) => ({
                ...prev,
                settings: { ...prev.settings, id: (data as any).id },
              }))
          }
        } catch (dbErr: any) {
          // Em caso de erro no banco (ex: coluna inexistente no VPS), faz rollback do estado local e do cache
          setState((prev) => ({ ...prev, settings: previousSettings }))
          if (changes.asaasApiKey !== undefined || changes.asaasApiUrl !== undefined) {
            import('@/services/asaas').then(({ setCachedAsaasConfig }) => {
              setCachedAsaasConfig({
                apiKey: previousSettings.asaasApiKey,
                apiUrl: previousSettings.asaasApiUrl,
              })
            })
          }
          throw dbErr
        }
      } else {
        let finalChanges = { ...changes }

        // Sanitização geral contra chaves estranhas/vazamentos de UI
        delete finalChanges.table
        delete finalChanges._previousStatus
        delete finalChanges.feeConfig
        delete finalChanges.isNew

        if (table === 'suppliers') {
          // A coluna group_name NÃO existe na tabela suppliers do banco VPS
          delete finalChanges.group_name
        }

        if (table === 'tasks') {
          // A tabela tasks no Postgres NÃO possui a coluna updatedAt — apenas created_at.
          // Previne que updatedAt enviado acidentalmente quebre a atualização via PostgREST.
          delete finalChanges.updatedAt
          delete finalChanges.updated_at
          if (finalChanges.status) {
            finalChanges.status = canonicalTaskStatus(finalChanges.status)
          }

          // Normaliza todas as colunas UUID da tabela tasks:
          // Postgres recusa string vazia "" para uuid (ex.: relatedProcessId/processo não vinculado).
          // Se vier vazio, whitespace ou 'none', normaliza para null.
          const taskUuidFields = [
            'relatedProcessId',
            'clientId',
            'responsibleId',
            'created_by',
            'completed_by',
          ]
          for (const field of taskUuidFields) {
            if (field in finalChanges) {
              const val = finalChanges[field]
              if (val === undefined || val === null) {
                finalChanges[field] = null
              } else {
                const str = String(val).trim()
                if (!str || str === 'none' || str === 'undefined' || str === 'null') {
                  finalChanges[field] = null
                } else {
                  finalChanges[field] = str
                }
              }
            }
          }
        }

        if (table === 'payment_plans') {
          const allowedPaymentPlanColumns = new Set([
            'id',
            'clientId',
            'processId',
            'title',
            'installmentAmount',
            'installmentsCount',
            'periodicity',
            'firstDueDate',
            'feePercentage',
            'clientPercentage',
            'feeInstallmentAmount',
            'clientInstallmentAmount',
            'totalAmount',
            'totalFeeAmount',
            'totalClientAmount',
            'bankAccount',
            'paymentMethod',
            'status',
            'notes',
            'created_at',
            'updated_at',
          ])
          const sanitized: Record<string, any> = {}
          for (const [k, v] of Object.entries(finalChanges)) {
            if (allowedPaymentPlanColumns.has(k)) {
              sanitized[k] = v
            }
          }
          finalChanges = sanitized
        }

        if (table === 'transactions') {
          const allowedTransactionColumns = new Set([
            'id',
            'description',
            'amount',
            'type',
            'category',
            'status',
            'date',
            'clientId',
            'processId',
            'created_at',
            'sendToFinance',
            'bankAccount',
            'supplierId',
            'asaas_id',
            'payment_method',
            'recurring_id',
            'percentage',
            'pendente_vinculo',
            'origem',
            'plan_id',
            'pair_id',
            'installment_number',
            'installment_total',
            'supplier_group',
          ])
          const sanitized: Record<string, any> = {}
          for (const [k, v] of Object.entries(finalChanges)) {
            if (allowedTransactionColumns.has(k)) {
              sanitized[k] = v
            }
          }
          finalChanges = sanitized

          if (finalChanges.supplierId && !finalChanges.supplier_group) {
            const sup = state.suppliers.find((s) => s.id === finalChanges.supplierId)
            if (sup?.group_name) {
              finalChanges.supplier_group = sup.group_name
            }
          }
        }

        setState((prev) => {
          const arr = prev[table as keyof LegalState] as any[]
          originalItem = arr?.find((item) => item.id === id)

          if (table === 'cases') {
            if (finalChanges.noFees !== undefined || finalChanges.no_fees !== undefined) {
              finalChanges.noFees = Boolean(finalChanges.noFees ?? finalChanges.no_fees ?? false)
            } else if (originalItem && originalItem.noFees !== undefined) {
              finalChanges.noFees = Boolean(originalItem.noFees)
            }
          }

          if (table === 'cases' && changes.status) {
            const isConcluidoNew = normalizeStr(changes.status).includes('concluido')
            const isConcluidoOld = originalItem?.status
              ? normalizeStr(originalItem.status).includes('concluido')
              : false
            if (isConcluidoNew && !isConcluidoOld) {
              finalChanges.updatedAt = new Date().toISOString().split('T')[0]
            }
          }

          if (table === 'tasks' && finalChanges.status !== undefined) {
            const isFinishing =
              finalChanges.status &&
              (String(finalChanges.status).toLowerCase() === 'concluída' ||
                String(finalChanges.status).toLowerCase() === 'concluído')
            const wasDone =
              originalItem?.status &&
              (String(originalItem.status).toLowerCase() === 'concluída' ||
                String(originalItem.status).toLowerCase() === 'concluído')

            if (isFinishing && !wasDone && finalChanges.completed_by === undefined) {
              finalChanges.completed_by = state.currentUser?.id || user?.id || null
            } else if (!isFinishing && wasDone && finalChanges.completed_by === undefined) {
              finalChanges.completed_by = null
            }
          }

          return {
            ...prev,
            [table]: arr?.map((item) => (item.id === id ? { ...item, ...finalChanges } : item)),
          }
        })

        let { error: updateError } = await supabase
          .from(table as any)
          .update(finalChanges as any)
          .eq('id', id)

        // Retry para erro PGRST204 (schema cache desatualizado)
        if (
          updateError &&
          typeof updateError.message === 'string' &&
          updateError.message.includes('in the schema cache')
        ) {
          console.warn(
            `PGRST204 detectado ao atualizar ${table}, tentando recarregar schema cache e reenviar...`,
          )
          try {
            if (typeof (supabase as any).rest?.reloadSchema === 'function') {
              await (supabase as any).rest.reloadSchema()
            }
          } catch (rErr) {
            console.warn('supabase.rest.reloadSchema() falhou ou não existe:', rErr)
          }
          await new Promise((resolve) => setTimeout(resolve, 300))
          const retryRes = await supabase
            .from(table as any)
            .update(finalChanges as any)
            .eq('id', id)
          updateError = retryRes.error
        }

        if (updateError) {
          console.error(`Erro ao atualizar registro na tabela ${table}:`, updateError)
          toast({
            title: 'Erro ao salvar',
            description: updateError.message,
            variant: 'destructive',
          })
          return
        }

        if (table === 'cases' && changes.status && originalItem) {
          const oldStatus = originalItem.status
          const newStatus = changes.status
          if (oldStatus !== newStatus) {
            executeAutomationRules('case_status_changed', {
              caseId: id,
              clientId: (originalItem as any).clientId,
              caseType: (originalItem as any).type,
              responsibleId: (originalItem as any).responsibleId,
              newCaseStatus: newStatus,
              targetName: (originalItem as any).number,
            }).catch((err) => {
              console.error('Erro ao executar regras de mudança de status de processo:', err)
            })
          }
        }

        if (table === 'tasks' && changes.status && originalItem) {
          const oldStatus = originalItem.status
          const newStatus = changes.status
          const isFinishing =
            String(newStatus).toLowerCase() === 'concluída' ||
            String(newStatus).toLowerCase() === 'concluído' ||
            String(newStatus).toLowerCase() === 'concluida'
          const wasDone =
            oldStatus &&
            (String(oldStatus).toLowerCase() === 'concluída' ||
              String(oldStatus).toLowerCase() === 'concluído' ||
              String(oldStatus).toLowerCase() === 'concluida')

          if (isFinishing && !wasDone) {
            executeAutomationRules('task_completed', {
              caseId: (originalItem as any).relatedProcessId || null,
              clientId: (originalItem as any).clientId || null,
              completedTaskType: (originalItem as any).type || null,
              responsibleId: (originalItem as any).responsibleId || null,
              targetName: (originalItem as any).title || null,
            }).catch((err) => {
              console.error('Erro ao executar regras de tarefa concluída:', err)
            })
          }
        }

        if (table === 'appointments' && originalItem) {
          const updatedItem = { ...originalItem, ...changes }
          const wasHoliday = originalItem.type?.toLowerCase() === 'feriado'
          const isHoliday = updatedItem.type?.toLowerCase() === 'feriado'
          const dateChanged = originalItem.date !== updatedItem.date

          if (isHoliday && (!wasHoliday || dateChanged)) {
            const [y, m, d] = updatedItem.date.split('-')
            const isLeapDay = m === '02' && d === '29'
            const futureHolidays = []
            for (let i = 1; i <= 5; i++) {
              let ny = parseInt(y) + i
              let nm = m
              let nd = d
              if (isLeapDay && !((ny % 4 === 0 && ny % 100 !== 0) || ny % 400 === 0)) {
                nm = '02'
                nd = '28'
              }
              futureHolidays.push({
                title: updatedItem.title,
                type: updatedItem.type,
                priority: 'Baixa',
                date: `${ny}-${nm}-${nd}`,
                time: updatedItem.time,
                description: updatedItem.description,
                responsibleId: updatedItem.responsibleId,
                clientId: updatedItem.clientId,
                processId: updatedItem.processId,
              })
            }
            supabase
              .from('appointments')
              .insert(futureHolidays)
              .select()
              .then(({ data, error }) => {
                if (data && !error) {
                  setState((prev) => ({
                    ...prev,
                    appointments: [...data, ...prev.appointments].sort(
                      (a, b) => new Date(a.date).getTime() - new Date(b.date).getTime(),
                    ),
                  }))
                }
              })
          }
        }
      }
    },
    [deleteItem, executeAutomationRules, state.currentUser?.id, user?.id],
  )

  const generateOnboardingTasks = useCallback(
    async (clientId: string, responsibleId?: string | null): Promise<Task[]> => {
      const s = state.settings
      const steps =
        Array.isArray(s?.onboardingChecklist) && s.onboardingChecklist.length > 0
          ? [...s.onboardingChecklist]
              .filter((st) => !st.type || st.type === 'cliente')
              .sort((a, b) => (a.order ?? 0) - (b.order ?? 0))
          : [
              {
                id: 'step-client-1',
                title: 'Cadastrar cliente',
                order: 1,
                type: 'cliente' as const,
              },
              {
                id: 'step-client-2',
                title: 'Cadastrar processo(s)',
                order: 2,
                type: 'cliente' as const,
              },
              {
                id: 'step-client-3',
                title: 'Coletar documentos',
                order: 3,
                type: 'cliente' as const,
              },
            ]

      const fallbackResponsible = responsibleId || state.currentUser?.id || user?.id || null
      const createdBy = state.currentUser?.id || user?.id || null
      const todayStr = new Date().toISOString().split('T')[0]

      // Helper para identificar se uma tarefa está concluída
      const isStatusDone = (status?: string | null) => {
        const normalized = (status || '').trim().toLowerCase()
        return (
          normalized === 'concluída' || normalized === 'concluido' || normalized === 'concluida'
        )
      }

      // Buscar tarefas existentes no banco para este cliente e tipo Onboarding
      // Garante visão fresca mesmo se o estado em memória estiver dessincronizado
      const { data: dbExistingTasks, error: fetchErr } = await supabase
        .from('tasks')
        .select('*')
        .eq('clientId', clientId)
        .ilike('type', '%onboarding%')

      if (fetchErr) {
        console.warn(
          'Falha ao consultar tarefas existentes no banco, usando memória local:',
          fetchErr,
        )
      }

      // Combinar estado em memória + dados frescos do banco (tarefas de cliente NÃO possuem relatedProcessId)
      const memExisting = (state.tasks || []).filter(
        (t) =>
          t.clientId === clientId &&
          !t.relatedProcessId &&
          (t.type === 'Onboarding' || (t.type || '').toLowerCase().includes('onboarding')),
      )
      const mergedExisting: Task[] = [...((dbExistingTasks as Task[]) || [])]
      const existingDbIds = new Set(mergedExisting.map((t) => t.id))
      for (const t of memExisting) {
        if (!existingDbIds.has(t.id)) {
          mergedExisting.push(t)
        }
      }

      // Filtrar tarefas abertas (não concluídas) e mapear por chave normalizada do título
      const openTaskTitleKeys = new Set<string>()
      let hasAnyDoneTask = false

      for (const t of mergedExisting) {
        const done = isStatusDone(t.status)
        if (done) {
          hasAnyDoneTask = true
        } else {
          openTaskTitleKeys.add((t.title || '').trim().toLowerCase())
        }
      }

      // REGRA ANTI-DUPLICIDADE:
      // Se já existir tarefa Onboarding para este cliente + etapa aberta (não concluída), NÃO recriar.
      // Se o checklist inteiro anterior tiver sido 100% concluído (todas as etapas done),
      // a recriação (recomeçar onboarding) é permitida.
      const candidateSteps = steps.filter((step) => {
        const key = (step.title || '').trim().toLowerCase()
        return !openTaskTitleKeys.has(key)
      })

      if (candidateSteps.length === 0) {
        // Nenhuma etapa pendente a ser criada (todas já existem abertas)
        return []
      }

      // Se há tarefas anteriores (já iniciadas) ou concluídas, a primeira etapa não deve vir auto-concluída
      const shouldFirstStepBeDone = !hasAnyDoneTask && mergedExisting.length === 0

      const tasksToInsert = candidateSteps.map((step) => {
        // Localiza a posição original no checklist para montar descrição e status inicial
        const originalIndex = steps.findIndex(
          (s) =>
            s.id === step.id || s.title.trim().toLowerCase() === step.title.trim().toLowerCase(),
        )
        const stepNum = originalIndex >= 0 ? originalIndex + 1 : step.order || 1
        const initialStatus =
          originalIndex === 0 && shouldFirstStepBeDone ? 'Concluída' : 'pendente'

        return {
          title: step.title,
          clientId,
          relatedProcessId: null,
          status: 'Pendente',
          priority: 'Média',
          type: 'Onboarding',
          description: `Etapa ${stepNum} do Onboarding de Cliente Novo`,
          responsibleId: step.responsibleId || fallbackResponsible,
          created_by: createdBy,
          dueDate: todayStr,
        }
      })

      const { data, error } = await supabase
        .from('tasks')
        .insert(tasksToInsert as any)
        .select()

      if (error) {
        console.error('Erro ao gerar tarefas de onboarding:', error)
        toast({
          title: 'Aviso de Onboarding',
          description: 'Houve falha ao gerar as etapas de onboarding.',
          variant: 'destructive',
        })
        return []
      }

      if (data && data.length > 0) {
        setState((prev) => {
          const existingIds = new Set(prev.tasks.map((t) => t.id))
          const fresh = (data as Task[]).filter((t) => !existingIds.has(t.id))
          return {
            ...prev,
            tasks: [...fresh, ...prev.tasks],
          }
        })
      }

      return (data as Task[]) || []
    },
    [state.settings?.onboardingChecklist, state.currentUser?.id, state.tasks, user?.id],
  )

  const generateCaseOnboardingTasks = useCallback(
    async (
      caseId: string,
      clientId: string,
      responsibleId?: string | null,
      caseNumber?: string | null,
    ): Promise<Task[]> => {
      const s = state.settings
      const steps =
        Array.isArray(s?.caseOnboardingChecklist) && s.caseOnboardingChecklist.length > 0
          ? [...s.caseOnboardingChecklist]
              .filter((st) => !st.type || st.type === 'processo')
              .sort((a, b) => (a.order ?? 0) - (b.order ?? 0))
          : [
              {
                id: 'step-case-1',
                title: 'Redigir procuração',
                order: 1,
                type: 'processo' as const,
              },
              {
                id: 'step-case-2',
                title: 'Redigir declaração de hipossuficiência',
                order: 2,
                type: 'processo' as const,
              },
              { id: 'step-case-3', title: 'Redigir contrato', order: 3, type: 'processo' as const },
              {
                id: 'step-case-4',
                title: 'Lançar honorários',
                order: 4,
                type: 'processo' as const,
              },
              {
                id: 'step-case-5',
                title: 'Tratar documentos (qualidade/PDFs)',
                order: 5,
                type: 'processo' as const,
              },
              {
                id: 'step-case-6',
                title: 'Monitorar assinaturas',
                order: 6,
                type: 'processo' as const,
              },
            ]

      const fallbackResponsible = responsibleId || state.currentUser?.id || user?.id || null
      const createdBy = state.currentUser?.id || user?.id || null
      const todayStr = new Date().toISOString().split('T')[0]

      const isStatusDone = (status?: string | null) => {
        const normalized = (status || '').trim().toLowerCase()
        return (
          normalized === 'concluída' || normalized === 'concluido' || normalized === 'concluida'
        )
      }

      // Buscar tarefas de onboarding já vinculadas a este processo
      const { data: dbExistingTasks, error: fetchErr } = await supabase
        .from('tasks')
        .select('*')
        .eq('relatedProcessId', caseId)
        .ilike('type', '%onboarding%')

      if (fetchErr) {
        console.warn(
          'Falha ao consultar tarefas de onboarding do processo no banco, usando memória local:',
          fetchErr,
        )
      }

      const memExisting = (state.tasks || []).filter(
        (t) =>
          t.relatedProcessId === caseId &&
          (t.type === 'Onboarding' || (t.type || '').toLowerCase().includes('onboarding')),
      )
      const mergedExisting: Task[] = [...((dbExistingTasks as Task[]) || [])]
      const existingDbIds = new Set(mergedExisting.map((t) => t.id))
      for (const t of memExisting) {
        if (!existingDbIds.has(t.id)) {
          mergedExisting.push(t)
        }
      }

      const openTaskTitleKeys = new Set<string>()
      for (const t of mergedExisting) {
        const done = isStatusDone(t.status)
        if (!done) {
          openTaskTitleKeys.add((t.title || '').trim().toLowerCase())
        }
      }

      // Regra anti-duplicidade por etapa aberta
      const candidateSteps = steps.filter((step) => {
        const key = (step.title || '').trim().toLowerCase()
        return !openTaskTitleKeys.has(key)
      })

      if (candidateSteps.length === 0) {
        return []
      }

      const displayNum = caseNumber || 'Processo'
      const tasksToInsert = candidateSteps.map((step) => {
        const originalIndex = steps.findIndex(
          (s) =>
            s.id === step.id || s.title.trim().toLowerCase() === step.title.trim().toLowerCase(),
        )
        const stepNum = originalIndex >= 0 ? originalIndex + 1 : step.order || 1

        return {
          title: step.title,
          clientId,
          relatedProcessId: caseId,
          status: 'Pendente',
          priority: 'Média',
          type: 'Onboarding',
          description: `Etapa ${stepNum} do Onboarding de Processo (${displayNum})`,
          responsibleId: step.responsibleId || fallbackResponsible,
          created_by: createdBy,
          dueDate: todayStr,
        }
      })

      const { data, error } = await supabase
        .from('tasks')
        .insert(tasksToInsert as any)
        .select()

      if (error) {
        console.error('Erro ao gerar tarefas de onboarding do processo:', error)
        toast({
          title: 'Aviso de Onboarding de Processo',
          description: 'Houve falha ao gerar as etapas de onboarding do processo.',
          variant: 'destructive',
        })
        return []
      }

      if (data && data.length > 0) {
        setState((prev) => {
          const existingIds = new Set(prev.tasks.map((t) => t.id))
          const fresh = (data as Task[]).filter((t) => !existingIds.has(t.id))
          return {
            ...prev,
            tasks: [...fresh, ...prev.tasks],
          }
        })
      }

      return (data as Task[]) || []
    },
    [state.settings?.caseOnboardingChecklist, state.currentUser?.id, state.tasks, user?.id],
  )

  const addClient = useCallback(
    async (client: Omit<Client, 'id'>) => {
      const creatorId = state.currentUser?.id || user?.id || null
      const clientPayload = {
        ...client,
        created_by: (client as any).created_by || creatorId,
      }
      const { data, error } = await supabase
        .from('clients')
        .insert(clientPayload as any)
        .select()
        .single()
      if (error) {
        toast({ title: 'Erro', description: error.message, variant: 'destructive' })
        return null
      }

      // Dispara automaticamente as tarefas de onboarding com base no modelo configurado
      await generateOnboardingTasks(data.id, data.responsibleId)

      // Executa regras de automação customizadas adicionais no cadastro de cliente
      try {
        await executeAutomationRules('client_created', {
          clientId: data.id,
          responsibleId: data.responsibleId,
          targetName: data.name,
        })
      } catch (autoErr) {
        console.error('Erro ao executar regras de automação no cadastro de cliente:', autoErr)
      }

      // Sincroniza todas as tarefas geradas do cliente
      const { data: allClientTasks } = await supabase
        .from('tasks')
        .select('*')
        .eq('clientId', data.id)

      setState((prev) => {
        const existingTaskIds = new Set(prev.tasks.map((t) => t.id))
        const freshTasks = (allClientTasks || []).filter((t: any) => !existingTaskIds.has(t.id))
        return {
          ...prev,
          clients: [data as any, ...prev.clients],
          tasks: freshTasks.length > 0 ? [...freshTasks, ...prev.tasks] : prev.tasks,
        }
      })
      toast({
        title: 'Cliente adicionado',
        description: 'Checklist de Onboarding disparado com sucesso!',
      })
      return data as Client
    },
    [generateOnboardingTasks, executeAutomationRules, state.currentUser?.id, user?.id],
  )

  const addTask = useCallback(
    async (task: Omit<Task, 'id'>) => {
      const rawTaskPayload: any = {
        ...task,
        status: canonicalTaskStatus(task.status || 'Pendente'),
        created_by: (task as any).created_by || state.currentUser?.id || user?.id || null,
      }

      delete rawTaskPayload.table
      delete rawTaskPayload._previousStatus
      delete rawTaskPayload.feeConfig
      delete rawTaskPayload.isNew
      delete rawTaskPayload.updatedAt
      delete rawTaskPayload.updated_at

      // Normaliza todas as colunas UUID da tabela tasks para evitar erro de sintaxe uuid ""
      const taskUuidFields = [
        'relatedProcessId',
        'clientId',
        'responsibleId',
        'created_by',
        'completed_by',
      ]
      for (const field of taskUuidFields) {
        if (field in rawTaskPayload) {
          const val = rawTaskPayload[field]
          if (val === undefined || val === null) {
            rawTaskPayload[field] = null
          } else {
            const str = String(val).trim()
            if (!str || str === 'none' || str === 'undefined' || str === 'null') {
              rawTaskPayload[field] = null
            } else {
              rawTaskPayload[field] = str
            }
          }
        }
      }

      const { data, error } = await supabase
        .from('tasks')
        .insert(rawTaskPayload as any)
        .select()
        .single()
      if (error) return toast({ title: 'Erro', description: error.message, variant: 'destructive' })
      if (data) {
        setState((prev) => ({ ...prev, tasks: [data, ...prev.tasks] }))
        toast({ title: 'Tarefa adicionada com sucesso!' })
      }
    },
    [state.currentUser?.id, user?.id],
  )

  const addCase = useCallback(
    async (newCasePayload: any) => {
      const { feeConfig, _previousStatus, isNew, ...caseData } = newCasePayload
      if (feeConfig && feeConfig.hasFees) {
        caseData.feeType = feeConfig.feeType
        caseData.feeValue = parseFloat(feeConfig.feeValue || '0')
        caseData.feeInstallments = parseInt(feeConfig.feeInstallments || '1', 10)
      }
      const creatorId = state.currentUser?.id || user?.id || null
      const resolvedNoFees = Boolean(caseData.noFees ?? caseData.no_fees ?? false)
      const fullCase = {
        ...caseData,
        noFees: resolvedNoFees,
        updatedAt: new Date().toISOString().split('T')[0],
        created_by: caseData.created_by || creatorId,
      }
      const { data, error } = await supabase
        .from('cases')
        .insert(fullCase as any)
        .select()
        .single()
      if (error) return toast({ title: 'Erro', description: error.message, variant: 'destructive' })
      setState((prev) => ({ ...prev, cases: [data as any, ...prev.cases] }))
      toast({ title: fullCase.parentId ? 'Subprocesso adicionado' : 'Processo adicionado' })

      // Dispara automaticamente as tarefas de onboarding de PROCESSO apenas para processos principais (não subprocessos)
      // Subprocessos (com parentId) NÃO devem gerar tarefas de onboarding automaticamente (requisito v0.0.637)
      if (!fullCase.parentId) {
        try {
          await generateCaseOnboardingTasks(data.id, data.clientId, data.responsibleId, data.number)
        } catch (onbErr) {
          console.error('Erro ao disparar onboarding de processo:', onbErr)
        }
      }

      // Executa regras de automação customizadas adicionais no cadastro de processo
      try {
        await executeAutomationRules('case_created', {
          caseId: data.id,
          clientId: data.clientId,
          caseType: data.type,
          responsibleId: data.responsibleId,
          targetName: data.number,
        })
      } catch (autoErr) {
        console.error('Erro ao executar regras de automação no cadastro de processo:', autoErr)
      }

      // Se estiver marcado para não gerar honorários, não gera lançamentos no financeiro
      if (fullCase.noFees) {
        return
      }

      if (feeConfig && feeConfig.hasFees) {
        const isNonFinancial = isNonFinancialFeeType(feeConfig.feeType || '')
        const isSuccessFee = isSuccessFeeType(feeConfig.feeType || '')
        if (isNonFinancial) {
          toast({ title: 'Honorário não financeiro registrado (sem lançamentos no financeiro).' })
          return
        }
        const val = parseFloat(feeConfig.feeValue || '0')
        const inst = parseInt(feeConfig.feeInstallments || '1', 10)
        if (val > 0 && inst > 0) {
          const recurringId = inst > 1 ? crypto.randomUUID() : null
          const transactions = []
          const dueDateStr = feeConfig.feeFirstDueDate || new Date().toISOString().split('T')[0]
          const installmentValue = val / inst

          for (let i = 0; i < inst; i++) {
            const dateStr = calculateInstallmentDate(dueDateStr, i)

            transactions.push({
              description: `Honorários (${feeConfig.feeType}) - Parcela ${i + 1}/${inst} - Processo ${data.number}`,
              amount: installmentValue,
              type: 'income',
              category: feeConfig.feeType || 'Honorários Contratuais',
              status: 'Previsto',
              date: dateStr,
              processId: data.id,
              clientId: data.clientId,
              percentage: feeConfig.feePercentage ? parseFloat(feeConfig.feePercentage) : undefined,
              sendToFinance: true,
              bankAccount: feeConfig.bankAccount,
              ...(recurringId ? { recurring_id: recurringId } : {}),
            })
          }

          const { data: tData, error: tErr } = await supabase
            .from('transactions')
            .insert(transactions as any)
            .select()
          if (tData && !tErr) {
            setState((prev) => ({
              ...prev,
              transactions: ([...tData, ...prev.transactions] as any[]).sort(
                (a, b) => new Date(b.date || 0).getTime() - new Date(a.date || 0).getTime(),
              ),
            }))
            toast({ title: `${inst} parcela(s) de honorários gerada(s).` })
          }
        }
      }
    },
    [generateCaseOnboardingTasks, executeAutomationRules],
  )

  const addAppointment = useCallback(async (app: Omit<Appointment, 'id'>) => {
    let toInsert = [app]

    if (app.type?.toLowerCase() === 'feriado') {
      app.priority = 'Baixa'
      const [y, m, d] = app.date.split('-')
      const isLeapDay = m === '02' && d === '29'

      for (let i = 1; i <= 5; i++) {
        let ny = parseInt(y) + i
        let nm = m
        let nd = d
        if (isLeapDay && !((ny % 4 === 0 && ny % 100 !== 0) || ny % 400 === 0)) {
          nm = '02'
          nd = '28'
        }
        toInsert.push({
          ...app,
          priority: 'Baixa',
          date: `${ny}-${nm}-${nd}`,
        })
      }
    }

    const { data, error } = await supabase
      .from('appointments')
      .insert(toInsert as any)
      .select()
    if (error) return toast({ title: 'Erro', description: error.message, variant: 'destructive' })
    setState((prev) => ({
      ...prev,
      appointments: [...data, ...prev.appointments].sort(
        (a, b) => new Date(a.date).getTime() - new Date(b.date).getTime(),
      ),
    }))
    toast({ title: 'Agenda atualizada' })
  }, [])

  const addTransaction = useCallback(
    async (t: Omit<Transaction, 'id'> | Omit<Transaction, 'id'>[]) => {
      const rawItems = Array.isArray(t) ? t : [t]
      // Preencher supplier_group automaticamente caso venha com supplierId mas sem supplier_group
      const items = rawItems.map((item) => {
        if ((item as any).supplierId && !(item as any).supplier_group) {
          const sup = state.suppliers.find((s) => s.id === (item as any).supplierId)
          if (sup?.group_name) {
            return { ...item, supplier_group: sup.group_name }
          }
        }
        return item
      })
      const { data, error } = await supabase
        .from('transactions')
        .insert(items as any)
        .select()
      if (error) return toast({ title: 'Erro', description: error.message, variant: 'destructive' })
      if (data) {
        setState((prev) => ({
          ...prev,
          transactions: ([...data, ...prev.transactions] as any[]).sort(
            (a, b) => new Date(b.date || 0).getTime() - new Date(a.date || 0).getTime(),
          ),
        }))
        toast({
          title:
            items.length > 1
              ? `${items.length} Lançamentos adicionados com sucesso!`
              : 'Lançamento adicionado com sucesso!',
        })
      }
    },
    [],
  )

  const addSupplier = useCallback(async (s: Omit<Supplier, 'id'>) => {
    const rawPayload: any = { ...s }
    delete rawPayload.group_name
    delete rawPayload.table
    delete rawPayload._previousStatus
    delete rawPayload.feeConfig
    delete rawPayload.isNew

    const { data, error } = await supabase
      .from('suppliers')
      .insert(rawPayload as any)
      .select()
      .single()
    if (error) return toast({ title: 'Erro', description: error.message, variant: 'destructive' })
    if (data) {
      setState((prev) => ({
        ...prev,
        suppliers: [...prev.suppliers, data],
      }))
      toast({ title: 'Fornecedor adicionado com sucesso!' })
    }
  }, [])

  const addPetition = useCallback(async (p: any) => {
    const { data, error } = await supabase.from('petitions').insert(p).select().single()
    if (error) return toast({ title: 'Erro', description: error.message, variant: 'destructive' })
    if (data) {
      setState((prev) => ({
        ...prev,
        petitions: [data, ...prev.petitions],
      }))
      toast({ title: 'Modelo adicionado com sucesso!' })
    }
  }, [])

  const addPaymentPlan = useCallback(
    async (planData: {
      clientId: string
      processId?: string | null
      title: string
      installmentAmount: number
      installmentsCount: number
      periodicity?: string
      firstDueDate: string
      feePercentage: number
      bankAccount?: string
      paymentMethod?: string
      notes?: string
    }) => {
      const currentRole = (state.currentUser?.role || '').toLowerCase()
      const currentEmail = (state.currentUser?.email || '').toLowerCase()
      const isDouglas =
        currentEmail === 'advdouglaspsantos@gmail.com' ||
        currentEmail === 'dowspaulo@gmail.com' ||
        state.currentUser?.id === '6501af65-cd6c-43c3-958a-3091ce93ba78'
      const isAdmin = isDouglas || currentRole === 'admin' || currentRole === 'adm'
      if (!isAdmin) {
        toast({
          title: 'Acesso negado',
          description: 'Apenas administradores podem criar parcelamentos.',
          variant: 'destructive',
        })
        return null
      }

      const inst = Math.max(1, planData.installmentsCount || 1)
      const installmentAmount = Math.max(0, planData.installmentAmount || 0)
      const feePct = Math.max(0, Math.min(100, planData.feePercentage || 0))
      const clientPct = 100 - feePct

      const feeInstallmentAmount = Math.round(installmentAmount * (feePct / 100) * 100) / 100
      const clientInstallmentAmount =
        Math.round((installmentAmount - feeInstallmentAmount) * 100) / 100

      const totalAmount = Math.round(installmentAmount * inst * 100) / 100
      const totalFeeAmount = Math.round(feeInstallmentAmount * inst * 100) / 100
      const totalClientAmount = Math.round(clientInstallmentAmount * inst * 100) / 100

      const planTitle = planData.title.trim() || `Parcelamento com Repasse (${inst}x)`

      // Sanitização cirúrgica do payload de payment_plans:
      // remove chaves que não sejam colunas legítimas (ex.: table, _previousStatus, feeConfig, isNew)
      const rawPlanPayload: Record<string, any> = {
        ...(planData as any),
        clientId: planData.clientId,
        processId: planData.processId || null,
        title: planTitle,
        installmentAmount,
        installmentsCount: inst,
        periodicity: planData.periodicity || 'mensal',
        firstDueDate: planData.firstDueDate,
        feePercentage: feePct,
        clientPercentage: clientPct,
        feeInstallmentAmount,
        clientInstallmentAmount,
        totalAmount,
        totalFeeAmount,
        totalClientAmount,
        bankAccount: planData.bankAccount || 'ASAAS',
        paymentMethod: planData.paymentMethod || 'PIX',
        status: 'Ativo',
        notes: planData.notes || null,
      }

      delete rawPlanPayload.table
      delete rawPlanPayload._previousStatus
      delete rawPlanPayload.feeConfig
      delete rawPlanPayload.isNew

      const allowedPlanColumns = new Set([
        'clientId',
        'processId',
        'title',
        'installmentAmount',
        'installmentsCount',
        'periodicity',
        'firstDueDate',
        'feePercentage',
        'clientPercentage',
        'feeInstallmentAmount',
        'clientInstallmentAmount',
        'totalAmount',
        'totalFeeAmount',
        'totalClientAmount',
        'bankAccount',
        'paymentMethod',
        'status',
        'notes',
      ])

      const planPayload: Record<string, any> = {}
      for (const [k, v] of Object.entries(rawPlanPayload)) {
        if (allowedPlanColumns.has(k)) {
          planPayload[k] = v
        }
      }

      // 1. Inserir plano na tabela payment_plans com retry para PGRST204
      let { data: createdPlan, error: planError } = await (supabase as any)
        .from('payment_plans')
        .insert(planPayload as any)
        .select()
        .single()

      if (
        planError &&
        typeof planError.message === 'string' &&
        planError.message.includes('in the schema cache')
      ) {
        console.warn(
          'PGRST204 detectado ao inserir payment_plans, tentando recarregar schema cache e reenviar...',
        )
        try {
          if (typeof (supabase as any).rest?.reloadSchema === 'function') {
            await (supabase as any).rest.reloadSchema()
          }
        } catch (rErr) {
          console.warn('supabase.rest.reloadSchema() falhou ou não existe:', rErr)
        }
        await new Promise((resolve) => setTimeout(resolve, 300))
        const retryRes = await (supabase as any)
          .from('payment_plans')
          .insert(planPayload as any)
          .select()
          .single()
        createdPlan = retryRes.data
        planError = retryRes.error
      }

      if (planError || !createdPlan) {
        console.error('Erro ao criar plano de parcelamento:', planError)
        toast({
          title: 'Erro ao criar plano de parcelamento',
          description: planError?.message || 'Falha ao gravar registro.',
          variant: 'destructive',
        })
        return null
      }

      const safePlan = createdPlan as PaymentPlan

      // 2. Gerar pares de lançamentos com pair_id mútuo
      // Precisamos gerar UUIDs para vincular pair_id antes do insert
      const feeTransactions: any[] = []
      const repasseTransactions: any[] = []

      for (let i = 0; i < inst; i++) {
        const dueDate = calculateInstallmentDate(planData.firstDueDate, i)
        const feeId = crypto.randomUUID()
        const repasseId = crypto.randomUUID()

        // Lançamento de Honorários (Receita)
        feeTransactions.push({
          id: feeId,
          plan_id: safePlan.id,
          pair_id: repasseId,
          installment_number: i + 1,
          installment_total: inst,
          description: `Honorários (${feePct}%) - Parcela ${i + 1}/${inst} - ${safePlan.title}`,
          amount: feeInstallmentAmount,
          type: 'income',
          category: 'Honorários Contratuais',
          status: 'Previsto',
          date: dueDate,
          clientId: planData.clientId,
          processId: planData.processId || null,
          percentage: feePct,
          sendToFinance: true,
          bankAccount: planData.bankAccount || 'ASAAS',
          payment_method: planData.paymentMethod || 'PIX',
        })

        // Lançamento de Repasse ao Cliente (Despesa real que afeta o caixa)
        repasseTransactions.push({
          id: repasseId,
          plan_id: safePlan.id,
          pair_id: feeId,
          installment_number: i + 1,
          installment_total: inst,
          description: `Repasse ao Cliente (${clientPct}%) - Parcela ${i + 1}/${inst} - ${safePlan.title}`,
          amount: clientInstallmentAmount,
          type: 'expense',
          category: 'Repasse ao Cliente',
          status: 'Previsto',
          date: dueDate,
          clientId: planData.clientId,
          processId: planData.processId || null,
          percentage: clientPct,
          sendToFinance: true,
          bankAccount: planData.bankAccount || 'ASAAS',
          payment_method: planData.paymentMethod || 'PIX',
        })
      }

      const allNewTransactions = [...feeTransactions, ...repasseTransactions]

      // Sanitização cirúrgica de cada transação do parcelamento
      const allowedTxnCols = new Set([
        'id',
        'plan_id',
        'pair_id',
        'installment_number',
        'installment_total',
        'description',
        'amount',
        'type',
        'category',
        'status',
        'date',
        'clientId',
        'processId',
        'percentage',
        'sendToFinance',
        'bankAccount',
        'payment_method',
      ])

      const sanitizedTxns = allNewTransactions.map((tx) => {
        const cleanTx: Record<string, any> = {}
        for (const [k, v] of Object.entries(tx)) {
          if (allowedTxnCols.has(k)) {
            cleanTx[k] = v
          }
        }
        return cleanTx
      })

      let { data: insertedTxns, error: txnsError } = await supabase
        .from('transactions')
        .insert(sanitizedTxns as any)
        .select()

      if (
        txnsError &&
        typeof txnsError.message === 'string' &&
        txnsError.message.includes('in the schema cache')
      ) {
        console.warn(
          'PGRST204 detectado ao inserir transactions do parcelamento, tentando recarregar schema cache e reenviar...',
        )
        try {
          if (typeof (supabase as any).rest?.reloadSchema === 'function') {
            await (supabase as any).rest.reloadSchema()
          }
        } catch (rErr) {
          console.warn('supabase.rest.reloadSchema() falhou ou não existe:', rErr)
        }
        await new Promise((resolve) => setTimeout(resolve, 300))
        const retryTxnRes = await supabase
          .from('transactions')
          .insert(sanitizedTxns as any)
          .select()
        insertedTxns = retryTxnRes.data
        txnsError = retryTxnRes.error
      }

      if (txnsError) {
        console.error('Erro ao gerar lançamentos do parcelamento:', txnsError)
        // Rollback do plano para consistência
        await (supabase as any).from('payment_plans').delete().eq('id', safePlan.id)
        toast({
          title: 'Erro ao gerar lançamentos do parcelamento',
          description: txnsError.message,
          variant: 'destructive',
        })
        return null
      }

      // 3. Se houver processo vinculado, criar transaction_cases
      if (planData.processId && insertedTxns) {
        const caseLinks = insertedTxns.map((tx: any) => ({
          transaction_id: tx.id,
          case_id: planData.processId,
        }))
        const { data: linkData } = await supabase
          .from('transaction_cases')
          .insert(caseLinks as any)
          .select()

        if (linkData) {
          setState((prev) => ({
            ...prev,
            transactionCases: [...(prev.transactionCases || []), ...linkData],
          }))
        }
      }

      // 4. Atualizar estado local
      setState((prev) => ({
        ...prev,
        paymentPlans: [createdPlan, ...(prev.paymentPlans || [])],
        transactions: (
          [...(insertedTxns || allNewTransactions), ...prev.transactions] as any[]
        ).sort((a, b) => new Date(b.date || 0).getTime() - new Date(a.date || 0).getTime()),
      }))

      toast({
        title: 'Parcelamento criado com sucesso!',
        description: `${inst} parcelas (${inst * 2} lançamentos vinculados) geradas com repasse ao cliente.`,
      })

      return { plan: createdPlan, transactions: insertedTxns || allNewTransactions }
    },
    // Dependência OBRIGATÓRIA: sem ela o callback captura o state do 1º render
    // (currentUser padrão role:'User') e nega o próprio administrador.
    [state.currentUser],
  )

  const markRepasseAsDone = useCallback(async (transactionId: string) => {
    const today = new Date().toISOString().split('T')[0]
    const { data, error } = await supabase
      .from('transactions')
      .update({
        status: 'Pago',
        date: today,
      } as any)
      .eq('id', transactionId)
      .select()
      .single()

    if (error) {
      toast({
        title: 'Erro ao marcar repasse como efetuado',
        description: error.message,
        variant: 'destructive',
      })
      return
    }

    setState((prev) => ({
      ...prev,
      transactions: prev.transactions.map((t) =>
        t.id === transactionId ? { ...t, status: 'Pago', date: today } : t,
      ),
    }))

    toast({
      title: 'Repasse registrado com sucesso!',
      description: 'O valor foi registrado como despesa paga no caixa do escritório.',
    })
  }, [])

  const deletePaymentPlan = useCallback(
    async (id: string) => {
      const currentRole = (state.currentUser?.role || '').toLowerCase()
      const currentEmail = (state.currentUser?.email || '').toLowerCase()
      const isDouglas =
        currentEmail === 'advdouglaspsantos@gmail.com' ||
        currentEmail === 'dowspaulo@gmail.com' ||
        state.currentUser?.id === '6501af65-cd6c-43c3-958a-3091ce93ba78'
      const isAdmin = isDouglas || currentRole === 'admin' || currentRole === 'adm'
      if (!isAdmin) {
        toast({
          title: 'Acesso negado',
          description: 'Apenas administradores podem excluir parcelamentos.',
          variant: 'destructive',
        })
        return
      }

      // Ao deletar o plano, o banco com ON DELETE CASCADE remove as transactions associadas
      const { error } = await (supabase as any).from('payment_plans').delete().eq('id', id)
      if (error) {
        toast({
          title: 'Erro ao excluir parcelamento',
          description: error.message,
          variant: 'destructive',
        })
        return
      }

      setState((prev) => ({
        ...prev,
        paymentPlans: (prev.paymentPlans || []).filter((p) => p.id !== id),
        transactions: prev.transactions.filter((t) => t.plan_id !== id),
      }))

      toast({ title: 'Parcelamento e lançamentos vinculados excluídos.' })
      // Dependência OBRIGATÓRIA: sem ela o callback captura o state do 1º render
      // (currentUser padrão role:'User') e nega o próprio administrador.
    },
    [state.currentUser],
  )

  const addClientFee = useCallback(
    async (fee: {
      amount: number
      description: string
      date: string
      clientId: string
      caseIds: string[]
      bankAccount?: string
      status?: string
      installments?: number
      paymentMethod?: string
      feeType?: string
      percentage?: number
    }) => {
      const isNonFinancial = isNonFinancialFeeType(fee.feeType || '')
      const isSuccessFee = isSuccessFeeType(fee.feeType || '')

      if (isNonFinancial) {
        if (fee.caseIds.length > 0) {
          await supabase
            .from('cases')
            .update({
              feeType: fee.feeType,
              feeValue: fee.amount,
            })
            .in('id', fee.caseIds)

          setState((prev) => ({
            ...prev,
            cases: prev.cases.map((c) =>
              fee.caseIds.includes(c.id)
                ? ({ ...c, feeType: fee.feeType!, feeValue: fee.amount } as any)
                : c,
            ),
          }))
        }
        toast({ title: 'Honorário não financeiro registrado.' })
        return
      }

      const inst = fee.installments || 1
      const payMethod = fee.paymentMethod || 'PIX'
      const installmentValue = fee.amount / inst
      const recurringId = inst > 1 ? crypto.randomUUID() : null

      const transactionsToInsert: any[] = []
      for (let i = 0; i < inst; i++) {
        let dateStr: string | null = null
        if (fee.date && fee.date.trim() !== '') {
          dateStr = calculateInstallmentDate(fee.date, i)
        }

        transactionsToInsert.push({
          description: inst > 1 ? `${fee.description} (${i + 1}/${inst})` : fee.description,
          amount: installmentValue,
          type: 'income',
          category: fee.feeType || 'Honorários Contratuais',
          status: fee.status === 'Realizado' ? 'Pago' : fee.status || 'Previsto',
          date: dateStr,
          clientId: fee.clientId,
          sendToFinance: true,
          bankAccount: fee.bankAccount || 'ASAAS',
          payment_method: payMethod,
          ...(fee.percentage != null ? { percentage: fee.percentage } : {}),
          ...(fee.caseIds.length === 1 ? { processId: fee.caseIds[0] } : {}),
          ...(recurringId ? { recurring_id: recurringId } : {}),
        })
      }

      const { data: txnData, error: txnError } = await supabase
        .from('transactions')
        .insert(transactionsToInsert)
        .select()

      if (txnError) {
        toast({ title: 'Erro', description: txnError.message, variant: 'destructive' })
        return
      }

      setState((prev) => ({
        ...prev,
        transactions: ([...txnData, ...prev.transactions] as any[]).sort(
          (a, b) => new Date(b.date || 0).getTime() - new Date(a.date || 0).getTime(),
        ),
      }))

      if (fee.caseIds.length > 0 && txnData) {
        const links = txnData.flatMap((txn: any) =>
          fee.caseIds.map((caseId) => ({
            transaction_id: txn.id,
            case_id: caseId,
          })),
        )

        const { data: linkData, error: linkError } = await supabase
          .from('transaction_cases')
          .insert(links)
          .select()

        if (linkData && !linkError) {
          setState((prev) => ({
            ...prev,
            transactionCases: [...(prev.transactionCases || []), ...linkData],
          }))
        }
      }

      toast({
        title:
          inst > 1 ? `${inst} parcelas de honorários criadas!` : 'Honorário criado com sucesso!',
      })
    },
    [],
  )

  const updateUser = useCallback(async (id: string, changes: Partial<User>) => {
    setState((prev) => ({
      ...prev,
      users: prev.users.map((u) => (u.id === id ? { ...u, ...changes } : u)),
      currentUser:
        prev.currentUser.id === id ? { ...prev.currentUser, ...changes } : prev.currentUser,
    }))
    await supabase
      .from('profiles')
      .update(changes as any)
      .eq('id', id)
  }, [])

  const addUser = useCallback((newUser: any) => {
    setState((prev) => ({ ...prev, users: [...prev.users, newUser] }))
  }, [])

  const renameType = useCallback(
    async (table: string, column: string, oldVal: string, newVal: string) => {
      setState((prev) => {
        const arr = prev[table as keyof LegalState] as any[]
        return {
          ...prev,
          [table]: arr.map((item) =>
            item[column] === oldVal ? { ...item, [column]: newVal } : item,
          ),
        }
      })
      await supabase
        .from(table as any)
        .update({ [column]: newVal })
        .eq(column, oldVal)
    },
    [],
  )

  const setAppointmentTypes = useCallback(
    async (types: string[]) => {
      const cleanTypes = types.map((t) => t.trim()).filter(Boolean)
      await updateItem('settings', state.settings.id, { appointmentTypes: cleanTypes })
    },
    [state.settings.id, updateItem],
  )

  return (
    <LegalContext.Provider
      value={{
        state,
        isInitialLoading,
        isReloading,
        reloadAllData,
        updateItem,
        deleteItem,
        addLog,
        addClient,
        generateOnboardingTasks,
        generateCaseOnboardingTasks,
        executeAutomationRules,
        addCase,
        addTask,
        addAppointment,
        addTransaction,
        addSupplier,
        addPetition,
        addClientFee,
        updateUser,
        addUser,
        renameType,
        setAppointmentTypes,
        reloadTransactions: async () => {
          try {
            const allRows: any[] = []
            const pageSize = 1000
            let from = 0
            const maxPages = 50

            for (let page = 0; page < maxPages; page++) {
              const { data, error } = await supabase
                .from('transactions')
                .select('*')
                .range(from, from + pageSize - 1)

              if (error) {
                console.warn('Erro ao recarregar transactions:', error)
                break
              }

              if (data && Array.isArray(data) && data.length > 0) {
                allRows.push(...data)
                if (data.length < pageSize) {
                  break
                }
                from += pageSize
              } else {
                break
              }
            }

            if (allRows.length > 0) {
              setState((prev) => ({
                ...prev,
                transactions: (allRows as any[]).sort(
                  (a: any, b: any) =>
                    new Date(b.date || 0).getTime() - new Date(a.date || 0).getTime(),
                ),
              }))
            }
          } catch (err) {
            console.warn('Erro ao recarregar transactions:', err)
          }
        },
        reloadAppointments: async () => {
          try {
            const allRows: any[] = []
            const pageSize = 1000
            let from = 0
            const maxPages = 50

            for (let page = 0; page < maxPages; page++) {
              const { data, error } = await supabase
                .from('appointments')
                .select('*')
                .range(from, from + pageSize - 1)

              if (error) {
                console.warn('Erro ao recarregar appointments:', error)
                break
              }

              if (data && Array.isArray(data) && data.length > 0) {
                allRows.push(...data)
                if (data.length < pageSize) {
                  break
                }
                from += pageSize
              } else {
                break
              }
            }

            if (allRows.length > 0) {
              setState((prev) => ({
                ...prev,
                appointments: (allRows as any[]).sort(
                  (a: any, b: any) =>
                    new Date(a.date || 0).getTime() - new Date(b.date || 0).getTime(),
                ),
              }))
            }
          } catch (err) {
            console.warn('Erro ao recarregar appointments:', err)
          }
        },
        reloadPaymentPlans: async () => {
          try {
            const { data, error } = await (supabase as any)
              .from('payment_plans')
              .select('*')
              .order('created_at', { ascending: false })

            if (error) {
              console.warn('Erro ao recarregar payment_plans:', error)
              return
            }

            if (data) {
              setState((prev) => ({
                ...prev,
                paymentPlans: data as any[],
              }))
            }
          } catch (err) {
            console.warn('Erro ao recarregar payment_plans:', err)
          }
        },
        addPaymentPlan,
        markRepasseAsDone,
        deletePaymentPlan,
      }}
    >
      {children}
    </LegalContext.Provider>
  )
}

export default function useLegalStore() {
  const context = useContext(LegalContext)
  if (!context) throw new Error('useLegalStore must be used within LegalStoreProvider')
  return context
}
