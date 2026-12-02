#!/usr/bin/env bash
# ----------------------------------------------------------------------------
# Roda uma consulta no workgroup do grupo COMO um perfil de consumo (assume o
# papel por 15 min) e imprime o resultado e os bytes varridos; se o Lake
# Formation recusar, imprime RECUSADO e o motivo. (Padrão do Exercício 06.)
#
# Uso (da raiz do repo):
#   ./parte-2/scripts/como.sh painel   "SELECT count(*) FROM eda262_g06_refined.votos_regiao"
#   ./parte-2/scripts/como.sh analista "SELECT count(*) FROM eda262_g06_raw.raw_votacao_candidato_munzona_2022"
# ----------------------------------------------------------------------------
set -uo pipefail
export PARTE=parte-2
source "$(cd "$(dirname "$0")/../.." && pwd)/verificacao/lib_athena.sh"

PERFIL="${1:?uso: como.sh <painel|analista> \"<SQL>\"}"; SQL="${2:?falta o SQL}"
carregar_saidas || { echo "Não li os outputs do Terraform. Rode o deploy antes."; exit 1; }
case "$PERFIL" in
  painel)   ARN="$PAPEL_PAINEL" ;;
  analista) ARN="$PAPEL_ANALISTA" ;;
  *) echo "perfil desconhecido: $PERFIL (painel ou analista)"; exit 2 ;;
esac

read -r AK SK ST < <(aws sts assume-role --role-arn "$ARN" --role-session-name "eda262-g06-$PERFIL" \
  --duration-seconds 900 --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text) || exit 1
export AWS_ACCESS_KEY_ID="$AK" AWS_SECRET_ACCESS_KEY="$SK" AWS_SESSION_TOKEN="$ST"; unset AWS_PROFILE

# contexto = refined: é o único database que os dois perfis enxergam
athena_executar "$SQL" "$WG" "$DB_REFINED" || true
if [[ "$ATH_ESTADO" == "SUCCEEDED" ]]; then
  athena_resultado_tsv | head -n 30
  echo "varrido: $(fmt_bytes "$ATH_BYTES")"
else
  echo "RECUSADO: $ATH_ESTADO ${ATH_MOTIVO}"
  exit 1
fi
