#!/usr/bin/env bash
# ----------------------------------------------------------------------------
# Funções compartilhadas por verifica.sh e pelos scripts de parte-1/ e parte-2/
# (consultas/executar.sh, scripts/*.sh).
# Dependências: aws CLI v2, jq, terraform, awk.
#
# PARTE escolhe a stack: parte-2 (padrão, a entrega atual) ou parte-1 (os
# scripts de parte-1/ exportam PARTE=parte-1 antes de carregar este arquivo).
# ----------------------------------------------------------------------------
RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PARTE="${PARTE:-parte-2}"
[[ -d "$RAIZ/$PARTE/infra" ]] || { echo "PARTE inválida: '$PARTE' (esperado parte-1 ou parte-2)" >&2; return 1 2>/dev/null || exit 1; }
INFRA="$RAIZ/$PARTE/infra"

# Região: fonte única é o parte-1/infra/terraform.tfvars, o mesmo arquivo que
# o Terraform usa. AWS_REGION/AWS_DEFAULT_REGION do terminal são IGNORADAS:
# um avaliador com sa-east-1 configurado não pode fazer o verifica.sh procurar
# os recursos numa região e o Terraform criá-los em outra.
REGIAO=$(sed -nE 's/^[[:space:]]*regiao[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$INFRA/terraform.tfvars" 2>/dev/null | head -n 1 || true)
REGIAO="${REGIAO:-us-east-1}"
# Sufixo de conta nos buckets: também vem do terraform.tfvars, para o bootstrap
# (stack separada, sem tfvars) criar o bucket de state com o mesmo padrão.
SUFIXO=$(sed -nE 's/^[[:space:]]*sufixo_conta_nos_buckets[[:space:]]*=[[:space:]]*(true|false).*/\1/p' "$INFRA/terraform.tfvars" 2>/dev/null | head -n 1 || true)
SUFIXO="${SUFIXO:-false}"
# Toda chamada do AWS CLI feita depois deste ponto usa a mesma região,
export AWS_REGION="$REGIAO" AWS_DEFAULT_REGION="$REGIAO"
# Evidências: as da Parte 1 ficam na raiz de evidencias/ (como foram entregues);
# as da Parte 2 em evidencias/parte-2/.
if [[ "$PARTE" == "parte-1" ]]; then EVID="$RAIZ/evidencias"; else EVID="$RAIZ/evidencias/$PARTE"; fi
GRUPO="g06"
PREFIXO="eda262-$GRUPO"

# Lê os outputs de contrato da stack (precisa de terraform init já feito em infra/).
# Parte 1: um database (DB). Parte 2: um database por camada; DB = o da trusted,
# usado como contexto padrão das consultas (que qualificam os nomes mesmo assim).
carregar_saidas() {
  local j
  j=$(terraform -chdir="$INFRA" output -json 2>/dev/null) || return 1
  WG=$(jq -r '.workgroup_name.value // empty' <<<"$j")
  DB_RAW=$(jq -r '.database_raw.value // empty' <<<"$j")
  DB_TRUSTED=$(jq -r '.database_trusted.value // empty' <<<"$j")
  DB_REFINED=$(jq -r '.database_refined.value // empty' <<<"$j")
  DB=$(jq -r '.database_name.value // .database_trusted.value // empty' <<<"$j")
  TB_TRUSTED=$(jq -r '.tabela_trusted.value // empty' <<<"$j")
  TB_REFINED=$(jq -r '.tabela_refined.value // empty' <<<"$j")
  BUCKET_RAW=$(jq -r '.bucket_raw.value // empty' <<<"$j")
  BUCKET_TRUSTED=$(jq -r '.bucket_trusted.value // empty' <<<"$j")
  BUCKET_REFINED=$(jq -r '.bucket_refined.value // empty' <<<"$j")
  BUCKET_RES=$(jq -r '.bucket_resultados.value // empty' <<<"$j")
  TETO=$(jq -r '.teto_bytes.value // empty' <<<"$j")
  JOB_TRUSTED=$(jq -r '.job_trusted.value // empty' <<<"$j")
  JOB_REFINED=$(jq -r '.job_refined.value // empty' <<<"$j")
  PAPEL_PAINEL=$(jq -r '.papel_painel.value // empty' <<<"$j")
  PAPEL_ANALISTA=$(jq -r '.papel_analista.value // empty' <<<"$j")
  META_PERGUNTA=$(jq -r '.meta_bytes_pergunta.value // empty' <<<"$j")
  META_RECORTE=$(jq -r '.meta_bytes_recorte.value // empty' <<<"$j")
  CHAVES_TRUSTED=$(jq -r '(.chaves_particao_trusted.value // []) | join(",")' <<<"$j")
  [[ -n "$WG" && -n "$DB" ]]
}

# Custo do Athena: US$ 5 por TB varrido, arredondado para cima ao MB,
# mínimo de 10 MB por consulta. Consulta sem varrimento (erro) não cobra.
athena_custo() {
  awk -v b="$1" 'BEGIN {
    if (b <= 0) { printf "0 0.00000000\n"; exit }
    mb = int((b + 1048575) / 1048576); if (mb < 10) mb = 10
    printf "%d %.8f\n", mb, mb * 1048576 / 1099511627776 * 5
  }'
}

