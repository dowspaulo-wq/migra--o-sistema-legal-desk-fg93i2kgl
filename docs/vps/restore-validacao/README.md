# DPSjur — Auditoria completa de restauração de backup (WSL2, UM comando)

Validar que um backup `.sql.gz` da VPS pode ser restaurado num PostgreSQL
limpo e lido por completo — SEM tocar na VPS (exceto leitura/scp), no EasyPanel,
na rotina das 03h, em nenhum backup ou contêiner existente. **100% bash no
WSL2** — nenhum PowerShell, nenhum `.ps1` (o antigo `DPSJUR-Etapa1.ps1` ficou
obsoleto e não faz parte do fluxo atual).

**Status: PENDENTE DE VALIDAÇÃO REAL.** Os scripts NÃO foram executados nesta
plataforma (sem Docker/Bash); o primeiro `bash -n` e a primeira execução real
acontecem na máquina do Douglas. Nada aqui declara recuperação validada.

## Fluxo do kit (05 v2.3.0 · 02 v2.5.0)

| Script | Papel |
|--------|-------|
| `01-diagnostico-backup.sh` | inventário da ORIGEM, lido do próprio `.sql.gz` (sem banco). Relatório `diagnostico-backup-run-<ID>.txt`. |
| `02-restaurar-limpo.sh` | contêiner EFÊMERO novo (bootstrap `supabase_admin` — ver seção "Design da credencial"), rede isolada, pg_net off; restaura de CÓPIA de trabalho byte-idêntica ao ORIGINAL (SHA-256 conferido; divergência é FALHA FATAL, exit 71 no próprio 02); log com `run-<ID>` no nome e **resumo classificado** (PSQL_RC, ERROS_TOTAL, ERROS_AMBIENTAIS, ERROS_NAO_CLASSIFICADAS, **COPY_SHA_OK**). |
| `03-validar-restauracao.sh` | validação SOMENTE LEITURA do banco restaurado + comparação origem×destino; grava **arquivo de incompletudes** no caminho pedido pelo 05 (contadores + COMPARACAO_RODOU). |
| `05-auditoria-completa.sh` | **orquestrador** (UM comando): roda 06 → 01 → 02 → 03 → veredito. |
| `06-baixar-backup-vps.sh` | download SCP **somente-leitura** do backup mais recente da VPS (ssh: `ls`, `sha256sum`, `stat`; scp de download). Valida gzip+SHA antes/depois e publica em `~/dpsjur-auditoria/backups/` com `run-<ID>` no nome e um `.sha256` DE LADO. É o passo que ALIMENTA o 05. |
| `07-bashn-local.sh` | barreira de sintaxe: `bash -n` em TODOS os scripts do kit (01–07 + `lib-guardas.sh`). |
| `lib-guardas.sh` | guardas compartilhadas (endpoint Docker, diretório privado, diagnóstico SSH, classificação ambiental). v1.2.0: capturas de RC explícitas na guarda Docker, no chmod 0700 e na extração de SQLSTATE — nenhum `|| true` oculta código de ferramenta. |

Cada execução gera um **RUN_ID exclusivo** (timestamp + aleatório). O 05 gera o
ID, propaga aos filhos via `--run-id` e lê **caminhos explícitos** de volta
(`--result-file`, `--incompletudes`): nenhum `ls -1t`/"mais novo" escolhe
artefato local, e nenhum arquivo de execução anterior pode ser confundido com
os da execução corrente. (O único "mais recente" do kit é a escolha do backup
de ORIGEM na própria VPS — decisão de qual dump baixar, não de evidência.)

Diretório de trabalho do kit: **`~/dpsjur-auditoria`** (criado com 0700, FORA
do repositório Git — evidências nunca são versionadas).

## O UM COMANDO (PowerShell → WSL2)

Do PowerShell do Windows 11 (notebook recém-formatado), o comando correto é:

```powershell
wsl -e bash -lc "cd /mnt/c/Users/$env:USERNAME && bash docs/vps/restore-validacao/05-auditoria-completa.sh --host root@2.25.181.69"
```

