import { useState, useEffect, useRef } from 'react'
import { CaseSystemSelect } from '@/components/CaseSystemSelect'
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from '@/components/ui/dialog'
import { Label } from '@/components/ui/label'
import { Input } from '@/components/ui/input'
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from '@/components/ui/select'
import { Button } from '@/components/ui/button'
import { Toggle } from '@/components/ui/toggle'
import { Textarea } from '@/components/ui/textarea'
import { Checkbox } from '@/components/ui/checkbox'
import { Star } from 'lucide-react'
import { ProtectedRichText } from '@/components/ProtectedRichText'
import useLegalStore from '@/stores/useLegalStore'
import { toast } from '@/hooks/use-toast'
import { getFeeTypeOptions, isSuccessFeeType } from '@/lib/fee-types'

const PREDEFINED_ALERTS = [
  '💣 Liminar contrária',
  '☘️ Liminar em nosso favor',
  '💩 Ônus da prova contrário',
  '🕵️ Ônus da prova em nosso favor',
  '🎤 Sustentação oral',
  '❌ JG indeferida ou não solicitada',
  '✅ JG deferida',
  '⚠️ Revelia',
  '⏰ Perda de prazo',
  '💸 Cobrar astreites',
  '🛑 Litigância de má-fé',
  '🕵️ Segredo de Justiça',
]