# Lê um .sql e tira o ";" final (o Athena aceita um comando por execução).
sql_de_arquivo() {
  sed -e 's/[[:space:]]*;[[:space:]]*$//' "$1"
}

# athena_executar <sql> <workgroup> <database> [output_location]
# Define: ATH_QID ATH_ESTADO ATH_MOTIVO ATH_BYTES ATH_MS ATH_MB_COBRADOS ATH_CUSTO_USD
athena_executar() {
  local sql="$1" wg="$2" db="$3" out="${4:-}" j
  local args=(athena start-query-execution --region "$REGIAO" --work-group "$wg"
              --query-execution-context "Database=$db" --query-string "$sql"
              --output text --query QueryExecutionId)
  [[ -n "$out" ]] && args+=(--result-configuration "OutputLocation=$out")
  ATH_QID=$(aws "${args[@]}") || { ATH_ESTADO="ERRO_AO_SUBMETER"; ATH_BYTES=0; return 1; }
  while :; do
    j=$(aws athena get-query-execution --region "$REGIAO" --query-execution-id "$ATH_QID" --output json)
    ATH_ESTADO=$(jq -r '.QueryExecution.Status.State' <<<"$j")
    case "$ATH_ESTADO" in QUEUED|RUNNING) sleep 2 ;; *) break ;; esac
  done
  ATH_MOTIVO=$(jq -r '.QueryExecution.Status.StateChangeReason // ""' <<<"$j")
  ATH_BYTES=$(jq -r '.QueryExecution.Statistics.DataScannedInBytes // 0' <<<"$j")
  ATH_MS=$(jq -r '.QueryExecution.Statistics.EngineExecutionTimeInMillis // 0' <<<"$j")
  read -r ATH_MB_COBRADOS ATH_CUSTO_USD < <(athena_custo "$ATH_BYTES")
}

# Resultado da última consulta como TSV (com cabeçalho).
athena_resultado_tsv() {
  aws athena get-query-results --region "$REGIAO" --query-execution-id "$ATH_QID" --output json \
    | jq -r '.ResultSet.Rows[] | [.Data[] | (.VarCharValue // "")] | @tsv'
}

# Registra a medição em evidencias/custos.csv (histórico de custo por consulta).
registrar_custo() {
  local rotulo="$1" wg="$2"
  mkdir -p "$EVID"
  local arq="$EVID/custos.csv"
  [[ -f "$arq" ]] || echo "data_hora_utc,consulta,workgroup,estado,bytes_varridos,mb_cobrados,custo_usd,tempo_ms,query_execution_id" > "$arq"
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ),$rotulo,$wg,$ATH_ESTADO,$ATH_BYTES,$ATH_MB_COBRADOS,$ATH_CUSTO_USD,$ATH_MS,$ATH_QID" >> "$arq"
}

fmt_bytes() { awk -v b="$1" 'BEGIN { printf "%d bytes (%.2f MB)", b, b/1048576 }'; }