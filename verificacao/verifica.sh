#!/usr/bin/env bash
# ============================================================================
# verifica.sh — script de aceite da PARTE 2 (AV2) · grupo g06
# (o da Parte 1 continua em verificacao/verifica_parte-1.sh)
#
# Roda na conta de quem avalia e imprime [PASSA]/[FALHA] por critério.
#   ./verificacao/verifica.sh                 # depois do deploy (roda o job trusted 3x: ~8 min)
#   ./verificacao/verifica.sh --pos-destroy   # depois do destroy: nada pode sobrar
#
# A saída também é gravada em evidencias/parte-2/verifica_<modo>_<data>.txt
# ============================================================================
set -uo pipefail
export PARTE=parte-2
source "$(cd "$(dirname "$0")" && pwd)/lib_athena.sh"

MODO="${1:-}"
mkdir -p "$EVID"
SAIDA="$EVID/verifica_$([[ "$MODO" == "--pos-destroy" ]] && echo pos-destroy || echo deploy)_$(date -u +%Y%m%dT%H%M%SZ).txt"
exec > >(tee "$SAIDA") 2>&1

PASSOU=0; FALHOU=0
passa() { echo "[PASSA] [$1] $2"; PASSOU=$((PASSOU + 1)); }
falha() { echo "[FALHA] [$1] $2"; FALHOU=$((FALHOU + 1)); }
info()  { echo "        $*"; }

for bin in aws jq terraform awk python3; do
  command -v "$bin" >/dev/null || { echo "dependência ausente: $bin"; exit 1; }
done
CONTA=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) \
  || { echo "Sem credenciais AWS válidas."; exit 1; }
echo "== verifica.sh · Parte 2 · $PREFIXO · conta $CONTA · região $REGIAO · $(date -u +%FT%TZ)"
echo

DB_PREFIXO="${PREFIXO//-/_}"
tem_tags() { # recebe JSON com as tags normalizadas em {chave: valor}
  jq -e --arg g "$GRUPO" '.turma == "eda262" and .grupo == $g and .projeto == "engenharia-de-dados"' >/dev/null
}
tags_lista() { jq '.Tags // .TagSet | map({key: .Key, value: .Value}) | from_entries'; }