export function CaseDialog({
  open,
  onOpenChange,
  data,
  onSave,
  users,
  clients,
  settings,
  lockedClientId,
}: any) {
  const { state } = useLegalStore()
  const isAdmin = ['admin', 'adm'].includes((state.currentUser?.role || '').toLowerCase())
  // Somente usuários ativos; preserva o responsável já salvo mesmo se inativo (registros antigos)
  const sortedUsers = [...users]
    .filter((u: any) => u.is_active !== false || u.id === data?.responsibleId)
    .sort((a: any, b: any) => a.name.localeCompare(b.name))
  const sortedClients = [...clients].sort((a: any, b: any) => a.name.localeCompare(b.name))

  const caseTypesSettings = settings.caseTypes || []
  const sortedTypes = [...caseTypesSettings]
    .map((t: any) => (typeof t === 'string' ? t : t.label))
    .sort((a: string, b: string) => a.localeCompare(b))

  const caseStatusesSettings = settings.caseStatuses || []
  const sortedStatuses = [...caseStatusesSettings].sort((a: any, b: any) => {
    const labelA = typeof a === 'string' ? a : a.label
    const labelB = typeof b === 'string' ? b : b.label
    return labelA.localeCompare(labelB)
  })

  const subprocessTypesSettings = settings.subprocessTypes || [
    'Recurso',
    'Precatória',
    'Incidente',
    'Outros',
  ]

  // Campos de processo que devem ficar sempre em caixa alta
  const UPPERCASE_CASE_FIELDS = ['adverseParty', 'court', 'comarca', 'state']
  const withUppercaseFields = (formData: any) => {
    const next = { ...formData }
    for (const field of UPPERCASE_CASE_FIELDS) {
      if (typeof next[field] === 'string') next[field] = next[field].toUpperCase()
    }
    return next
  }
  const sortedSubprocessTypes = [...subprocessTypesSettings].sort((a: any, b: any) => {
    const labelA = typeof a === 'string' ? a : a.label
    const labelB = typeof b === 'string' ? b : b.label
    return labelA.localeCompare(labelB)
  })

  const getInitial = () => {
    const douglasUser = users.find((u: any) => u.name && u.name.toLowerCase().includes('douglas'))
    const defaultState = {
      number: '',
      clientId: lockedClientId || data?.clientId || '',
      position: '',
      adverseParty: '',
      type: '',
      status: '',
      court: '',
      comarca: '',
      state: '',
      system: '',
      value: 0,
      startDate: new Date().toISOString().split('T')[0],
      responsibleId: douglasUser ? douglasUser.id : '',
      isSpecial: false,
      isProblematic: false,
      isRestricted: false,
      description: '',
      internalNotes: '',
      alerts: '',
      parentId: data?.parentId || null,
      classification: 'DPS',
      noFees: Boolean(data?.noFees ?? (data as any)?.no_fees ?? false),
    }

    if (!data || data.isNew) {
      try {
        const saved = localStorage.getItem('case_draft')
        if (saved) {
          const parsed = JSON.parse(saved)
          return {
            ...defaultState,
            ...parsed,
            clientId: lockedClientId || parsed.clientId || '',
            parentId: data?.parentId || null,
            noFees: Boolean(parsed.noFees ?? data?.noFees ?? (data as any)?.no_fees ?? false),
          }
        }
      } catch (e) {
        // ignore error
      }
    }
    return defaultState
  }

  const [fd, setFd] = useState(() =>
    data && !data.isNew
      ? withUppercaseFields({
          ...data,
          classification: data.classification || 'DPS',
          noFees: Boolean(data.noFees ?? (data as any)?.no_fees ?? false),
        })
      : getInitial(),
  )

  const currentYear = new Date().getFullYear()
  const defaultSuccessDueDate = `${currentYear}-12-31`
  const oldStatusRef = useRef(data?.status)
  useEffect(() => {
    oldStatusRef.current = data?.status
  }, [data])

  const [feeConfig, setFeeConfig] = useState({
    hasFees: false,
    feeType: 'Honorários Contratuais',
    feeValue: '',
    feePercentage: '',
    valueMode: 'fixed' as 'fixed' | 'percent',
    feeInstallments: '1',
    feeFirstDueDate: new Date().toISOString().split('T')[0],
    bankAccount: 'ASAAS',
  })

  const isSubprocess = !!fd.parentId
  const selectedAlerts = fd.alerts ? fd.alerts.split(',').filter(Boolean) : []

  useEffect(() => {
    if (open) {
      setFd(
        data && !data.isNew
          ? withUppercaseFields({
              ...data,
              classification: data.classification || 'DPS',
              noFees: Boolean(data.noFees ?? (data as any)?.no_fees ?? false),
            })
          : getInitial(),
      )
    }
  }, [data, open, lockedClientId])

  useEffect(() => {
    if (open && (!data || data.isNew)) {
      localStorage.setItem('case_draft', JSON.stringify(fd))
    }
  }, [fd, open, data])

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault()

    if (!fd.number || !fd.clientId || !fd.type || !fd.status || !fd.responsibleId || !fd.system) {
      toast({
        title: 'Campos Obrigatórios',
        description:
          'Número, Cliente, Tipo, Status, Sistema e Responsável são de preenchimento obrigatório.',
        variant: 'destructive',
      })
      return
    }

    const isDupNumber = state.cases.some((c) => c.number === fd.number && c.id !== data?.id)
    if (isDupNumber) {
      toast({
        title: 'Erro',
        description: 'Já existe um processo cadastrado com este número.',
        variant: 'destructive',
      })
      return
    }

    const payload = {
      ...withUppercaseFields(fd),
      noFees: Boolean(fd.noFees),
      classification: fd.classification || 'DPS',
      feeConfig: feeConfig.hasFees ? feeConfig : undefined,
      _previousStatus: oldStatusRef.current,
    }
    const { isNew, ...finalPayload } = payload
    onSave(finalPayload)
    if (!data || data.isNew) {
      localStorage.removeItem('case_draft')
    }
    onOpenChange(false)
  }

  const toggleAlert = (alert: string, checked: boolean) => {
    const newAlerts = checked
      ? [...selectedAlerts, alert]
      : selectedAlerts.filter((a: string) => a !== alert)
    setFd({ ...fd, alerts: newAlerts.join(',') })
  }

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent
        className="max-w-3xl max-h-[90vh] overflow-y-auto"
        onInteractOutside={(e) => e.preventDefault()}
      >
        <form onSubmit={handleSubmit} className="grid gap-4">
          <DialogHeader>
            <DialogTitle>
              {data && !data.isNew ? 'Editar' : 'Cadastrar'}{' '}
              {isSubprocess ? 'Subprocesso' : 'Processo'}
            </DialogTitle>
          </DialogHeader>
          <div className="grid grid-cols-2 md:grid-cols-3 gap-4">
            <div className="col-span-2 flex gap-4 items-end pb-1">
              <div className="flex-1 space-y-2">
                <Label>Nº do {isSubprocess ? 'Subprocesso' : 'Processo'} (CNJ) *</Label>
                <Input
                  required
                  value={fd.number}
                  onChange={(e) => setFd({ ...fd, number: e.target.value })}
                />
              </div>
              <div className="flex gap-2">
                <Toggle
                  pressed={fd.isSpecial}
                  onPressedChange={(v) => setFd({ ...fd, isSpecial: v })}
                  variant="outline"
                  className={fd.isSpecial ? 'bg-yellow-50 border-yellow-200' : ''}
                  title="Especial"
                >
                  <Star
                    className={`h-4 w-4 ${fd.isSpecial ? 'fill-yellow-400 text-yellow-400' : 'text-slate-400'}`}
                  />
                </Toggle>
                <Toggle
                  pressed={fd.isProblematic}
                  onPressedChange={(v) => setFd({ ...fd, isProblematic: v })}
                  variant="outline"
                  className={fd.isProblematic ? 'bg-orange-50 border-orange-200' : ''}
                  title="Problemático"
                >
                  <span
                    className={`text-xl ${fd.isProblematic ? 'opacity-100' : 'opacity-40 grayscale'}`}
                  >
                    💩
                  </span>
                </Toggle>
                <Toggle
                  pressed={fd.isRestricted || false}
                  onPressedChange={(v) => setFd({ ...fd, isRestricted: v })}
                  variant="outline"
                  className={fd.isRestricted ? 'bg-red-50 border-red-200' : ''}
                  title="🔒 Visibilidade Interna Restrita"
                >
                  <span className={`text-base ${fd.isRestricted ? 'opacity-100' : 'opacity-40'}`}>
                    🔒
                  </span>
                </Toggle>
              </div>
            </div>

            <div className="col-span-full border border-slate-200 rounded-lg p-3 bg-slate-50 flex items-center justify-between">
              <div className="space-y-0.5">
                <Label
                  htmlFor="noFees"
                  className="font-semibold text-sm cursor-pointer flex items-center gap-2"
                >
                  <span>🚫</span> Não gera honorários
                </Label>
                <p className="text-xs text-muted-foreground">
                  Quando marcado, este {isSubprocess ? 'subprocesso' : 'processo'} não gera
                  lançamentos de honorários no financeiro.
                </p>
              </div>
              <Checkbox
                id="noFees"
                checked={!!fd.noFees}
                onCheckedChange={(v) => {
                  const checked = !!v
                  setFd({ ...fd, noFees: checked })
                  if (checked) {
                    setFeeConfig((prev) => ({ ...prev, hasFees: false }))
                  }
                }}
              />
            </div>

            <div className="space-y-2">
              <Label>Cliente *</Label>
              <Select
                value={fd.clientId}
                onValueChange={(v) => setFd({ ...fd, clientId: v })}
                disabled={!!lockedClientId}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Selecione o Cliente" />
                </SelectTrigger>
                <SelectContent>
                  {sortedClients.map((c: any) => (
                    <SelectItem key={c.id} value={c.id}>
                      {c.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>

            <div className="space-y-2">
              <Label>Tipo *</Label>
              <Select value={fd.type} onValueChange={(v) => setFd({ ...fd, type: v })}>
                <SelectTrigger>
                  <SelectValue placeholder="Selecione o Tipo" />
                </SelectTrigger>
                <SelectContent>
                  {isSubprocess ? (
                    <>
                      {sortedSubprocessTypes.map((t: any) => {
                        const label = typeof t === 'string' ? t : t.label
                        return (
                          <SelectItem key={label} value={label}>
                            {label}
                          </SelectItem>
                        )
                      })}
                      {fd.type &&
                        !sortedSubprocessTypes.some(
                          (t: any) => (typeof t === 'string' ? t : t.label) === fd.type,
                        ) && (
                          <SelectItem key={fd.type} value={fd.type}>
                            {fd.type}
                          </SelectItem>
                        )}
                    </>
                  ) : (
                    <>
                      {sortedTypes.map((label: string) => (
                        <SelectItem key={label} value={label}>
                          {label}
                        </SelectItem>
                      ))}
                      {fd.type && !sortedTypes.some((label: string) => label === fd.type) && (
                        <SelectItem key={fd.type} value={fd.type}>
                          {fd.type}
                        </SelectItem>
                      )}
                    </>
                  )}
                </SelectContent>
              </Select>
            </div>

            <div className="space-y-2">
              <Label>Status *</Label>
              <Select value={fd.status} onValueChange={(v) => setFd({ ...fd, status: v })}>
                <SelectTrigger>
                  <SelectValue placeholder="Selecione o Status" />
                </SelectTrigger>
                <SelectContent>
                  {sortedStatuses.map((t: any) => {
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

            <div className="space-y-2">
              <Label className="text-primary font-bold">Classificação *</Label>
              <Select
                value={fd.classification || 'DPS'}
                onValueChange={(v) => setFd({ ...fd, classification: v })}
              >
                <SelectTrigger className="border-primary/50">
                  <SelectValue placeholder="Selecione a Classificação" />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="SB">SB</SelectItem>
                  <SelectItem value="DPS">DPS</SelectItem>
                </SelectContent>
              </Select>
            </div>

            <div className="space-y-2">
              <Label>Responsável *</Label>
              <Select
                value={fd.responsibleId}
                onValueChange={(v) => setFd({ ...fd, responsibleId: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder="Selecione o Responsável" />
                </SelectTrigger>
                <SelectContent>
                  {sortedUsers.map((u: any) => (
                    <SelectItem key={u.id} value={u.id}>
                      {u.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>

            {!isSubprocess && (
              <div className="space-y-2">
                <Label>Posição do Cliente</Label>
                <Select
                  value={fd.position || ''}
                  onValueChange={(v) => setFd({ ...fd, position: v })}
                >
                  <SelectTrigger>
                    <SelectValue placeholder="Selecione a Posição" />
                  </SelectTrigger>
                  <SelectContent>
                    {(settings.clientPositions || []).map((pos: any) => {
                      const label = typeof pos === 'string' ? pos : pos.label
                      return (
                        <SelectItem key={label} value={label}>
                          {label}
                        </SelectItem>
                      )
                    })}
                    {fd.position &&
                      !(settings.clientPositions || []).some(
                        (p: any) => (typeof p === 'string' ? p : p.label) === fd.position,
                      ) && (
                        <SelectItem key={fd.position} value={fd.position}>
                          {fd.position}
                        </SelectItem>
                      )}
                  </SelectContent>
                </Select>
              </div>
            )}

            <div className="space-y-2">
              <Label>Parte Adversa</Label>
              <Input
                value={fd.adverseParty}
                onChange={(e) => setFd({ ...fd, adverseParty: e.target.value.toUpperCase() })}
              />
            </div>

            <div className="space-y-2">
              <Label>Vara / Juízo</Label>
              <Input
                value={fd.court}
                onChange={(e) => setFd({ ...fd, court: e.target.value.toUpperCase() })}
              />
            </div>

            <div className="space-y-2">
              <Label>Comarca / UF</Label>
              <div className="flex gap-2">
                <Input
                  value={fd.comarca || ''}
                  onChange={(e) => setFd({ ...fd, comarca: e.target.value.toUpperCase() })}
                />
                <Input
                  className="w-16"
                  value={fd.state || ''}
                  onChange={(e) => setFd({ ...fd, state: e.target.value.toUpperCase() })}
                />
              </div>
            </div>

            <div className="space-y-2">
              <Label>Sistema *</Label>
              <CaseSystemSelect
                value={fd.system || ''}
                onChange={(v: string) => setFd({ ...fd, system: v })}
              />
            </div>

            {!isSubprocess && (
              <>
                <div className="space-y-2">
                  <Label>Valor da Causa</Label>
                  <Input
                    type="number"
                    value={fd.value}
                    onChange={(e) => setFd({ ...fd, value: Number(e.target.value) })}
                  />
                </div>
                <div className="space-y-2">
                  <Label>Data Início</Label>
                  <Input
                    type="date"
                    value={fd.startDate}
                    onChange={(e) => setFd({ ...fd, startDate: e.target.value })}
                  />
                </div>

                <div className="col-span-full space-y-2">
                  <Label>Alertas do Processo</Label>
                  <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-3 border p-4 rounded-lg bg-slate-50">
                    {PREDEFINED_ALERTS.map((alert) => (
                      <label
                        key={alert}
                        className="flex items-center gap-2 text-sm cursor-pointer border p-2 rounded bg-white hover:border-primary transition-colors"
                      >
                        <Checkbox
                          checked={selectedAlerts.includes(alert)}
                          onCheckedChange={(checked) => toggleAlert(alert, checked as boolean)}
                        />
                        <span className="leading-none">{alert}</span>
                      </label>
                    ))}
                  </div>
                </div>
              </>
            )}

            {(!data || data.isNew) && !fd.noFees && (
              <div className="col-span-full border border-blue-200 rounded-lg p-5 bg-blue-50/50 space-y-4 mt-2">
                <div className="flex items-center justify-between">
                  <Label className="text-base font-bold text-blue-800 flex items-center gap-2">
                    Configuração de Honorários
                  </Label>
                  <div className="flex items-center space-x-2">
                    <Checkbox
                      id="hasFees"
                      checked={feeConfig.hasFees}
                      onCheckedChange={(v) => setFeeConfig({ ...feeConfig, hasFees: !!v })}
                    />
                    <Label htmlFor="hasFees" className="cursor-pointer font-medium text-blue-900">
                      Gerar Lançamentos Financeiros Agora
                    </Label>
                  </div>
                </div>

                {feeConfig.hasFees && (
                  <div className="grid grid-cols-1 md:grid-cols-5 gap-4 pt-3 border-t border-blue-100">
                    <div className="space-y-1.5">
                      <Label className="text-blue-900">Tipo</Label>
                      <Select
                        value={feeConfig.feeType}
                        onValueChange={(v) => {
                          const isSucc = isSuccessFeeType(v)
                          setFeeConfig({
                            ...feeConfig,
                            feeType: v,
                            feeFirstDueDate: isSucc
                              ? defaultSuccessDueDate
                              : feeConfig.feeFirstDueDate,
                            valueMode: isSucc ? feeConfig.valueMode : 'fixed',
                          })
                        }}
                      >
                        <SelectTrigger className="bg-white">
                          <SelectValue />
                        </SelectTrigger>
                        <SelectContent>
                          {getFeeTypeOptions(settings.transactionCategories as string[], false).map(
                            (t) => (
                              <SelectItem key={t} value={t}>
                                {t}
                              </SelectItem>
                            ),
                          )}
                        </SelectContent>
                      </Select>
                    </div>

                    {isSuccessFeeType(feeConfig.feeType) ? (
                      <div className="space-y-1.5">
                        <Label className="text-blue-900">Cobrança</Label>
                        <div className="flex gap-1">
                          <Button
                            type="button"
                            size="sm"
                            variant={feeConfig.valueMode === 'fixed' ? 'default' : 'outline'}
                            className="h-9 text-xs px-2"
                            onClick={() => setFeeConfig({ ...feeConfig, valueMode: 'fixed' })}
                          >
                            R$
                          </Button>
                          <Button
                            type="button"
                            size="sm"
                            variant={feeConfig.valueMode === 'percent' ? 'default' : 'outline'}
                            className="h-9 text-xs px-2"
                            onClick={() => setFeeConfig({ ...feeConfig, valueMode: 'percent' })}
                          >
                            %
                          </Button>
                        </div>
                      </div>
                    ) : null}

                    {isSuccessFeeType(feeConfig.feeType) && feeConfig.valueMode === 'percent' ? (
                      <div className="space-y-1.5">
                        <Label className="text-blue-900">Percentual (%)</Label>
                        <Input
                          type="number"
                          step="0.01"
                          min="0"
                          max="100"
                          placeholder="Ex: 30"
                          className="bg-white"
                          value={feeConfig.feePercentage}
                          onChange={(e) =>
                            setFeeConfig({ ...feeConfig, feePercentage: e.target.value })
                          }
                        />
                      </div>
                    ) : (
                      <div className="space-y-1.5">
                        <Label className="text-blue-900">Valor Total (R$)</Label>
                        <Input
                          type="number"
                          step="0.01"
                          className="bg-white"
                          value={feeConfig.feeValue}
                          onChange={(e) => setFeeConfig({ ...feeConfig, feeValue: e.target.value })}
                        />
                      </div>
                    )}

                    <div className="space-y-1.5">
                      <Label className="text-blue-900">Parcelas</Label>
                      <Input
                        type="number"
                        min="1"
                        disabled={
                          isSuccessFeeType(feeConfig.feeType) && feeConfig.valueMode === 'percent'
                        }
                        className="bg-white"
                        value={feeConfig.feeInstallments}
                        onChange={(e) =>
                          setFeeConfig({ ...feeConfig, feeInstallments: e.target.value })
                        }
                      />
                    </div>
                    <div className="space-y-1.5">
                      <Label className="text-blue-900">
                        1º Vencimento {isSuccessFeeType(feeConfig.feeType) ? '(Padrão 31/12)' : ''}
                      </Label>
                      <Input
                        type="date"
                        className="bg-white"
                        required
                        value={feeConfig.feeFirstDueDate}
                        onChange={(e) =>
                          setFeeConfig({ ...feeConfig, feeFirstDueDate: e.target.value })
                        }
                      />
                    </div>
                    <div className="space-y-1.5">
                      <Label className="text-blue-900">Conta / Banco</Label>
                      <Select
                        value={feeConfig.bankAccount}
                        onValueChange={(v) => setFeeConfig({ ...feeConfig, bankAccount: v })}
                      >
                        <SelectTrigger className="bg-white">
                          <SelectValue />
                        </SelectTrigger>
                        <SelectContent>
                          {(settings.bankAccounts || ['ASAAS', 'SICOOB', 'CAIXA', 'PESSOAL']).map(
                            (b: string) => (
                              <SelectItem key={b} value={b}>
                                {b}
                              </SelectItem>
                            ),
                          )}
                        </SelectContent>
                      </Select>
                    </div>
                  </div>
                )}
              </div>
            )}

            <div className="col-span-full md:col-span-2 space-y-2">
              <Label>Descrição</Label>
              <ProtectedRichText
                initialValue={data && !data.isNew ? data.description || '' : ''}
                isAdmin={isAdmin}
                onChange={(v) => setFd({ ...fd, description: v })}
                placeholderNew="Adicionar novo texto à descrição..."
                className="min-h-[100px]"
              />
            </div>
            <div className="col-span-full md:col-span-1 space-y-2">
              <Label>Notas Internas</Label>
              <ProtectedRichText
                initialValue={data && !data.isNew ? data.internalNotes || '' : ''}
                isAdmin={isAdmin}
                onChange={(v) => setFd({ ...fd, internalNotes: v })}
                placeholderNew="Adicionar novo texto às notas internas..."
                className="min-h-[100px]"
              />
            </div>
          </div>
          <DialogFooter>
            <Button type="submit">Salvar</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  )
}
