# RUN — Prioridade BAIXA nas tarefas de Onboarding (tasks) no VPS

**Script:** `docs/vps/24-onboarding-baixa-vps.sh`
**Versão:** v1.0.0
**Alvo:** VPS Hostinger `2.25.181.69` (EasyPanel / Supabase Self-Hosted)
**App:** https://sistema.advdouglaspsantos.com.br

---

## O que este script aplica

Douglas pediu: _"todas as tarefas criadas do Onboarding, tanto de processo como
de cliente, devem ser com o status de prioridade BAIXA ao invés de MÉDIA"_.

O app (a partir do commit desta rodada) já cria as tarefas de onboarding com
`priority = 'Baixa'` nos dois geradores de `src/stores/useLegalStore.tsx`
(`generateOnboardingTasks` — cliente — e `generateCaseOnboardingTasks` —
processo). As tarefas de onboarding **já existentes** no banco self-hosted do
VPS continuaram com a prioridade antiga (`'Média'`) — este script alinha o
banco:

```sql
UPDATE public.tasks
   SET priority = 'Baixa'
 WHERE type ILIKE '%onboarding%'
   AND lower(trim(coalesce(status,''))) NOT IN
       ('concluída','concluida','concluído','concluido')
   AND lower(trim(coalesce(priority,''))) <> 'baixa';
```

- **Só tarefas de onboarding** (`type` contém "onboarding", case-insensitive);
- **Só as NÃO concluídas** — `lower(trim(status))` cobre variações de caixa E de
  acento (`'Concluída'`, `'CONCLUIDA'`, `'concluido'`, ...). Concluídas mantêm a
  prioridade que tinham;
- **IDEMPOTENTE** — o guarda `priority <> 'baixa'` (case-insensitive) faz o
  UPDATE casar 0 linhas na 2ª execução (no-op); rodar 2× não falha nem duplica;
- **Nada é apagado** e nenhuma estrutura é criada/removida.

### PostgREST

`NOTIFY pgrst, 'reload schema'` ao final (FORA da transação, mesmo mecanismo dos
scripts 15/18/19) + restart do contêiner PostgREST quando encontrado.

---

## Comando único (copiar e colar no terminal do VPS, como root)

> ⚠️ **NÃO usar `curl | bash`** — scripts interativos falham nesse modo.
> Baixe o arquivo e rode com bash:

```bash
cd /root && curl -fsSL -o 24-onboarding-baixa-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/24-onboarding-baixa-vps.sh" && bash /root/24-onboarding-baixa-vps.sh
```

---

## O que o script faz

| Etapa          | Ação                                                                                                                                                                                                       |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. Eleição     | Varre os contêineres Docker e elege o PostgreSQL de produção pela quantidade real de registros em `public.clients` e `public.cases` (nunca hardcode Doug/dpsjur, banco vazio); exige tabela `public.tasks` |
| 2. Dump        | `pg_dump --data-only --column-inserts` de `tasks` para `/root/dpsjur-onboarding-baixa-backup-<timestamp>.sql` (chmod 600). Falha no dump → aborta **antes** de alterar qualquer coisa                      |
| 3. Contagens   | Pré-checagens (colunas `priority`/`type`/`status`) + contagens **ANTES**: total de tarefas, total de onboarding, alvo (não concluídas) e quantas delas têm prioridade ≠ Baixa                              |
| 4. SQL         | Aplica o UPDATE via `docker cp` + `psql -f` em **transação única** (`BEGIN…COMMIT`, `ON_ERROR_STOP=1`): qualquer falha reverte tudo, sem aplicação parcial                                                 |
| 5. Conferência | Contagens **DEPOIS** + distribuição final por prioridade + verificação com rótulos **CONFERIDO/[OK]/[FALHA]**; qualquer item faltando → **exit 40** dizendo qual item                                      |

### Itens conferidos no final (todos devem dar CONFERIDO/[OK])

1. **0 tarefas** de onboarding não concluídas com priority ≠ 'Baixa' (contagem e
   marcador POST_REMAIN do log do psql);
2. Conjunto-alvo (onboarding não concluídas) igual antes → depois (nenhuma
   tarefa criada/excluída);
3. Total de tarefas de onboarding igual antes → depois;
4. Total de tarefas do banco igual antes → depois (nada apagado/criado);
5. Dump de segurança existe e não está vazio.

---

## Códigos de saída

| Código | Significado                                              |
| ------ | -------------------------------------------------------- |
| 0      | Sucesso — tudo CONFERIDO                                 |
| 10     | Docker não disponível                                    |
| 11     | Nenhum contêiner PostgreSQL detectado                    |
| 12     | Não foi possível eleger o banco de produção              |
| 20     | Falha no dump de segurança (nada foi alterado)           |
| 30     | Falha ao aplicar o SQL (transação revertida por inteiro) |
| 40     | Conferência final falhou (mensagem diz qual item)        |

---

## Como validar depois de rodar

1. Em https://sistema.advdouglaspsantos.com.br, na aba **Tarefas**, pressione
   **Ctrl+F5**;
2. As etapas de onboarding (de cliente e de processo) ainda abertas aparecem com
   prioridade **Baixa**;
3. Ao cadastrar um cliente novo (ou disparar o onboarding em um processo), as
   etapas do checklist nascem com prioridade **Baixa** (comportamento novo do
   app, sem depender do script);
4. Tarefas de onboarding já concluídas mantêm a prioridade que tinham.

## Rollback

O dump de segurança em `/root` contém os **dados** de `tasks` ANTES do UPDATE
(formato `--column-inserts`). Para reverter, restaure as linhas afetadas a
partir dele — o UPDATE só tocou a coluna `priority` em `public.tasks`; nada de
estrutura foi alterado.
