// Matriz de permissões por usuário (Usuários & Permissões).
// Permissões são salvas DIRETO no banco (profiles.permissions) e depois
// refletidas no store — assim valem imediatamente e sobrevivem ao reload.
import { useState } from 'react'
import { Shield } from 'lucide-react'
import { Switch } from '@/components/ui/switch'
import { Badge } from '@/components/ui/badge'
import { supabase } from '@/lib/supabase/client'
import { toast } from '@/hooks/use-toast'
import useLegalStore from '@/stores/useLegalStore'
import { isMaster } from '@/lib/permissions'
import {
  USER_PERMISSION_KEYS,
  USER_PERMISSION_LABELS,
  type UserPermissionKey,
  type UserPermissions,
} from '@/lib/user-permissions'

interface Props {
  user: {
    id: string
    name: string
    role: string
    permissions?: UserPermissions | null
  }
}

export function UserPermissionsMatrix({ user }: Props) {
  const { state, updateUser } = useLegalStore()
  const [saving, setSaving] = useState(false)

  const me = state.currentUser
  // Só o dono altera. O store achata o role do dono para 'Admin'
  // (buildCurrentUser), então reconhecê-lo também pelo e-mail/id.
  // Outros veem a matriz em modo leitura.
  const canToggle = (me?.role === 'Master' || isDouglas(me as any)) && me?.id !== user.id

  const current: UserPermissions = user.permissions || {}

  const handleToggle = async (key: UserPermissionKey, value: boolean) => {
    if (!canToggle || saving) return
    setSaving(true)
    const next: UserPermissions = { ...current, [key]: value }
    try {
      const { error } = await supabase
        .from('profiles')
        .update({ permissions: next })
        .eq('id', user.id)
      if (error) throw new Error(error.message)
      updateUser(user.id, { permissions: next })
      toast({
        title: 'Permissão atualizada',
        description: `${user.name}: ${USER_PERMISSION_LABELS[key]} ${value ? 'ativada' : 'desativada'}.`,
      })
    } catch (err: any) {
      toast({
        title: 'Erro ao salvar permissão',
        description: err.message || 'Não foi possível salvar a permissão.',
        variant: 'destructive',
      })
    } finally {
      setSaving(false)
    }
  }

  return (
    <div className="rounded-md border bg-slate-50/50 p-3 space-y-2">
      <div className="flex items-center gap-2 text-xs font-medium text-slate-600">
        <Shield className="h-3.5 w-3.5" />
        Permissões de {user.name.split(' ')[0]}
        {!canToggle && (
          <Badge variant="outline" className="text-[10px] font-normal">
            {me?.id === user.id ? 'seu usuário' : 'somente o dono altera'}
          </Badge>
        )}
      </div>
      <div className="grid gap-1.5">
        {USER_PERMISSION_KEYS.map((key) => (
          <div
            key={key}
            className="flex items-center justify-between gap-3 rounded border bg-white px-2.5 py-1.5"
          >
            <span className="text-xs text-slate-700">{USER_PERMISSION_LABELS[key]}</span>
            <Switch
              checked={current[key] === true}
              onCheckedChange={(v) => handleToggle(key, v)}
              disabled={!canToggle || saving}
              aria-label={`${USER_PERMISSION_LABELS[key]} — ${user.name}`}
            />
          </div>
        ))}
      </div>
    </div>
  )
}
