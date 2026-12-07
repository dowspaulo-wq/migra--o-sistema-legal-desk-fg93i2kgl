#!/usr/bin/env bash
# ==============================================================================
# DPSjur — VALIDAÇÃO DE RESTAURAÇÃO · PASSO 7 (SANIDADE LOCAL)
# Script: docs/vps/restore-validacao/07-bashn-local.sh
# Versão: v1.1.0
#
# FINALIDADE: barreira de sintaxe pré-execução. Roda `bash -n` em TODOS os
# scripts do kit — 01 a 07 E a lib-guardas.sh (v1.1.0: a lib entrou na lista;
# o padrão *.sh cobre tudo, sem exceção) — e avisa se algum perdeu a permissão
# de execução. NÃO abre banco, NÃO restaura, NÃO toca na VPS.
#
# Uso (WSL2, a partir da RAIZ do repositório):
#   bash docs/vps/restore-validacao/07-bashn-local.sh
# ==============================================================================

set -o errexit
set -o nounset
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC=0

# v1.1.0: *.sh (todos os scripts do diretório, 0*.sh + lib-guardas.sh).
for S in "${SCRIPT_DIR}"/*.sh; do
    [ -f "${S}" ] || continue
    [ "${S}" = "${BASH_SOURCE[0]}" ] && continue
    if bash -n "${S}" 2>&1; then
        printf 'OK      %s\n' "$(basename "${S}")"
    else
        printf 'ERRO    %s (veja as linhas acima)\n' "$(basename "${S}")"
        RC=1
    fi
    if [ ! -x "${S}" ]; then
        printf 'AVISO   %s sem permissão de execução — rode: chmod +x %s\n' "$(basename "${S}")" "${S}"
    fi
done

if [ "${RC}" -eq 0 ]; then
    printf '\nSintaxe OK em todos os scripts do kit. Próximo passo: o UM comando do 05.\n'
fi
exit "${RC}"
