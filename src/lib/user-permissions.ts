// Permissões granulares por usuário (toggles em Usuários & Permissões).
// Fonte: coluna profiles.permissions (jsonb). Ausente = negado.

export const USER_PERMISSION_KEYS = [
  'delete_records',
  'manage_users',
  'manage_integrations',
  'finance_access',
  'edit_others_records',
  'complete_others_tasks',
] as const

export type UserPermissionKey = (typeof USER_PERMISSION_KEYS)[number]

export type UserPermissions = Partial<Record<UserPermissionKey, boolean>>

export const USER_PERMISSION_LABELS: Record<UserPermissionKey, string> = {
  delete_records: 'Excluir registros',
  manage_users: 'Gerenciar usuários e permissões',
  manage_integrations: 'Gerenciar integrações e configurações',
  finance_access: 'Acesso ao Financeiro',
  edit_others_records: 'Editar registros de outros usuários',
  complete_others_tasks: 'Concluir tarefas de outros colaboradores',
}

// Verifica uma permissão. Função pura: quem chama deve passar o permissions atual
// (em hooks com deps [] use o valor do estado atual, não o do primeiro render).
export function hasUserPermission(
  permissions: UserPermissions | null | undefined,
  key: UserPermissionKey,
): boolean {
  return permissions?.[key] === true
}

// Regra rígida: colaborador só conclui a própria tarefa; outros precisam da permissão.
export function canCompleteTask(
  permissions: UserPermissions | null | undefined,
  currentUserId: string,
  taskOwnerId: string | null | undefined,
): boolean {
  if (!taskOwnerId || taskOwnerId === currentUserId) return true
  return hasUserPermission(permissions, 'complete_others_tasks')
}