- `--host root@2.25.181.69` = destino SSH do 06 (default do 05); pode incluir
  porta (`usuario@host:2222`).
- A flag antiga `--vps` foi substituída por `--host` (v2.0.0+) — se você ainda
  tem um comando anotado com `--vps`, use `--host`.
- Se o repositório estiver em outro diretório, ajuste o `cd` (ex.:
  `cd /mnt/c/caminho/do/repo`).
- Dentro do WSL, direto: `bash docs/vps/restore-validacao/05-auditoria-completa.sh --host root@2.25.181.69`.
- Com backup JÁ baixado (pula a VPS): `bash docs/vps/restore-validacao/05-auditoria-completa.sh --backup /caminho/backup.sql.gz --skip-download`.

## RETOMADA sem nova transferência da VPS — `--backup-local ARQ`

Se o 06 JÁ baixou e validou o backup (SHA-256 conferido na execução anterior),
a auditoria pode ser retomada SEM tocar na VPS de novo:

```bash
bash docs/vps/restore-validacao/05-auditoria-completa.sh \
    --backup-local ~/dpsjur-auditoria/backups/sbjur_backup_2026-12-07_030001.sql.gz
```

(Ajuste o nome ao arquivo real de 07/12/2026 que está em
`~/dpsjur-auditoria/backups/` — `ls -1 ~/dpsjur-auditoria/backups/` lista os
candidatos. O 05 pula o 06 e **nenhuma etapa toca a VPS**: nenhum ssh, nenhum
scp.)

No modo retomada, o 05 EXIGE, antes de tudo:

1. **Diretório privado FORA do repositório Git** — qualquer caminho dentro do
   working tree do repo é REJEITADO com erro explícito e instrução para mover
   para `~/dpsjur-auditoria` (ex.: `mv <arquivo> ~/dpsjur-auditoria/backups/`).
2. **Permissões privadas** — diretório do arquivo com `0700` e o próprio
   `.sql.gz` com `0600` (o dump contém dados pessoais). O 06 já publica assim;
   se necessário: `chmod 700 ~/dpsjur-auditoria/backups && chmod 600 <arquivo>`.
3. **`.sha256` de lado OBRIGATÓRIO** (`<arquivo>.sha256`, gravado pelo 06) —
   o SHA-256 do arquivo é comparado contra ele e a DIVERGÊNCIA aborta
   (código 13). Sem o de lado, a retomada não começa: sem ele não há prova de
   hash do arquivo (o fluxo com `--backup` comum segue tolerando a ausência,
   como aviso, exatamente como antes).
4. `gzip -t` no arquivo (como em qualquer modo).

Observação: a retomada também aceita o prefixo histórico `sbsjur_backup_*`;
fora dos padrões `sbjur_backup_*`/`sbsjur_backup_*` sai apenas um AVISO.

## Regra de veredito — COPY_SHA_OK

O 02 restaura de uma **CÓPIA de trabalho** (o ORIGINAL nunca é escrito) e
confere o SHA-256 da cópia contra o ORIGINAL; o resultado vai ao result-file
como `COPY_SHA_OK=1` (cópia byte-idêntica). No passo F, o 05 consome essa
chave e: **`COPY_SHA_OK` ausente, vazio ou diferente de `1` ⇒ veredito
obrigatoriamente NÃO COMPROVADO** ("integridade da cópia de trabalho não
comprovada") — nunca RECUPERÁVEL. Isso vale em todos os modos (download,
`--backup` e `--backup-local`): o 05 sempre passa `--result-file` ao 02 e lê
esse arquivo de volta.

Os demais pilares do veredito continuam: evidência ausente/vazia/corrompida =
NÃO COMPROVADO; `psql rc ≠ 0`; qualquer erro efetivo não classificado como
ambiental; arquivo de incompletudes do 03 sem `COMPARACAO_RODOU=1` ou com
qualquer um dos 7 contadores ausente/não numérico/≠ 0. **NÃO COMPROVADO é o
default.**

