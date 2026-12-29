# RUN — Unificação de Categorias de Despesa (Tributos / Repasse ao cliente) no VPS

**Script:** `docs/vps/19-unifica-categorias-vps.sh`
**Versão:** v1.0.0
**Alvo:** VPS Hostinger `2.25.181.69` (EasyPanel / Supabase Self-Hosted)
**App:** https://sistema.advdouglaspsantos.com.br

---

## O que este script aplica

O app unificou as categorias de despesa no Supabase da nuvem
(`dagtlwojkqyivnjgveda`) — **commit 0.0.750**, migration
`supabase/migrations/20261223030000_unify_expense_categories_tributos_repasse.sql` —
mas o banco self-hosted do VPS **nunca recebeu migrations de banco** (o deploy do
EasyPanel atualiza só o **app**). O script replica a migration no banco self-hosted:

### 1. `public.transactions` — reclassificação de categoria (nenhum lançamento apagado)

- Qualquer categoria de despesa contendo **"imposto"** (`LIKE %imposto%`,
  case-insensitive) passa a **"Tributos"**;
- Qualquer categoria contendo **"repasse"** passa a **"Repasse ao cliente"**
  (grafia canônica, minúscula em "ao cliente");
- Quando a categoria contém os dois (ex.: "Repasse de Impostos"), prevalece o
  repasse — mesma precedência da migration da nuvem.

### 2. `public.settings` — canonicalização do array `"transactionCategories"`

- **"Repasse ao Cliente"** (maiúscula) e **"Repasse ao cliente"** viram um único
  **"Repasse ao cliente"**;
- Variantes de **"Impostos e Tributos" / "Impostos"** são substituídas por
  **"Tributos"** — que passa a existir **exatamente 1×** no array (idem repasse).

### 3. PostgREST

`NOTIFY pgrst, 'reload schema'` ao final (mesmo mecanismo dos scripts 15/18) +
restart do contêiner PostgREST quando encontrado.

**Nada é apagado** — só reclassificação/canonicalização. As contagens **ANTES** e
**DEPOIS** são exibidas pelo script para conferência.

---

## Comando único (copiar e colar no terminal do VPS, como root)

> ⚠️ **NÃO usar `curl | bash`** — scripts interativos falham nesse modo.
> Baixe o arquivo e rode com bash:

```bash
cd /root && curl -fsSL -o 19-unifica-categorias-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/19-unifica-categorias-vps.sh" && bash /root/19-unifica-categorias-vps.sh
```

---

## O que o script faz

| Etapa          | Ação                                                                                                                                                                                                                                              |
| -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. Eleição     | Varre os contêineres Docker e elege o PostgreSQL de produção pela quantidade real de registros em `public.clients` e `public.cases` (nunca hardcode Doug/dpsjur, banco vazio); exige `transactions.category` e `settings."transactionCategories"` |
| 2. Dump        | `pg_dump --data-only --column-inserts` de `transactions` e `settings` para `/root/dpsjur-unifica-categorias-backup-<timestamp>.sql` (chmod 600). Falha no dump → aborta **antes** de alterar qualquer coisa                                       |
| 3. Contagens   | Exibe contagens **ANTES**: total de lançamentos, variantes de imposto, variantes de repasse, arrays com variantes e arrays com duplicata canônica                                                                                                 |
| 4. SQL         | Aplica a unificação via `docker cp` + `psql -f` em **transação única** (`BEGIN…COMMIT`, `ON_ERROR_STOP=1`): qualquer falha reverte tudo, sem aplicação parcial                                                                                    |
| 5. Conferência | Contagens **DEPOIS** + verificação final com marcadores **CONFERIDO/[OK]/[FALHA]**; qualquer item faltando → **exit 40** dizendo qual item                                                                                                        |

### Idempotência (rodar 2× não falha nem duplica)

- Os `UPDATE`s de `transactions` só casam linhas **não canônicas** — na 2ª
  execução casam 0 linhas (no-op);
- O `UPDATE` de `settings` só casa arrays que **ainda tenham variantes** — na 2ª
  execução casam 0 linhas (no-op);
- Nenhuma estrutura é criada/removida; rodar 2× não falha e não duplica nada.

### Itens conferidos no final (todos devem dar CONFERIDO)

1. Nenhum lançamento com variante de imposto/tributo restante;
2. Nenhum lançamento com variante de repasse restante;
3. Nenhuma `settings` com variante antiga em `"transactionCategories"`;
4. Nenhuma duplicata canônica ("Tributos" / "Repasse ao cliente" 1× cada no array);
5. Nenhum lançamento apagado (total de `transactions` igual antes → depois).

---

## Códigos de saída

| Código | Significado                                                                                                                |
| ------ | -------------------------------------------------------------------------------------------------------------------------- |
| 0      | Sucesso — tudo CONFERIDO                                                                                                   |
| 10     | Docker não disponível                                                                                                      |
| 11     | Nenhum contêiner PostgreSQL detectado                                                                                      |
| 12     | Não foi possível eleger o banco de produção (ou `transactions.category` / `settings."transactionCategories"` inexistentes) |
| 20     | Falha no dump de segurança (nada foi alterado)                                                                             |
| 30     | Falha ao aplicar o SQL (transação revertida por inteiro)                                                                   |
| 40     | Conferência final falhou (mensagem diz qual item)                                                                          |

---

## Como validar depois de rodar

1. Em https://sistema.advdouglaspsantos.com.br, no **Financeiro → aba Despesas**,
   pressione **Ctrl+F5**;
2. O dropdown de categorias **não mostra mais duplicata** ("Repasse ao Cliente" +
   "Repasse ao cliente" viraram um só; "Impostos e Tributos" saiu, ficou "Tributos");
3. O card **Custos Mensais** e o gráfico contam apenas despesas — o **repasse ao
   cliente** aparece com selo "não é custo";
4. Os totais e as listas refletem as categorias unificadas, sem lançamento perdido.

## Rollback

O dump de segurança em `/root` contém os **dados** de `transactions` e `settings`
ANTES da unificação (formato `--column-inserts`). Para reverter, restaure as linhas
afetadas a partir dele (os `UPDATE`s só tocaram `category` em `transactions` e
`"transactionCategories"` em `settings` — nada de estrutura foi alterado).
