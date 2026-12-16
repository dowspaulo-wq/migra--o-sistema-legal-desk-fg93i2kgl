import useLegalStore from '@/stores/useLegalStore'
import { hasUserPermission, type UserPermissions } from '@/lib/user-permissions'

export interface FinancePermissions {
  isAdmin: boolean
  isColaborador: boolean
  isDono: boolean
  canManageAsaas: boolean
  canEditFinance: boolean
  canDeleteFinance: boolean
  canCreateFinance: boolean
  canManagePaymentPlans: boolean
}

const DOUGLAS_EMAILS = ['advdouglaspsantos@gmail.com', 'dowspaulo@gmail.com']
const DOUGLAS_ID = '6501af65-cd6c-43c3-958a-3091ce93ba78'

export function isDouglas(user?: { email?: string | null; id?: string | null } | null): boolean {
  const email = (user?.email || '').toLowerCase()
  return DOUGLAS_EMAILS.includes(email) || user?.id === DOUGLAS_ID
}

export function useFinancePermissions(): FinancePermissions {
  // Lê o state inteiro: pegar só currentUser aqui congelaria o valor do
  // 1º render (bug conhecido de useCallback com deps [] no store).
  const { state } = useLegalStore()
  const currentUser = state.currentUser
  const role = (currentUser?.role || '').toLowerCase()
  const email = (currentUser?.email || '').toLowerCase()
  const id = currentUser?.id

  const isDono = isDouglas(currentUser)
  const isAdmin = isDono || role === 'admin' || role === 'adm' || role === 'master'
  const isColaborador = !isAdmin

  // Permissões granulares (profiles.permissions). Ausente = usa o comportamento antigo.
  const perms = (currentUser?.permissions || null) as UserPermissions | null

  return {
    isAdmin,
    isColaborador,
    isDono,
    // Excluir lançamentos: só quem tem a permissão explícita (dono por padrão).
    canDeleteFinance: isDono || hasUserPermission(perms, 'delete_records'),
    // Gestão de Asaas/integrações: dono, admin OU permissão explícita.
    canManageAsaas:
      isDono || hasUserPermission(perms, 'manage_integrations') || (isAdmin && !perms),
    canEditFinance: isDono || hasUserPermission(perms, 'finance_access') || (isAdmin && !perms),
    canCreateFinance: true,
    canManagePaymentPlans:
      isDono || hasUserPermission(perms, 'manage_integrations') || (isAdmin && !perms),
  }
}
