# DPSjur — Auditoria completa de restauração de backup (WSL2, UM comando)

Validar que um backup `.sql.gz` da VPS pode ser restaurado num PostgreSQL
limpo e lido por completo — SEM tocar na VPS (exceto leitura/scp), no EasyPanel,
na rotina das 03h, em nenhum backup ou contêiner existente. **100% bash no
WSL2** — nenhum PowerShell, nenhum `.ps1` (o antigo `DPSJUR-Etapa1.ps1` ficou
obsoleto e não faz parte do fluxo atual).

**Status: PENDENTE DE VALIDAÇÃO REAL.** Os scripts NÃO foram executados nesta
plataforma (sem Docker/Bash); o primeiro `bash -n` e a primeira execução real
acontecem na máquina do Douglas. Nada aqui declara recuperação validada.

## Fluxo do kit (v2.1.0)

| Script | Papel |
|--------|-------|
| `01-diagnostico-backup.sh` | inventário da ORIGEM, lido do próprio `.sql.gz` (sem banco). Relatório `diagnostico-backup-run-<ID>.txt`. |
| `02-restaurar-limpo.sh` | contêiner EFÊMERO novo, rede isolada, pg_net off; restaura de CÓPIA de trabalho; log com `run-<ID>` no nome e **resumo classificado** (PSQL_RC, ERROS_TOTAL, ERROS_AMBIENTAIS, ERROS_NAO_CLASSIFICADAS). |
| `03-validar-restauracao.sh` | validação SOMENTE LEITURA do banco restaurado + comparação origem×destino; grava **arquivo de incompletudes** no caminho pedido pelo 05 (contadores + COMPARACAO_RODOU). |
| `05-auditoria-completa.sh` | **orquestrador** (UM comando): roda 06 → 01 → 02 → 03 → veredito. |
| `06-baixar-backup-vps.sh` | download SCP **somente-leitura** do backup mais recente da VPS (ssh: `ls`, `sha256sum`, `stat`; scp de download). Valida gzip+SHA antes/depois e publica em `~/dpsjur-auditoria/backups/` com `run-<ID>` no nome. É o passo que ALIMENTA o 05. |
| `07-bashn-local.sh` | barreira de sintaxe: `bash -n` em TODOS os scripts do kit (01–07 + `lib-guardas.sh`). |
| `lib-guardas.sh` | guardas compartilhadas (endpoint Docker, diretório privado, diagnóstico SSH, classificação ambiental). |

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

O que o UM comando faz, em ordem:

1. **[A] Preliminares**: `07-bashn-local.sh` em todos os scripts; WSL2
   confirmado; docker presente + **endpoint Docker verificado** (só socket
   Unix local é aceito); diretório privado `~/dpsjur-auditoria` (0700); espaço
   em disco ≥ 5 GiB; autenticação SSH por chave (BatchMode).
2. **[B] Passo 06**: baixa o backup mais recente da VPS (só `ls`/`sha256sum`/
   `stat` + `scp` de download); valida `gzip -t` + SHA-256 remoto antes/depois
   + estabilidade (mtime); publica em `~/dpsjur-auditoria/backups/` com
   `run-<ID>` no nome e informa o caminho EXPLÍCITO ao 05.
3. **[C] Passo 01**: lê o próprio `.sql.gz` (sem banco): versão de origem,
   extensões, papéis, donos, CREATE TABLE, tabelas com COPY, colunas por
   tabela, GRANTs. Relatório `diagnostico-backup-run-<ID>.txt`.
4. **[D] Passo 02**: contêiner NOVO `supabase/postgres:15.8.1.085`, porta
   127.0.0.1:15433, papéis+extensões; restaura de CÓPIA de trabalho (o
   original nunca é escrito; SHA-256 antes/depois); `ON_ERROR_STOP=0` — por
   isso o 02 **classifica cada erro efetivo** no resumo (o psql retorna 0
   mesmo com erros) e o 05 exige ERROS_NAO_CLASSIFICADAS=0.
5. **[E] Passo 03**: somente leitura no banco restaurado: tabelas, contagens,
   colunas, sequências, funções, GRANTs, RLS, extensões — compara com o passo
   01 e grava o arquivo de incompletudes (7 contadores + COMPARACAO_RODOU).
6. **[F] Veredito**: **RECUPERÁVEL** só com prova COMPLETA e VÁLIDA da
   execução corrente; **NÃO COMPROVADO** é o default e é FORÇADO por: qualquer
   evidência ausente/vazia/corrompida/não-numérica (inclusive o arquivo de
   incompletudes), comparação não executada, psql rc≠0, ou qualquer erro
   efetivo da restauração não classificado como ambiental.
7. **Relatório** `relatorio-auditoria-<RUN_ID>.txt` é gerado em **TODOS** os
   caminhos de término (inclusive falhas), com veredito, motivo, etapas,
   evidências e pendências humanas — sem SQL bruto, valores de registros ou
   dados pessoais.

## Intervenções humanas ESTRITAMENTE indispensáveis

1. **Digitar o host SSH** (uma vez, no comando: `--host usuario@host`) — e ter
   a chave SSH do usuário autorizada na VPS (a existente em
   `/root/.ssh/authorized_keys` permanece preservada; nada a remove).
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
| 13     | download/validação do backup (06) falhou |
| 14     | restauração (02) falhou |
| 15     | validação (03) falhou |
| 16     | veredito NÃO COMPROVADO (restaurou, mas há evidência ausente/corrompida, incompletudes ou erro não classificado) |
| 70     | endpoint Docker não autorizado/indeterminável / ambiente fora de política |

Scripts filhos (01/02/03/06) usam 64 (uso) · 65 (ssh) · 66 (não encontrado) ·
67 (integridade) · 68 (disco) · 69 (dependência ausente) · 73 (contêiner alvo
já existe) — o 05 aborta em cascata com o MESMO código mapeado acima.

Desde 0.0.716: o 06 usa `StrictHostKeyChecking=yes` — a identidade da VPS já
foi validada e registrada no known_hosts em execuções anteriores. Se o host
NÃO estiver no known_hosts, o 06 ABORTA (código 65, SSH) com instrução para
registrar a chave conscientemente (`ssh-keyscan` + conferência da impressão
digital, ou um `ssh` interativo único) — nunca aceita cegamente. Falha de
conexão SSH nunca é interpretada como "não há backups": o 06 aborta. A guarda
Docker (lib-guardas.sh) também ABORTA (70) quando não consegue determinar
inequivocamente o endpoint ativo (nem DOCKER_HOST nem docker context) — não
há mais endpoint padrão aceito por padrão.

## Regras intocáveis

- A VPS só recebe `ls` + `sha256sum` + `stat` + `scp` de download (script 06).
  Nada de escrita.
- Nenhum backup é apagado, movido ou renomeado.
- Contêineres existentes (`dpsjur-restore-supabase`, `dpsjur-restore-test`,
  `sbjur-local_supabase-db-1`, o banco de produção) NUNCA são reutilizados,
  removidos ou reiniciados; o restore vai sempre para contêiner NOVO com
  portas vinculadas a 127.0.0.1.
- Nenhuma credencial versionada; nenhuma senha em log; nenhuma linha de dados
  de clientes/processos em relatório (só nomes de objetos, contagens e códigos).
- A chave SSH em `/root/.ssh/authorized_keys` na VPS permanece PRESERVADA.
- Evidências em `~/dpsjur-auditoria` (fora do Git), 0700/0600.