O que o UM comando faz, em ordem:

1. **[A] Preliminares**: `07-bashn-local.sh` em todos os scripts; WSL2
   confirmado; docker presente + **endpoint Docker verificado** (só socket
   Unix local é aceito); diretório privado `~/dpsjur-auditoria` (0700); espaço
   em disco ≥ 5 GiB; autenticação SSH por chave (BatchMode) — pulada na
   retomada.
2. **[B] Passo 06**: baixa o backup mais recente da VPS (só `ls`/`sha256sum`/
   `stat` + `scp` de download); valida `gzip -t` + SHA-256 remoto antes/depois
   + estabilidade (mtime); publica em `~/dpsjur-auditoria/backups/` com
   `run-<ID>` no nome e `.sha256` de lado, e informa o caminho EXPLÍCITO ao
   05. Com `--backup`/`--backup-local`, este passo é PULADO e o arquivo
   informado é validado localmente (na retomada, com as exigências da seção
   anterior).
3. **[C] Passo 01**: lê o próprio `.sql.gz` (sem banco): versão de origem,
   extensões, papéis, donos, CREATE TABLE, tabelas com COPY, colunas por
   tabela, GRANTs. Relatório `diagnostico-backup-run-<ID>.txt`.
4. **[D] Passo 02**: contêiner NOVO `supabase/postgres:15.8.1.085` com nome
   `run-<ID>` (ex.: `dpsjur-restore-final-run-<ID>` — colisão com contêineres
   de tentativas anteriores é impossível), porta 127.0.0.1:15433, papéis+
   extensões; **POSTGRES_PASSWORD ALEATÓRIA por execução** (via `--env-file`
   efêmero — ver "Design da credencial" abaixo); restaura de CÓPIA de
   trabalho (o original nunca é escrito; SHA-256 antes/depois e cópia
   byte-idêntica); `ON_ERROR_STOP=0` — por isso o 02 **classifica cada erro
   efetivo** no resumo (o psql retorna 0 mesmo com erros) e o 05 exige
   ERROS_NAO_CLASSIFICADAS=0 **e COPY_SHA_OK=1**. A credencial é gravada só no
   `--cred-file` (0600, fora do Git) e reafirmada após o restore (se o dump
   trouxer `ALTER ROLE ... PASSWORD`); o contêiner é vigiado durante a
   inicialização — se morrer, aborta imediatamente com exit 75 apontando para
   o `docker logs` gravado em arquivo privado (0600), sem esperar os 120s.
5. **[E] Passo 03**: somente leitura no banco restaurado: tabelas, contagens,
   colunas, sequências, funções, GRANTs, RLS, extensões — compara com o passo
   01 e grava o arquivo de incompletudes (7 contadores + COMPARACAO_RODOU).
6. **[F] Veredito**: **RECUPERÁVEL** só com prova COMPLETA e VÁLIDA da
   execução corrente; **NÃO COMPROVADO** é o default e é FORÇADO por: qualquer
   evidência ausente/vazia/corrompida/não-numérica (inclusive o arquivo de
   incompletudes), comparação não executada, psql rc≠0, qualquer erro
   efetivo da restauração não classificado como ambiental, ou
   `COPY_SHA_OK ≠ 1`.
7. **Relatório** `relatorio-auditoria-<RUN_ID>.txt` é gerado em **TODOS** os
   caminhos de término (inclusive falhas), com veredito, motivo, etapas,
   evidências e pendências humanas — sem SQL bruto, valores de registros ou
   dados pessoais.

## Intervenções humanas ESTRITAMENTE indispensáveis

1. **Digitar o host SSH** (uma vez, no comando: `--host usuario@host`) — e ter
   a chave SSH do usuário autorizada na VPS (a existente em
   `/root/.ssh/authorized_keys` permanece preservada; nada a remove). Na
   retomada (`--backup-local`) não há host nem acesso à VPS.