# ============================================================================
if [[ "$MODO" == "--pos-destroy" ]]; then
# ============================================================================
  sobras=$(aws s3api list-buckets --query "Buckets[?starts_with(Name, '$PREFIXO-')].Name" --output text)
  [[ -z "$sobras" || "$sobras" == "None" ]] && passa P1 "nenhum bucket $PREFIXO-* na conta" \
                                            || falha P1 "buckets órfãos: $sobras"

  sobra_db=""
  for c in raw trusted refined; do
    aws glue get-database --name "${DB_PREFIXO}_$c" >/dev/null 2>&1 && sobra_db="$sobra_db ${DB_PREFIXO}_$c"
  done
  [[ -z "$sobra_db" ]] && passa P2 "nenhum database ${DB_PREFIXO}_{raw,trusted,refined}" || falha P2 "databases órfãos:$sobra_db"

  aws athena get-work-group --work-group "$PREFIXO-wg" >/dev/null 2>&1 \
    && falha P3 "workgroup $PREFIXO-wg ainda existe" || passa P3 "workgroup $PREFIXO-wg não existe"

  aws dynamodb describe-table --table-name "$PREFIXO-tflock" >/dev/null 2>&1 \
    && falha P4 "tabela de lock $PREFIXO-tflock ainda existe (rodou o destroy do bootstrap?)" \
    || passa P4 "tabela de lock $PREFIXO-tflock não existe"

  jobs=$(aws glue list-jobs --query "JobNames[?starts_with(@, '$PREFIXO-')]" --output text 2>/dev/null)
  [[ -z "$jobs" || "$jobs" == "None" ]] && passa P5 "nenhum job Glue $PREFIXO-*" || falha P5 "jobs órfãos: $jobs"

  papeis=$(aws iam list-roles --query "Roles[?starts_with(RoleName, '$PREFIXO-')].RoleName" --output text 2>/dev/null)
  politicas=$(aws iam list-policies --scope Local --query "Policies[?starts_with(PolicyName, '$PREFIXO-')].PolicyName" --output text 2>/dev/null)
  [[ ( -z "$papeis" || "$papeis" == "None" ) && ( -z "$politicas" || "$politicas" == "None" ) ]] \
    && passa P6 "nenhum papel ou política IAM $PREFIXO-*" || falha P6 "IAM órfão: $papeis $politicas"

  reg=$(aws lakeformation list-resources --query "ResourceInfoList[?contains(ResourceArn, '$PREFIXO-')].ResourceArn" --output text 2>/dev/null)
  [[ -z "$reg" || "$reg" == "None" ]] && passa P7 "nenhum local $PREFIXO-* registrado no Lake Formation" \
                                      || falha P7 "registros órfãos no Lake Formation: $reg"

  logs=$(aws logs describe-log-groups --log-group-name-prefix "/aws-glue/jobs/$PREFIXO" --query 'logGroups[].logGroupName' --output text 2>/dev/null)
  [[ -z "$logs" || "$logs" == "None" ]] && passa P9 "nenhum grupo de log /aws-glue/jobs/$PREFIXO/*" \
                                        || falha P9 "grupos de log órfãos: $logs"

  # A API de tags é eventualmente consistente: um recurso recém-apagado pode
  # aparecer por alguns minutos. Por isso tentamos algumas vezes.
  for tentativa in 1 2 3; do
    arns=$(aws resourcegroupstaggingapi get-resources \
            --tag-filters "Key=grupo,Values=$GRUPO" "Key=turma,Values=eda262" \
            --query 'ResourceTagMappingList[].ResourceARN' --output text 2>/dev/null)
    [[ -z "$arns" || "$arns" == "None" ]] && break
    [[ $tentativa -lt 3 ]] && sleep 20
  done
  [[ -z "$arns" || "$arns" == "None" ]] && passa P8 "nenhum recurso com as tags turma=eda262, grupo=$GRUPO" \
                                        || falha P8 "recursos com as tags do grupo: $arns"
