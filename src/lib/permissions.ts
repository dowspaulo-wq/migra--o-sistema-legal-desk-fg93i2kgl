// Regras de permissão por papel (role) do DPSjur.
// Papéis: 'Master' (só Douglas), 'Admin' e 'User' (Colaborador).
// Uso: canEditPrazoLimite(user), canEditTaskEntry(user), canEditSettings(user).

export type Role = 'Master' | 'Admin' | 'User'

const MASTER_EMAILS = ['advdouglaspsantos@gmail.com', 'dowspaulo@gmail.com']
const DOUGLAS_ID = '6501af65-cd6c-43c3-958a-3091ce93ba78'

export type RoleUserLike =
  | {
      role?: string | null
      email?: string | null
      id?: string | null
    }
  | null
  | undefined

/** Normaliza o papel para comparação (case-insensitive, sem espaços). */
export function normalizeRole(role?: string | null): string {
  return (role || '').trim().toLowerCase()
}

/** Douglas (por e-mail ou id) é Master independentemente do papel gravado. */
export function isMaster(user: RoleUserLike): boolean {
  if (!user) return false
  const email = (user.email || '').trim().toLowerCase()
  if (MASTER_EMAILS.includes(email)) return true
  if (user.id && user.id === DOUGLAS_ID) return true
  return normalizeRole(user.role) === 'master'
}

/** Admin ou Master (Admin mantém o poder que já tinha sobre tarefas/prazos). */
export function isAdminOrMaster(user: RoleUserLike): boolean {
  if (isMaster(user)) return true
  const role = normalizeRole(user?.role)
  return role === 'admin' || role === 'adm'
}

/** Prazo limite da tarefa: editável somente por Admin/Master; Colaborador só vê. */
export function canEditPrazoLimite(user: RoleUserLike): boolean {
  return isAdminOrMaster(user)
}

/**
 * Lançamentos da descrição da tarefa: qualquer usuário INSERE;
 * editar/excluir lançamento antigo é só Admin/Master.
 */
export function canEditTaskEntry(user: RoleUserLike): boolean {
  return isAdminOrMaster(user)
}

/** Configurações (Settings): LEITURA como já era; editar/salvar é só Master. */
export function canEditSettings(user: RoleUserLike): boolean {
  return isMaster(user)
}

/** Rótulo de exibição do papel. */
export function getRoleLabel(role?: string | null): string {
  const r = normalizeRole(role)
  if (r === 'master') return 'Master'
  if (r === 'admin' || r === 'adm') return 'Admin'
  return 'Colaborador'
}