2. **Executar o comando** no WSL2 (nenhum antivírus é desativado; nenhum
   PowerShell sinalizado pelo Defender é usado).
3. **Colar o relatório de volta** na conversa
   (`~/dpsjur-auditoria/relatorio-auditoria-<RUN_ID>.txt`) para a análise
   final e o veredito humano.

Tudo o mais é automático.

## Escopo do veredito (importante)

O veredito é de **BANCO DE DADOS** (tabelas, contagens, colunas, funções,
permissões/GRANTs, RLS, sequências, papéis, extensões). **NÃO** comprova:

- recuperação de arquivos do **Storage** (documentos, modelos .docx,
  anexos) — o dump .sql.gz não os contém;
- **configurações de infraestrutura** da VPS (EasyPanel, domínio, HTTPS,
  cron das rotinas de backup/e-mail, edge functions/segredos);
- credenciais/usuários de auth (auth.users) além de sua presença estrutural.

## Códigos de saída (05-auditoria-completa.sh)

| Código | Significado |
|--------|-------------|
| 0      | veredito RECUPERÁVEL (prova completa da execução corrente) |
| 10     | preliminares/ambiente falharam (WSL, docker, guarda, disco, SSH, diretório, uso) |
| 11     | `bash -n` de algum script do kit falhou (nada é executado) |
| 12     | passo 01 (diagnóstico da origem) falhou |
| 13     | download/validação do backup (06) falhou — inclui retomada rejeitada (arquivo dentro do Git, sem `.sha256`, SHA divergente, perms) |
| 14     | restauração (02) falhou |
| 15     | validação (03) falhou |
| 16     | veredito NÃO COMPROVADO (restaurou, mas há evidência ausente/corrompida, incompletudes, erro não classificado ou COPY_SHA_OK ≠ 1) |
| 70     | endpoint Docker não autorizado/indeterminável / ambiente fora de política (lib-guardas.sh; também usado pelo 03 em falha de conexão) |

### Códigos dos scripts filhos (o 05 aborta em cascata com o MESMO código)

| Código | Onde | Significado |
|--------|------|-------------|
| 64     | 01/02/03/06 | uso incorreto (argumento, run-id inválido, nome de papel inválido) |
| 65     | 06 | **falha de SSH**: conexão, scp, autenticação por chave ou host FORA do known_hosts (StrictHostKeyChecking=yes — nunca aceita chave nova cegamente; falha de SSH NUNCA é "sem backups") |
| 66     | 01/02/03/06 | arquivo/hostname não encontrado: backup remoto inexistente na VPS (só com ssh OK e lista vazia), contêiner do 03 ausente/parado, arquivo local informado inexistente |
| 67     | 06 | integridade do download: gzip -t falhou, SHA-256 remoto×local divergente, arquivo remoto instável (SHA/mtime mudou durante a transferência), colisão de nome |
| 68     | 06 | espaço em disco insuficiente |
| 69     | 02/03/06 | dependência ausente (docker, gzip, ssh, scp, sha256sum, df) |
| 70     | 02/03 | guarda do Docker (endpoint indeterminável/divergente/fora da lista fixa — lib-guardas.sh) ou PostgreSQL não ficou pronto; no 03, falha de conexão/consulta somente-leitura |
| 71     | 02 | integridade da CÓPIA DE TRABALHO (fora do contêiner): falha ao copiar, gzip -t da cópia falhou ou **SHA-256 da cópia diverge do ORIGINAL (não byte-idêntica)** — fatal |
| 72     | 02 | falha ao criar a rede interna isolada |
| 73     | 02 | contêiner alvo JÁ EXISTE (o 02 nunca reutiliza nem remove contêineres) |
| 74     | 02 | prova de integridade DENTRO do contêiner (v2.5.0): sha256sum dentro do contêiner não produziu hash (comando ausente/falho, hash vazio = INDETERMINADO, nunca "OK") ou **SHA-256 dentro do contêiner diverge da cópia de trabalho** — fatal ANTES do restore, grava COPY_SHA_OK=0 no result-file
| 75     | 02 | contêiner morreu durante a inicialização — docker logs em arquivo privado; detecção imediata |