else
# ============================================================================
  # [0] Eliminatório: schema declarado (nenhum Crawler) e trusted/refined em Parquet particionado
  if grep -rqE 'aws_glue_crawler|AWS::Glue::Crawler|create-crawler' "$RAIZ/parte-2" --include='*.tf' --include='*.json' --include='*.sh' --include='*.py'; then
    falha 0 "existe Crawler no código — ELIMINATÓRIO"; echo; echo "Resultado: ELIMINADO"; exit 1
  fi
  crawlers=$(aws glue list-crawlers --query "CrawlerNames[?starts_with(@, '$PREFIXO')]" --output text 2>/dev/null)
  [[ -n "$crawlers" ]] && { falha 0 "Crawler na conta: $crawlers — ELIMINATÓRIO"; exit 1; }

  if ! carregar_saidas; then
    falha 0 "não consegui ler os outputs do Terraform em parte-2/infra (deploy feito? terraform init rodado?)"
    echo; echo "Resultado: $PASSOU PASSA · $FALHOU FALHA"; exit 1
  fi
  BUCKET_JOBS=$(terraform -chdir="$INFRA" output -raw bucket_jobs 2>/dev/null)
  tabela_json() { aws glue get-table --database-name "$1" --name "$2" --output json 2>/dev/null || echo '{}'; }
  T_TRU=$(tabela_json "$DB_TRUSTED" "$TB_TRUSTED"); T_REF=$(tabela_json "$DB_REFINED" "$TB_REFINED")
  serde() { jq -r '.Table.StorageDescriptor.SerdeInfo.SerializationLibrary // "" | split(".") | last' <<<"$1"; }
  pkeys() { jq -r '[.Table.PartitionKeys // [] | .[].Name] | join(",")' <<<"$1"; }
  if [[ "$(serde "$T_TRU")" == "ParquetHiveSerDe" && "$(serde "$T_REF")" == "ParquetHiveSerDe" \
        && -n "$(pkeys "$T_TRU")" && -n "$(pkeys "$T_REF")" ]]; then
    passa 0 "nenhum Crawler; trusted ($(pkeys "$T_TRU")) e refined ($(pkeys "$T_REF")) em Parquet particionado"
  else
    falha 0 "trusted/refined não estão em Parquet particionado — ELIMINATÓRIO"
    info "trusted: $(serde "$T_TRU") [$(pkeys "$T_TRU")]  refined: $(serde "$T_REF") [$(pkeys "$T_REF")]"
    echo; echo "Resultado: ELIMINADO"; exit 1
  fi

  # [1] Módulo + backend remoto (S3 + DynamoDB) + workspace
  ok=1
  grep -qE '^module "lake"' "$INFRA/main.tf"                   || { ok=0; info "sem module \"lake\" em infra/main.tf"; }
  [[ -z "$(grep -lE '^resource ' "$INFRA"/*.tf 2>/dev/null)" ]] || { ok=0; info "há resource solto na raiz (deveria estar no módulo)"; }
  grep -qE 'backend "s3"' "$INFRA/versions.tf"                 || { ok=0; info "sem backend \"s3\""; }
  tipo=$(jq -r '.backend.type // ""' "$INFRA/.terraform/terraform.tfstate" 2>/dev/null)
  lock=$(jq -r '.backend.config.dynamodb_table // ""' "$INFRA/.terraform/terraform.tfstate" 2>/dev/null)
  [[ "$tipo" == "s3" && -n "$lock" ]]                          || { ok=0; info "backend inicializado: '$tipo', lock: '$lock'"; }
  ws=$(terraform -chdir="$INFRA" workspace show 2>/dev/null)
  [[ -n "$ws" && "$ws" != "default" ]]                         || { ok=0; info "workspace em uso: '$ws' (esperado um workspace nomeado)"; }
  ls "$INFRA"/terraform.tfstate >/dev/null 2>&1                && { ok=0; info "há terraform.tfstate LOCAL em infra/"; }
  [[ $ok -eq 1 ]] && passa 1 "módulo lake + backend s3 com lock DynamoDB ($lock) + workspace '$ws'" \
                  || falha 1 "módulo/backend/workspace incompletos"

  # [2] Nomenclatura e as 3 tags obrigatórias em tudo o que a stack cria
  ok=1; n=0
  for b in "$BUCKET_RAW" "$BUCKET_TRUSTED" "$BUCKET_REFINED" "$BUCKET_RES" "$BUCKET_JOBS"; do
    n=$((n + 1))
    [[ "$b" == "$PREFIXO-"* ]] || { ok=0; info "bucket fora do padrão: $b"; }
    aws s3api get-bucket-tagging --bucket "$b" --output json 2>/dev/null | tags_lista | tem_tags || { ok=0; info "bucket sem tags obrigatórias: $b"; }
  done
  for d in "$DB_RAW" "$DB_TRUSTED" "$DB_REFINED"; do
    n=$((n + 1))
    aws glue get-tags --resource-arn "arn:aws:glue:$REGIAO:$CONTA:database/$d" --output json 2>/dev/null \
      | jq '.Tags' | tem_tags || { ok=0; info "database ausente ou sem tags: $d"; }
  done
  for j in "$JOB_TRUSTED" "$JOB_REFINED"; do
    n=$((n + 1))
    [[ "$j" == "$PREFIXO-"* ]] || { ok=0; info "job fora do padrão: $j"; }
    aws glue get-tags --resource-arn "arn:aws:glue:$REGIAO:$CONTA:job/$j" --output json 2>/dev/null \
      | jq '.Tags' | tem_tags || { ok=0; info "job ausente ou sem tags: $j"; }
  done
  for p in glue-job lakeformation painel analista; do
    n=$((n + 1))
    aws iam list-role-tags --role-name "$PREFIXO-$p" --output json 2>/dev/null | tags_lista | tem_tags \
      || { ok=0; info "papel IAM ausente ou sem tags: $PREFIXO-$p"; }
  done
  n=$((n + 1))
  aws athena list-tags-for-resource --resource-arn "arn:aws:athena:$REGIAO:$CONTA:workgroup/$WG" --output json 2>/dev/null \
    | tags_lista | tem_tags || { ok=0; info "workgroup $WG ausente ou sem tags"; }
  n=$((n + 1))
  arn_lock=$(aws dynamodb describe-table --table-name "$PREFIXO-tflock" --query Table.TableArn --output text 2>/dev/null)
  aws dynamodb list-tags-of-resource --resource-arn "$arn_lock" --output json 2>/dev/null \
    | tags_lista | tem_tags || { ok=0; info "tabela de lock ausente ou sem tags"; }
  for g in output error logs-v2; do   # logs dos jobs: grupos nossos, não os /aws-glue/jobs/* da conta
    n=$((n + 1))
    aws logs list-tags-for-resource --resource-arn "arn:aws:logs:$REGIAO:$CONTA:log-group:/aws-glue/jobs/$PREFIXO/$g" --output json 2>/dev/null \
      | jq '.tags' | tem_tags || { ok=0; info "grupo de log ausente ou sem tags: /aws-glue/jobs/$PREFIXO/$g"; }
  done
  [[ $ok -eq 1 ]] && passa 2 "$n recursos (5 buckets, 3 databases, 2 jobs, 4 papéis, workgroup, lock, 3 grupos de log): prefixo $PREFIXO- e tags turma/grupo/projeto" \
                  || falha 2 "nomenclatura ou tags obrigatórias"

  # [3] Schema declarado: raw por eleição; trusted tipada com grão e chave; refined com contrato
  ncol=$(jq '(.Table.StorageDescriptor.Columns // []) + (.Table.PartitionKeys // []) | length' <<<"$T_TRU")
  ntip=$(jq '[(.Table.StorageDescriptor.Columns // []) + (.Table.PartitionKeys // []) | .[] | select(.Type != "string")] | length' <<<"$T_TRU")
  grao=$(jq -r '.Table.Parameters.grao // ""' <<<"$T_TRU")
  chave=$(jq -r '.Table.Parameters.chave_primaria // ""' <<<"$T_TRU")
  nraw=$(aws glue get-tables --database-name "$DB_RAW" --query 'length(TableList)' --output text 2>/dev/null)
  contrato=$(jq -r '[(.Table.Description // "" | length), (.Table.Parameters.dono // ""),
             ([.Table.StorageDescriptor.Columns[]?, .Table.PartitionKeys[]? | select((.Comment // "") == "") | .Name] | join(","))] | @tsv' <<<"$T_REF")
  IFS=$'\t' read -r c_desc c_dono c_sem <<<"$contrato"
  if [[ "$ncol" -eq 15 && "$ntip" -ge 5 && -n "$grao" && -n "$chave" && "${nraw:-0}" -ge 2 \
        && "${c_desc:-0}" -ge 40 && -n "$c_dono" && -z "$c_sem" ]]; then
    passa 3 "trusted com $ncol colunas ($ntip tipadas), grão e chave declarados; $nraw tabelas raw; contrato da refined (descrição de $c_desc caracteres, dono '$c_dono', toda coluna comentada)"
  else
    falha 3 "schema: trusted colunas=$ncol tipadas=$ntip grão='${grao:0:20}' chave='${chave:0:20}' raw=$nraw · refined descrição=$c_desc dono='$c_dono' sem comentário='$c_sem'"
  fi

  # [4] O grão vale nos dados: chave única, sem nulo, sem voto negativo
  athena_executar "$(sql_de_arquivo "$RAIZ/parte-2/consultas/04_qualidade_grao.sql")" "$WG" "$DB"
  registrar_custo "04_qualidade_grao" "$WG"
  if [[ "$ATH_ESTADO" == "SUCCEEDED" ]]; then
    read -r linhas distintas repetidas nulas negativos < <(athena_resultado_tsv | sed -n 2p)
    if [[ "$linhas" -gt 0 && "$linhas" == "$distintas" && "$repetidas" == 0 && "$nulas" == 0 && "$negativos" == 0 ]]; then
      passa 4 "grão respeitado na trusted Parquet: $linhas linhas = $distintas chaves distintas, 0 repetidas, 0 nulas"
    else
      falha 4 "grão violado: linhas=$linhas distintas=$distintas repetidas=$repetidas nulas=$nulas negativos=$negativos"
    fi
  else
    falha 4 "consulta de grão: $ATH_ESTADO $ATH_MOTIVO"
  fi

  # [5] Reconciliação com o resultado oficial do TSE (Presidente, 2º turno)
  sql="SELECT ano_eleicao, nr_candidato, SUM(qt_votos_validos) FROM $DB_TRUSTED.$TB_TRUSTED
       WHERE cd_cargo = 1 AND nr_turno = 2 GROUP BY 1, 2 ORDER BY 1, 2"
  athena_executar "$sql" "$WG" "$DB"; registrar_custo "reconciliacao_presidente_2t" "$WG"
  esperado=$'2018\t13\t47040906\n2018\t17\t57797847\n2022\t13\t60345999\n2022\t22\t58206354'
  obtido=$(athena_resultado_tsv 2>/dev/null | tail -n +2)
  if [[ "$ATH_ESTADO" == "SUCCEEDED" && "$obtido" == "$esperado" ]]; then
    passa 5 "votos válidos do 2º turno batem com o TSE, voto a voto (2018 e 2022)"
  else
    falha 5 "reconciliação com o TSE não bate ($ATH_ESTADO)"; info "esperado: ${esperado//$'\n'/ | }"; info "obtido  : ${obtido//$'\n'/ | }"
  fi

  # [6] A pergunta de negócio respondida na refined, dentro da meta, igual à Parte 1
  athena_executar "$(sql_de_arquivo "$RAIZ/parte-2/consultas/01_pergunta_votos_validos_por_regiao.sql")" "$WG" "$DB"
  registrar_custo "01_pergunta_votos_validos_por_regiao" "$WG"
  CUSTO_PERGUNTA="$ATH_BYTES"
  if [[ "$ATH_ESTADO" == "SUCCEEDED" ]]; then
    res="$EVID/resultado_01_pergunta_votos_validos_por_regiao.tsv"
    athena_resultado_tsv > "$res"
    n=$(($(wc -l < "$res") - 1))
    igual="diferente"; cmp -s "$res" "$RAIZ/evidencias/resultado_01_pergunta_votos_validos_por_regiao.tsv" && igual="idêntica"
    if [[ $n -gt 0 && "$igual" == "idêntica" && "$ATH_BYTES" -le "${META_PERGUNTA:-0}" ]]; then
      passa 6 "pergunta respondida na refined: $n linhas, idêntica à da Parte 1; varreu $ATH_BYTES bytes, meta $META_PERGUNTA"
    else
      falha 6 "pergunta: $n linhas, resposta $igual à da Parte 1, varreu $ATH_BYTES bytes, meta ${META_PERGUNTA:-?}"
    fi
    info "cobrado ${ATH_MB_COBRADOS} MB · US\$ $ATH_CUSTO_USD · ${ATH_MS} ms"
  else
    falha 6 "pergunta: $ATH_ESTADO $ATH_MOTIVO"
  fi

  # [7] O recorte Presidente 2º turno, na trusted, dentro da meta (poda de partição)
  athena_executar "$(sql_de_arquivo "$RAIZ/parte-2/consultas/02_presidente_2t_por_regiao.sql")" "$WG" "$DB"
  registrar_custo "02_presidente_2t_por_regiao" "$WG"
  if [[ "$ATH_ESTADO" == "SUCCEEDED" ]]; then
    athena_resultado_tsv > "$EVID/resultado_02_presidente_2t_por_regiao.tsv"
    n=$(($(wc -l < "$EVID/resultado_02_presidente_2t_por_regiao.tsv") - 1))
    if [[ $n -eq 12 && "$ATH_BYTES" -le "${META_RECORTE:-0}" ]]; then
      passa 7 "recorte na trusted particionada ($CHAVES_TRUSTED): $n linhas, varreu $ATH_BYTES bytes, meta $META_RECORTE"
    else
      falha 7 "recorte: $n linhas (esperado 12), varreu $ATH_BYTES bytes, meta ${META_RECORTE:-?}"
    fi
  else
    falha 7 "recorte: $ATH_ESTADO $ATH_MOTIVO"
  fi

  # [8] O teto mata a varredura larga da raw e deixa passar a pergunta
  athena_executar "$(sql_de_arquivo "$RAIZ/parte-2/consultas/03_mesma_pergunta_na_raw.sql")" "$WG" "$DB"
  registrar_custo "03_mesma_pergunta_na_raw" "$WG"
  if [[ "$ATH_ESTADO" != "SUCCEEDED" && "$ATH_MOTIVO" == *[Ll]imit* && "${CUSTO_PERGUNTA:-0}" -gt 0 && "$CUSTO_PERGUNTA" -lt "$TETO" ]]; then
    passa 8 "teto de $(fmt_bytes "$TETO"): raw morreu ($ATH_ESTADO), a pergunta passou com $(fmt_bytes "$CUSTO_PERGUNTA")"
  else
    falha 8 "teto não separou raw da pergunta: raw=$ATH_ESTADO ($ATH_MOTIVO), pergunta=${CUSTO_PERGUNTA:-?}, teto=$TETO"
  fi

  # --- fotografia da trusted: linhas, soma de votos e os arquivos Parquet ---
  foto_tabela() {
    athena_executar "SELECT count(*), sum(qt_votos_validos) FROM $DB_TRUSTED.$TB_TRUSTED" "$WG" "$DB" >/dev/null
    athena_resultado_tsv | sed -n 2p | tr '\t' ' '
  }
  foto_arquivos() {  # chave<TAB>LastModified, um por arquivo Parquet
    aws s3api list-objects-v2 --bucket "$BUCKET_TRUSTED" --prefix "votos_validos_zona/" --output json \
      | jq -r '.Contents[]? | select(.Key | endswith(".parquet")) | [.Key, .LastModified] | @tsv' | sort
  }
  RODAR="$RAIZ/parte-2/scripts/rodar-jobs.sh"

  # [9] Idempotência: rodar a ingestão de novo não muda nada
  read -r l1 s1 <<<"$(foto_tabela)"; a1=$(foto_arquivos | wc -l | tr -d ' ')
  info "rodando o job trusted de novo, carga completa (~3 min)…"
  if "$RODAR" trusted ANOS=todos > "$EVID/verifica_run_idempotencia.log" 2>&1; then
    read -r l2 s2 <<<"$(foto_tabela)"; a2=$(foto_arquivos | wc -l | tr -d ' ')
    if [[ -n "$l1" && "$l1" == "$l2" && "$s1" == "$s2" && "$a1" == "$a2" ]]; then
      passa 9 "rodar de novo não duplicou: $l1 linhas, $s1 votos e $a1 arquivos Parquet, antes e depois"
    else
      falha 9 "antes: $l1 linhas, $s1 votos, $a1 arquivos; depois: $l2 linhas, $s2 votos, $a2 arquivos"
    fi
  else
    falha 9 "o job falhou na reexecução (veja ${EVID#$RAIZ/}/verifica_run_idempotencia.log)"
  fi

  # [10] Backfill de uma partição, nos dois cenários do DECISOES.md:
  #   A) backfill histórico: ANOS=2018 reescreve só as pastas de 2018;
  #   B) reprocessamento pontual: 2022 / 2º turno / Presidente reescreve só
  #      ano_eleicao=2022/nr_turno=2/cd_cargo=1.
  # Em cada um: só a(s) pasta(s) do alvo têm LastModified novo, todas as outras
  # ficam intocadas, e linhas e soma de votos da tabela não mudam.
  backfill() {  # backfill <rótulo> <prefixo do alvo> <args do rodar-jobs...>  ->  "ok <msg>" | "falha <msg>"
    local rotulo="$1" alvo="$2"; shift 2
    local antes depois l1 s1 l2 s2 novos fora intactos outros
    antes=$(foto_arquivos); read -r l1 s1 <<<"$(foto_tabela)"
    if ! "$RODAR" trusted "$@" > "$EVID/verifica_run_backfill_${rotulo}.log" 2>&1; then
      echo "falha $rotulo: o job falhou (veja ${EVID#$RAIZ/}/verifica_run_backfill_${rotulo}.log)"; return
    fi
    depois=$(foto_arquivos); read -r l2 s2 <<<"$(foto_tabela)"
    read -r novos fora intactos outros <<<"$(python3 - "$antes" "$depois" "$alvo" <<'PY'
import sys
antes = dict(l.split("\t") for l in sys.argv[1].splitlines() if l)
depois = dict(l.split("\t") for l in sys.argv[2].splitlines() if l)
alvo = "votos_validos_zona/" + sys.argv[3]
novos = [k for k, t in depois.items() if antes.get(k) != t]
fora = [k for k in novos if not k.startswith(alvo)]
outros = [k for k in antes if not k.startswith(alvo)]
intactos = [k for k in outros if depois.get(k) == antes[k]]
print(len(novos), len(fora), len(intactos), len(outros))
PY
)"
    if [[ "$novos" -gt 0 && "$fora" -eq 0 && "$intactos" -eq "$outros" && -n "$l1" && "$l1" == "$l2" && "$s1" == "$s2" ]]; then
      echo "ok $rotulo: $novos arquivo(s) reescrito(s), todos em $alvo; $intactos/$outros dos outros intocados"
    else
      echo "falha $rotulo: $novos reescritos ($fora fora de $alvo); outros intocados $intactos/$outros; linhas $l1->$l2, votos $s1->$s2"
    fi
  }
  info "backfill A: eleição de 2018 (~3 min)…"
  r_a=$(backfill 2018 "ano_eleicao=2018/" ANOS=2018)
  info "backfill B: 2022 / 2º turno / Presidente (~3 min)…"
  r_b=$(backfill 2022-t2-presidente "ano_eleicao=2022/nr_turno=2/cd_cargo=1/" ANOS=2022 FILTRO=nr_turno=2,cd_cargo=1)
  read -r l_fim s_fim <<<"$(foto_tabela)"
  if [[ "$r_a" == ok* && "$r_b" == ok* ]]; then
    passa 10 "${r_a#ok } | ${r_b#ok } | tabela com $l_fim linhas e $s_fim votos, como antes"
  else
    falha 10 "${r_a} | ${r_b}"
  fi

  # [11] Lake Formation: permissão por camada, perguntada como cada perfil
  como() {  # como <papel_arn> <SQL>  ->  imprime a 1ª linha do resultado ou RECUSADO
    local cred ak sk st
    cred=$(aws sts assume-role --role-arn "$1" --role-session-name "verifica-g06" --duration-seconds 900 \
      --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text 2>/dev/null) || { echo "RECUSADO"; return; }
    read -r ak sk st <<<"$cred"
    ( export AWS_ACCESS_KEY_ID="$ak" AWS_SECRET_ACCESS_KEY="$sk" AWS_SESSION_TOKEN="$st"; unset AWS_PROFILE
      athena_executar "$2" "$WG" "$DB_REFINED" >/dev/null 2>&1
      if [[ "$ATH_ESTADO" == "SUCCEEDED" ]]; then athena_resultado_tsv | sed -n 2p; else echo "RECUSADO"; fi )
  }
  como_s3() {  # como_s3 <papel_arn> <bucket>  ->  leu | RECUSADO
    local cred ak sk st
    cred=$(aws sts assume-role --role-arn "$1" --role-session-name "verifica-g06" --duration-seconds 900 \
      --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text 2>/dev/null) || { echo "RECUSADO"; return; }
    read -r ak sk st <<<"$cred"
    ( export AWS_ACCESS_KEY_ID="$ak" AWS_SECRET_ACCESS_KEY="$sk" AWS_SESSION_TOKEN="$st"; unset AWS_PROFILE
      aws s3 ls "s3://$2/" >/dev/null 2>&1 && echo "leu" || echo "RECUSADO" )
  }
  Q_REF="SELECT sum(votos_validos) FROM $DB_REFINED.$TB_REFINED"
  Q_TRU="SELECT count(*) FROM $DB_TRUSTED.$TB_TRUSTED"
  Q_RAW="SELECT count(*) FROM $DB_RAW.raw_votacao_candidato_munzona_2022"
  p_ref=$(como "$PAPEL_PAINEL" "$Q_REF"); p_tru=$(como "$PAPEL_PAINEL" "$Q_TRU")
  p_raw=$(como "$PAPEL_PAINEL" "$Q_RAW"); p_s3=$(como_s3 "$PAPEL_PAINEL" "$BUCKET_REFINED")
  a_ref=$(como "$PAPEL_ANALISTA" "$Q_REF"); a_tru=$(como "$PAPEL_ANALISTA" "$Q_TRU")
  a_raw=$(como "$PAPEL_ANALISTA" "$Q_RAW"); a_s3=$(como_s3 "$PAPEL_ANALISTA" "$BUCKET_TRUSTED")
  if [[ "$p_ref" =~ ^[0-9]+$ && "$p_tru" == RECUSADO && "$p_raw" == RECUSADO && "$p_s3" == RECUSADO \
        && "$a_ref" == "$p_ref" && "$a_tru" =~ ^[0-9]+$ && "$a_raw" == RECUSADO && "$a_s3" == RECUSADO ]]; then
    passa 11 "Lake Formation por camada: painel lê a refined ($p_ref votos) e é recusado na trusted, na raw e no S3; analista lê trusted ($a_tru linhas) e refined, e é recusado na raw e no S3"
  else
    falha 11 "matriz de acesso: painel refined=$p_ref trusted=$p_tru raw=$p_raw s3=$p_s3 · analista refined=$a_ref trusted=$a_tru raw=$a_raw s3=$a_s3"
  fi

  # [12] Decisões fechadas: DECISOES.md com as cinco seções e nenhum valor provisório
  arq="$RAIZ/DECISOES.md"; ok=1
  for s in "Grão" "Chave" "Partição" "Formato" "Custo"; do
    grep -qiE "^#+ .*$s" "$arq" 2>/dev/null || { ok=0; info "seção ausente no DECISOES.md: $s"; }
  done
  pend=$(grep -c '«MEDIR' "$arq" 2>/dev/null); pend=${pend:-0}
  [[ "$pend" -eq 0 ]] || { ok=0; info "$pend número(s) ainda marcados «MEDIR…» no DECISOES.md"; }
  prov=$(grep -c 'PROVISÓRIO' "$INFRA/terraform.tfvars" 2>/dev/null); prov=${prov:-0}
  [[ "$prov" -eq 0 ]] || { ok=0; info "$prov valor(es) ainda «PROVISÓRIO» em parte-2/infra/terraform.tfvars"; }
  [[ $ok -eq 1 ]] && passa 12 "DECISOES.md com grão, chave, partição, formato e custo; nenhum valor provisório no terraform.tfvars" \
                  || falha 12 "decisões em aberto"
fi

echo
echo "Resultado: $PASSOU PASSA · $FALHOU FALHA"
echo "Evidência gravada em ${SAIDA#$RAIZ/}"
[[ $FALHOU -eq 0 ]]
