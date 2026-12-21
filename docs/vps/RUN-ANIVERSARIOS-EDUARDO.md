# DPSjur — VPS: Aniversários ocultos + responsável Eduardo (73 clientes)

Guia de aplicação no **banco de produção do VPS** (Hostinger · EasyPanel · Supabase Self-Hosted) da operação em lote que **já foi aplicada e verificada no banco da nuvem** (Supabase dagtlwojkqyivnjgveda): marca **"não exibir aniversário no calendário"** (`hide_birthday = true`) e atribui como responsável o colaborador **Eduardo** (perfil cujo e-mail contém `adveduardoaugustobarbosa`) nos **73 clientes** da lista enviada por ele — tratando as grafias divergentes entre os bancos (SCHESMAN vs SHESMAN, RONEGES vs ROGENES, "FÁBIL ALVIM FERREIRA" gravado como "Fabio Alvim Ferreira", sobrenomes extras).

---

## 🛡️ Garantias do Script 17

1. **Eleição automática do banco**: varre todos os contêineres Docker e elege o contêiner/banco com mais registros em `public.clients` e `public.cases` — nunca hardcodar o banco vazio (mesma técnica dos scripts 15 e 16).
2. **Dump de segurança ANTES de qualquer SQL**: `pg_dump --data-only --column-inserts` de `public.clients` (a única tabela cujos **dados** o script altera), salvo em `/root/dpsjur-aniversarios-eduardo-backup-<timestamp>.sql` com **permissão 600**. Se o dump falhar, o script **aborta sem aplicar nada** (exit 20).
3. **Pré-checagens**: coluna `hide_birthday` existe; perfil do Eduardo resolvido **dentro do VPS por e-mail** (nunca por uuid — ids divergem entre nuvem e VPS) e único; sem filtro por `is_active` — **Eduardo está INATIVO e recebe a atribuição mesmo assim (decisão consciente do Douglas)**.
4. **Transação única**: todo o SQL roda dentro de `BEGIN ... COMMIT` com `ON_ERROR_STOP=1` — se qualquer instrução falhar, **nada é aplicado** (exit 30).
5. **Idempotente e não destrutivo**: apenas `UPDATE` puro — reexecutar atualiza os **mesmos** clientes, não duplica e nunca amplia o conjunto (o UPDATE parcial tem guard `hide_birthday = false`). Marcadores `PRE_/POST_` provam que **nenhum cliente fora do conjunto-alvo foi tocado**.
6. **Verificação final rigorosa**: conferências numeradas com `[OK]/[FALHA]` (contagens antes/depois, total alterado ≥ 73, lista dos nomes alterados e dos nomes esperados **não encontrados** para conferência com o Douglas) — aborta com **exit 40** se algo faltar.

---

## 🚀 Como Executar no VPS (Passo a Passo)

> **Importante (Regra do Projeto):** Não use `curl ... | bash`, pois scripts complexos podem falhar por falta de pipe buffer. Baixe primeiro o arquivo para `/root/` e execute com `bash`.

### 1. Conecte-se ao VPS via SSH

```bash
ssh root@2.25.181.69
```

### 2. Comando único — baixar e executar (copie e cole)

```bash
cd /root && curl -fsSL -o 17-aniversarios-eduardo-vps.sh "https://raw.githubusercontent.com/dowspaulo-wq/migra--o-sistema-legal-desk-fg93i2kgl/main/docs/vps/17-aniversarios-eduardo-vps.sh" && bash /root/17-aniversarios-eduardo-vps.sh
```

_(Alternativa via Git, caso o repositório já esteja clonado no VPS: `cd /root/migra--o-sistema-legal-desk-fg93i2kgl && git pull && bash docs/vps/17-aniversarios-eduardo-vps.sh`)_

---

## ✅ O que esperar na tela de sucesso

Ao finalizar, você verá as conferências numeradas marcadas como **[OK]**, a lista dos nomes alterados e o banner final:

```text
=====================================================================
🎉 ANIVERSÁRIOS OCULTOS + RESPONSÁVEL EDUARDO APLICADOS NO VPS!
=====================================================================
```

O relatório indica quantos clientes foram alterados (esperado **≥ 73**: os 73 nomes exatos + até 4 por correspondência parcial) e lista os nomes esperados que **não** foram encontrados no VPS, para conferência de grafia.

---

## 🔄 Teste de Idempotência

O script pode ser executado quantas vezes forem necessárias. Na segunda execução o `UPDATE` puro atinge **os mesmos clientes** (não duplica nada, não amplia o conjunto) e conclui novamente com todas as conferências **[OK]**.

---

## 🌐 Verificação no Navegador

1. Acesse `https://sistema.advdouglaspsantos.com.br` e pressione `Ctrl + F5` (ou `Cmd + Shift + R`) para limpar o cache do navegador.
2. Abra a **Agenda**: os aniversários desses clientes **não devem mais aparecer** no calendário.
3. Abra o cadastro de alguns clientes da lista: o **responsável deve ser Eduardo**.

---

## 🧯 Se o script abortar

**Pare e cole a SAÍDA COMPLETA do terminal no chat** (incluindo a mensagem de erro e o caminho do dump de segurança) — a operação será analisada antes de qualquer nova tentativa.

---

## 🧯 Códigos de Saída

| Código | Significado                                                     |
| ------ | --------------------------------------------------------------- |
| 0      | Sucesso (todas as conferências `[OK]`)                          |
| 10     | Docker não disponível neste host                                |
| 11     | Nenhum contêiner PostgreSQL detectado                           |
| 12     | Não foi possível eleger o banco com as tabelas de negócio       |
| 20     | Falha no dump de segurança (nada foi aplicado)                  |
| 30     | Falha ao aplicar o SQL (transação revertida, nada foi aplicado) |
| 40     | Falha na verificação final (contagens/lista não bateram)        |

---

## ☁️ Nota — nuvem já ajustada

Os **mesmos 73 clientes já estão ajustados no banco da nuvem** (Supabase dagtlwojkqyivnjgveda — o banco que o preview `dpsadvocacia.goskip.app` usa): `hide_birthday = true` e responsável Eduardo já aplicados e verificados lá. **Este script é somente para o banco self-hosted do VPS**, que é outro banco (ids divergem — por isso a correspondência é por nome, nunca por uuid).
