# DPSjur — Auditoria completa de restauração de backup (WSL2, UM comando)

Validar que um backup `.sql.gz` da VPS pode ser restaurado num PostgreSQL
limpo e lido por completo — SEM tocar na VPS (exceto leitura/scp), no EasyPanel,
na rotina das 03h, em nenhum backup ou contêiner existente. **100% bash no
WSL2** — nenhum PowerShell, nenhum `.ps1` (o antigo `DPSJUR-Etapa1.ps1` ficou
obsoleto e não faz parte do fluxo atual).

**Status: PENDENTE DE VALIDAÇÃO REAL.** Os scripts NÃO foram executados nesta
plataforma (sem Docker/Bash); o primeiro `bash -n` e a primeira execução real
acontecem na máquina do Douglas. Nada aqui declara recuperação validada.

## O UM COMANDO (WSL2, diretório de trabalho do usuário)

```bash
bash docs/vps/restore-validacao/05-auditoria-completa.sh . --vps root@2.25.181.69
```

- `.` = usa o diretório ATUAL (auto-detectado — **nenhum caminho fixo de
  perfil Windows**; o antigo caminho hard-coded do perfil antigo foi
  eliminado de todos os scripts).
- `--vps root@2.25.181.69` = baixa o backup MAIS RECENTE de
  `/root/sbjur-backups/diario/` via `06-baixar-backup-vps.sh`
  (ssh+scp somente leitura, chave do usuário em `~/.ssh/`, BatchMode,
  sem senha embutida, sem credencial versionada).
- Sem `--vps`: informe o caminho do `.sql.gz` já baixado no lugar de `.`.
- Opcional: `--periodo semanal|mensal` (subpasta na VPS), `--out DIRETORIO`
  (onde gravar relatórios), `--graphql` (restauração ADICIONAL da cópia de
  trabalho GraphQL — nunca por padrão), `NOME_DO_CONTAINER` (default
  `dpsjur-restore-final`; precisa ser NOVO, senão o script aborta com 73).

O que o UM comando faz, em ordem:

1. **[V]** (se `--vps`) baixa o backup mais recente da VPS para o diretório
   atual — o ÚNICO comando remoto é um `ls`; depois, só `scp` de download.
   SHA-256 e `gzip -t` conferidos localmente no arquivo baixado.
2. **[P] Preliminares**: WSL2 confirmado; docker/gzip/sha256sum presentes;
   **endpoint Docker verificado** (DOCKER_HOST do ambiente E contexto ativo
   do cli: qualquer `tcp://`, `ssh://`, `http(s)://`, `npipe://` ABORTA — só
   socket Unix local é aceito); `bash -n` nos scripts; `gzip -t` + SHA-256
   do backup; contêiner alvo confirmado NOVO (aborta antes de criar qualquer
   coisa se já existir).
3. **[1/3] `01-diagnostico-backup.sh`** — lê o próprio `.sql.gz` (sem banco):
   versão de origem, extensões exigidas, papéis, donos, `pgrst_drop_watch`,
   CREATE TABLE, tabelas com COPY, **colunas por tabela, GRANTs de papéis**.
4. **[2/3] `02-restaurar-limpo.sh`** — contêiner NOVO
   `supabase/postgres:15.8.1.085`, porta 127.0.0.1:15433, papéis+extensões,
   **restaura de uma CÓPIA de trabalho** (o original nunca é escrito; SHA-256
   do original verificado antes e depois da cópia), `ON_ERROR_STOP=0`.
5. **[3/3] `03-validar-restauracao.sh`** — somente leitura no banco
   restaurado: tabelas, contagens, **colunas por tabela**, sequências,
   funções, **GRANTs/permissões**, RLS, extensões, papéis — e compara com o
   passo 01 (ausentes/divergências por nome de objeto).
6. **Relatório** `relatorio-auditoria-<data>.txt` com veredito automático:
   **RECUPERÁVEL** / **PARCIALMENTE RECUPERÁVEL** / **NÃO COMPROVADO**
   (default seguro — qualquer erro não classificado, log ausente ou
   comparação incompleta força NÃO COMPROVADO).

## Intervenções humanas ESTRITAMENTE indispensáveis

1. **Digitar o host SSH** (uma vez, no comando: `--vps usuario@host`) — e ter
   a chave SSH do usuário autorizada na VPS (a existente em
   `/root/.ssh/authorized_keys` permanece preservada; nada a remove).
2. **Executar o comando** no WSL2 (nenhum antivírus é desativado; nenhum
   PowerShell sinalizado pelo Defender é usado).
3. **Colar o relatório de volta** na conversa (`relatorio-auditoria-*.txt`)
   para a análise final e o veredito humano.

Tudo o mais é automático.

## Escopo do veredito (importante)

O veredito é de **BANCO DE DADOS** (tabelas, contagens, colunas, funções,
permissões/GRANTs, RLS, sequências, papéis, extensões). **NÃO** comprova:

- recuperação de arquivos do **Storage** (documentos, modelos .docx,
  anexos) — o dump .sql.gz não os contém;
- **configurações de infraestrutura** da VPS (EasyPanel, domínio, HTTPS,
  cron das rotinas de backup/e-mail, edge functions/segredos);
- credenciais/usuários de auth (auth.users) além de sua presença estrutural.

## Códigos de saída

| Código | Significado |
|--------|-------------|
| 0      | concluído (veredito no relatório) |
| 64/65  | uso incorreto (argumento/host) |
| 66     | arquivo/backup/script não encontrado |
| 69     | comando obrigatório ausente (docker/ssh/scp/gzip) |
| 70     | ambiente (fora de WSL, Docker remoto/parado, SSH falhou) |
| 71     | verificação preliminar (bash -n / gzip -t / cópia) |
| 73     | contêiner alvo já existe (escolha outro nome) |

## Regras intocáveis

- A VPS só recebe `ls` + `scp` de download (script 06). Nada de escrita.
- Nenhum backup é apagado, movido ou renomeado.
- Contêineres existentes (`dpsjur-restore-supabase`, `dpsjur-restore-test`,
  `sbjur-local_supabase-db-1`, o banco de produção) NUNCA são reutilizados,
  removidos ou reiniciados; o restore vai sempre para contêiner NOVO com
  portas vinculadas a 127.0.0.1.
- Nenhuma credencial versionada; nenhuma senha em log; nenhuma linha de dados
  de clientes/processos em relatório (só nomes de objetos, contagens e códigos).
- A chave SSH em `/root/.ssh/authorized_keys` na VPS permanece PRESERVADA.
