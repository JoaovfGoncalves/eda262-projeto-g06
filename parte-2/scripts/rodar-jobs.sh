#!/usr/bin/env bash
# ----------------------------------------------------------------------------
# Roda a ingestão: job trusted (raw -> trusted) e, em seguida, job refined
# (trusted -> refined). Espera cada um terminar, imprime o relatório que ele
# gravou e guarda uma cópia em evidencias/parte-2/.
#
# Uso (da raiz do repo):
#   ./parte-2/scripts/rodar-jobs.sh                         carga completa (todas as eleições)
#   ./parte-2/scripts/rodar-jobs.sh ANOS=2018               backfill de uma eleição
#   ./parte-2/scripts/rodar-jobs.sh ANOS=2018 FILTRO=cd_cargo=3
#                                                           reprocessa só uma partição da trusted
#                                                           (a refined recalcula a eleição inteira)
#   ./parte-2/scripts/rodar-jobs.sh trusted|refined [...]   só um dos jobs
# ----------------------------------------------------------------------------
set -euo pipefail
export PARTE=parte-2
source "$(cd "$(dirname "$0")/../.." && pwd)/verificacao/lib_athena.sh"

QUAIS="trusted refined"; ANOS="todos"; FILTRO="nenhum"
for a in "$@"; do
  case "$a" in
    trusted|refined) QUAIS="$a" ;;
    ANOS=*)   ANOS="${a#ANOS=}" ;;
    FILTRO=*) FILTRO="${a#FILTRO=}" ;;
    *) echo "argumento desconhecido: $a (use trusted|refined, ANOS=..., FILTRO=...)"; exit 2 ;;
  esac
done
carregar_saidas || { echo "Não li os outputs do Terraform. Rode o deploy antes."; exit 1; }
BUCKET_JOBS=$(terraform -chdir="$INFRA" output -raw bucket_jobs)
mkdir -p "$EVID"

roda() {   # $1 = nome do job, $2 = relatório, $3 = JSON de argumentos
  local job="$1" rel="$2" argumentos="$3" run estado
  echo; echo ">> $job  $argumentos"
  # O Glue ainda conta o run anterior por alguns segundos depois do SUCCEEDED
  # (ConcurrentRunsExceededException): espera e tenta de novo, até ~2 min.
  local tentativa erro errf; errf=$(mktemp)
  for tentativa in 1 2 3 4 5 6; do
    if run=$(aws glue start-job-run --region "$REGIAO" --job-name "$job" --arguments "$argumentos" --query JobRunId --output text 2>"$errf"); then
      break
    fi
    erro=$(cat "$errf")
    [[ "$erro" == *ConcurrentRunsExceeded* && $tentativa -lt 6 ]] || { echo "$erro" >&2; exit 1; }
    echo "$(date +%H:%M:%S)  run anterior ainda contando como ativo; nova tentativa em 20 s"
    sleep 20
  done
  rm -f "$errf"
  while true; do
    estado=$(aws glue get-job-run --region "$REGIAO" --job-name "$job" --run-id "$run" --query JobRun.JobRunState --output text)
    echo "$(date +%H:%M:%S)  $estado"
    case "$estado" in
      SUCCEEDED) break ;;
      FAILED|STOPPED|TIMEOUT|ERROR)
        aws glue get-job-run --region "$REGIAO" --job-name "$job" --run-id "$run" --query JobRun.ErrorMessage --output text >&2
        exit 1 ;;
    esac
    sleep 20
  done
  local saida="$EVID/relatorio_${rel}_$(date -u +%Y%m%dT%H%M%SZ).json"
  aws s3 cp "s3://$BUCKET_JOBS/relatorios/$rel.json" "$saida" --region "$REGIAO" --only-show-errors
  cat "$saida"; echo "(guardado em ${saida#$RAIZ/})"
}

if [[ " $QUAIS " == *" trusted "* ]]; then
  roda "$JOB_TRUSTED" trusted_votos "$(jq -nc --arg a "$ANOS" --arg f "$FILTRO" '{"--ANOS": $a, "--FILTRO": $f}')"
fi
if [[ " $QUAIS " == *" refined "* ]]; then
  # A refined é por eleição: recalcula as eleições do run inteiras, sem filtro de partição.
  roda "$JOB_REFINED" refined_votos "$(jq -nc --arg a "$ANOS" '{"--ANOS": $a, "--FILTRO": "nenhum"}')"
fi