Desde 0.0.716: o 06 usa `StrictHostKeyChecking=yes` — a identidade da VPS já
foi validada e registrada no known_hosts em execuções anteriores. Se o host
NÃO estiver no known_hosts, o 06 ABORTA (código 65) com instrução para
registrar a chave conscientemente (`ssh-keyscan` + conferência da impressão
digital, ou um `ssh` interativo único) — nunca aceita cegamente. Falha de
conexão SSH nunca é interpretada como "não há backups" (isso é o 66, só com
ssh OK e lista vazia). A guarda Docker (lib-guardas.sh) também ABORTA (70)
quando não consegue determinar inequivocamente o endpoint ativo (nem
DOCKER_HOST nem docker context, ou quando divergem) — não há mais endpoint
padrão aceito por padrão.

Desde 0.0.719: a retomada `--backup-local` valida o diretório (fora do Git) e
as permissões (0700/0600), EXIGE o `.sha256` de lado e o passo F consome
`COPY_SHA_OK` do 02 — ver seções acima.

Desde 0.0.722: o 02 (v2.5.0) prova a integridade da cópia DENTRO do contêiner
(`docker exec sha256sum /tmp/backup.sql.gz`) ANTES do restore; hash
indeterminado (comando ausente/falho) ou divergente aborta com **exit 74** e
grava `COPY_SHA_OK=0` no result-file — sem essa prova, `COPY_SHA_OK` não vira 1
e o 05 força NÃO COMPROVADO no passo F (o código 72 permanece reservado à falha
de CRIAÇÃO da rede isolada, não à divergência de SHA). O 02 grava `COPY_SHA`
(hash da cópia de trabalho) no result-file para conferência humana;
`COPY_SHA_OK=1` só existe com a identidade comprovada dentro e fora do
contêiner.

Desde 0.0.723: varredura de LÓGICA em 04, 07 e `lib-guardas.sh` (os demais já
havia sido varridos e corrigidos): nenhum `printf` com formato iniciado por
hífen restante em 04/07/lib (confirmado por varredura); nenhum `|| true`
mascarando código de ferramenta em 04/07/lib (os da lib viraram capturas de RC
explícitas — guarda Docker, chmod 0700, SQLSTATE); 04 não aceita flags (nenhuma
é anunciada); 07 aceita qualquer argumento e o IGNORA por design (barreira de
sintaxe sobre `*.sh` do diretório, consumida pelo 05 sem argumentos); 04 e 07
não consomem artefato de outra execução (`ls -1t` ausente — 04 fixa caminho e
commit, 07 itera o diretório corrente); 04 compara SHA-256 Git×cópia de
trabalho e aborta em divergência (65/66), 07 propaga RC de `bash -n` como exit.

## Regras intocáveis

- A VPS só recebe `ls` + `sha256sum` + `stat` + `scp` de download (script 06).
  Nada de escrita. Na retomada (`--backup-local`), a VPS NÃO é tocada.
- Nenhum backup é apagado, movido ou renomeado.
- Contêineres existentes (`dpsjur-restore-supabase`, `dpsjur-restore-test`,
  `sbjur-local_supabase-db-1`, o banco de produção) NUNCA são reutilizados,
  removidos ou reiniciados; o restore vai sempre para contêiner NOVO com
  portas vinculadas a 127.0.0.1.
- Nenhuma credencial versionada; nenhuma senha em log; nenhuma linha de dados
  de clientes/processos em relatório (só nomes de objetos, contagens e códigos).
- A chave SSH em `/root/.ssh/authorized_keys` na VPS permanece PRESERVADA.
- Evidências em `~/dpsjur-auditoria` (fora do Git), 0700/0600. Backups de
  trabalho NUNCA dentro do repositório Git — a retomada rejeita e o 02
  redireciona log/cópia para o diretório privado se detectar repo.
