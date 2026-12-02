# trusted_votos.py — job Glue da Parte 2: raw (CSV do TSE) -> trusted (Parquet particionado).
#
# ENTRADA ....... s3://<BUCKET_RAW>/tse/votacao_candidato_munzona/ano_<A>/*.csv
#                 o recorte fiel do TSE (ISO-8859-1, ';', aspas), lido pela POSIÇÃO,
#                 com os nomes do contrato s3://<BUCKET_JOBS>/schemas/raw_..._<A>.json
#                 (o mesmo JSON que o Terraform usa para declarar a tabela raw).
# PROCESSAMENTO . as MESMAS regras da trusted da Parte 1 (parte-1/dados/preparar_dados.py,
#                 função agregar), na mesma ordem: votos válidos >= 0, ano, data de
#                 eleição geral, turno, UF, destinação "Válido", chave não nula;
#                 linhas idênticas descartadas; soma no grão da chave.
# SAÍDA ......... s3://<BUCKET_TRUSTED>/votos_validos_zona/<chaves>/part-*.snappy.parquet
#                 + s3://<BUCKET_JOBS>/relatorios/trusted_votos.json (conferência).
#
# Argumentos:
#   --CHAVES   chaves de partição, em ordem (DECISÃO de partição, vem do Terraform)
#   --ANOS     todos | 2018 | 2022 | 2018,2022   (quais eleições este run processa)
#   --FILTRO   nenhum | col=valor[,col=valor]   (reprocessa só uma partição; col tem
#              de ser chave de partição, senão a pasta seria trocada por um pedaço dela)
#
# IDEMPOTÊNCIA: overwrite com partitionOverwriteMode=dynamic troca só as pastas de
# partição que este run escreve. Rodar de novo regrava as mesmas pastas com o mesmo
# conteúdo; partições fora do recorte do run não são tocadas (é o backfill).
#
# A tabela NÃO é criada aqui: está declarada no Terraform, com partition projection.

import datetime as dt
import json
import sys

import boto3
from awsglue.context import GlueContext
from awsglue.utils import getResolvedOptions
from pyspark.context import SparkContext
from pyspark.sql import functions as F
from pyspark.sql import types as T

# --------------------------------------------------------------------------- #
# Constantes do domínio — copiadas de parte-1/dados/preparar_dados.py
# --------------------------------------------------------------------------- #
DATAS_GERAIS = {
    2018: {1: "2018-10-07", 2: "2018-10-28"},
    2022: {1: "2022-10-02", 2: "2022-10-30"},
}
CARGOS = {1: "PRESIDENTE", 3: "GOVERNADOR", 5: "SENADOR"}
REGIAO_POR_UF = {
    "AC": "N", "AM": "N", "AP": "N", "PA": "N", "RO": "N", "RR": "N", "TO": "N",
    "AL": "NE", "BA": "NE", "CE": "NE", "MA": "NE", "PB": "NE", "PE": "NE",
    "PI": "NE", "RN": "NE", "SE": "NE",
    "DF": "CO", "GO": "CO", "MS": "CO", "MT": "CO",
    "ES": "SE", "MG": "SE", "RJ": "SE", "SP": "SE",
    "PR": "S", "RS": "S", "SC": "S",
    "ZZ": "EX",
}
SENTINELAS = ["", "#NULO#", "#NULO", "#NE#", "#NE", "-1", "-3"]
OFICIAL_PRESIDENTE_2T = {
    2018: {17: 57_797_847, 13: 47_040_906},
    2022: {13: 60_345_999, 22: 58_206_354},
}
CHAVE = ["ano_eleicao", "nr_turno", "cd_cargo", "sg_uf", "cd_municipio", "nr_zona", "sq_candidato"]
# As 15 colunas da trusted, com o tipo EXATO declarado no catálogo (catalogo.tf):
# Parquet com tipo físico diferente do declarado quebra a leitura no Athena.
COLUNAS = [
    ("ano_eleicao", T.IntegerType()), ("nr_turno", T.IntegerType()), ("dt_eleicao", T.DateType()),
    ("cd_cargo", T.IntegerType()), ("ds_cargo", T.StringType()), ("regiao", T.StringType()),
    ("sg_uf", T.StringType()), ("cd_municipio", T.IntegerType()), ("nm_municipio", T.StringType()),
    ("nr_zona", T.IntegerType()), ("sq_candidato", T.LongType()), ("nr_candidato", T.IntegerType()),
    ("nm_urna_candidato", T.StringType()), ("sg_partido", T.StringType()),
    ("qt_votos_validos", T.LongType()),
]
PARTICIONAVEIS = {"ano_eleicao", "nr_turno", "cd_cargo"}
# Colunas da raw que as regras usam (as demais só entram na comparação de linha idêntica).
NECESSARIAS = {
    "ano_eleicao", "nr_turno", "dt_eleicao", "sg_uf", "cd_municipio", "nm_municipio", "nr_zona",
    "cd_cargo", "sq_candidato", "nr_candidato", "nm_urna_candidato", "sg_partido",
    "qt_votos_nominais", "nm_tipo_destinacao_votos", "qt_votos_nominais_validos",
}
DESTINO_PASTA = "votos_validos_zona"


# --------------------------------------------------------------------------- #
# limpar / para_int: a mesma semântica do preparar_dados.py
# --------------------------------------------------------------------------- #
def limpar(col):
    """strip; sentinela do TSE (comparada em maiúsculas) vira nulo."""
    v = F.trim(col)
    return F.when(v.isNull() | F.upper(v).isin(SENTINELAS), F.lit(None)).otherwise(v)


def para_int(col, tipo="long"):
    """Como int() do Python depois de limpar: só aceita [+-]dígitos; o resto vira nulo."""
    v = limpar(col)
    return F.when(v.rlike(r"^[+-]?[0-9]+$"), v.cast(tipo)).otherwise(F.lit(None).cast(tipo))


def mapa(d, chave_col):
    pares = []
    for k, v in d.items():
        pares += [F.lit(k), F.lit(v)]
    return F.create_map(*pares)[chave_col]


def parse_lista_anos(texto, disponiveis):
    if texto.strip() == "todos":
        return sorted(disponiveis)
    anos = sorted({int(a) for a in texto.split(",") if a.strip()})
    fora = [a for a in anos if a not in disponiveis]
    if fora:
        raise ValueError(f"--ANOS {fora} sem contrato de schema em schemas/ (disponíveis: {sorted(disponiveis)})")
    return anos


def parse_filtro(texto, chaves):
    if texto.strip() == "nenhum":
        return {}
    filtro = {}
    for parte in texto.split(","):
        col, _, val = parte.partition("=")
        col = col.strip()
        if col not in chaves:
            raise ValueError(
                f"--FILTRO em '{col}', que não é chave de partição ({chaves}): a pasta "
                "seria sobrescrita só com um pedaço dela. Filtre por uma chave de partição.")
        filtro[col] = int(val)
    return filtro


def main():
    args = getResolvedOptions(sys.argv, ["BUCKET_RAW", "BUCKET_TRUSTED", "BUCKET_JOBS", "CHAVES", "ANOS", "FILTRO"])
    chaves = [c.strip() for c in args["CHAVES"].split(",") if c.strip()]
    if not chaves or chaves[0] != "ano_eleicao" or not set(chaves) <= PARTICIONAVEIS:
        raise ValueError(f"--CHAVES inválido: {chaves}")
    destino = f"s3://{args['BUCKET_TRUSTED']}/{DESTINO_PASTA}/"
    s3 = boto3.client("s3")

    # Os contratos da raw: um JSON por eleição, o mesmo que declara a tabela raw.
    contratos = {}
    for obj in s3.list_objects_v2(Bucket=args["BUCKET_JOBS"], Prefix="schemas/").get("Contents", []):
        corpo = json.loads(s3.get_object(Bucket=args["BUCKET_JOBS"], Key=obj["Key"])["Body"].read())
        contratos[int(corpo["ano"])] = corpo["colunas"]
    anos = parse_lista_anos(args["ANOS"], set(contratos) & set(DATAS_GERAIS))
    filtro = parse_filtro(args["FILTRO"], chaves)

    sc = SparkContext.getOrCreate()
    spark = GlueContext(sc).spark_session
    spark.conf.set("spark.sql.session.timeZone", "UTC")
    spark.conf.set("spark.sql.sources.partitionColumnTypeInference.enabled", "false")
    # sobrescrever = trocar SÓ as partições que este run escreve, e não a tabela inteira
    spark.conf.set("spark.sql.sources.partitionOverwriteMode", "dynamic")

    # ------------------------------------------------------------------ 1. LER
    partes, lidas = [], {}
    for ano in anos:
        schema = T.StructType([T.StructField(c.lower(), T.StringType()) for c in contratos[ano]])
        df = (spark.read.schema(schema)
              .option("header", "true").option("enforceSchema", "true")  # posição, não nome
              .option("sep", ";").option("quote", '"').option("escape", '"')
              .option("encoding", "ISO-8859-1").option("mode", "PERMISSIVE")
              .csv(f"s3://{args['BUCKET_RAW']}/tse/votacao_candidato_munzona/ano_{ano}/"))
        df = df.withColumn("_ano_arquivo", F.lit(ano))
        lidas[ano] = df.count()
        # _linha = a linha inteira (todas as colunas, nulo marcado), para achar linha idêntica
        linha = F.concat_ws("\u0001", *[F.coalesce(F.col(c.lower()), F.lit("\u0000")) for c in contratos[ano]])
        partes.append(df.select("_ano_arquivo", *sorted(NECESSARIAS), linha.alias("_linha")))
    raw = partes[0]
    for p in partes[1:]:
        raw = raw.unionByName(p)

    # Linhas idênticas (todas as colunas) contam uma vez só, como o hash do preparar_dados.
    antes_dedup = raw.count()
    raw = raw.dropDuplicates(["_ano_arquivo", "_linha"]).drop("_linha")
    duplicadas = antes_dedup - raw.count()

    # ------------------------------------------------------------------ 2. REGRAS (mesma ordem)
    datas_validas_por_ano = {a: [f"{d[8:10]}/{d[5:7]}/{d[0:4]}" for d in t.values()] for a, t in DATAS_GERAIS.items()}

    votos = para_int(F.col("qt_votos_nominais_validos"))
    uf = F.upper(F.trim(F.col("sg_uf")))
    destinacao = F.upper(F.coalesce(limpar(F.col("nm_tipo_destinacao_votos")), F.lit("")))
    turno = para_int(F.col("nr_turno"), "int")
    data_ok = F.lit(False)
    for ano, lista in datas_validas_por_ano.items():
        data_ok = data_ok | ((F.col("_ano_arquivo") == ano) & F.trim(F.col("dt_eleicao")).isin(lista))

    motivo = (
        F.when(votos.isNull() | (votos < 0), "rejeitadas_votos_invalidos_ou_sentinela")
        .when(para_int(F.col("ano_eleicao"), "int").isNull()
              | (para_int(F.col("ano_eleicao"), "int") != F.col("_ano_arquivo")), "rejeitadas_ano_divergente")
        .when(~data_ok, "rejeitadas_eleicao_nao_geral_ex_suplementar")
        .when(turno.isNull() | ~turno.isin(1, 2), "rejeitadas_turno_invalido")
        .when(~uf.isin(list(REGIAO_POR_UF)), "rejeitadas_uf_desconhecida")
        .when(~(destinacao.startswith("VÁLIDO") | destinacao.startswith("VALIDO")), "rejeitadas_voto_nao_valido")
        .when(para_int(F.col("cd_municipio"), "int").isNull() | para_int(F.col("nr_zona"), "int").isNull()
              | para_int(F.col("sq_candidato")).isNull(), "rejeitadas_chave_nula")
    )
    marcado = raw.withColumn("_motivo", motivo).cache()
    contagens = {r["_motivo"]: r["count"] for r in marcado.groupBy("_motivo").count().collect() if r["_motivo"]}
    votos_excluidos = {
        r["_motivo"]: r["v"] for r in marcado.filter(F.col("_motivo").isNotNull())
        .groupBy("_motivo").agg(F.sum(para_int(F.col("qt_votos_nominais"))).alias("v")).collect()
    }

    validas = marcado.filter(F.col("_motivo").isNull()).select(
        F.col("_ano_arquivo").cast("int").alias("ano_eleicao"),
        turno.alias("nr_turno"),
        para_int(F.col("cd_cargo"), "int").alias("cd_cargo"),
        uf.alias("sg_uf"),
        para_int(F.col("cd_municipio"), "int").alias("cd_municipio"),
        para_int(F.col("nr_zona"), "int").alias("nr_zona"),
        para_int(F.col("sq_candidato")).alias("sq_candidato"),
        limpar(F.col("nm_municipio")).alias("nm_municipio"),
        para_int(F.col("nr_candidato"), "int").alias("nr_candidato"),
        limpar(F.col("nm_urna_candidato")).alias("nm_urna_candidato"),
        limpar(F.col("sg_partido")).alias("sg_partido"),
        votos.alias("votos"),
    )

    # ------------------------------------------------------------------ 3. GRÃO
    atributos = ["nm_municipio", "nr_candidato", "nm_urna_candidato", "sg_partido"]
    no_grao = validas.groupBy(*CHAVE).agg(
        F.sum("votos").cast("long").alias("qt_votos_validos"),
        F.count(F.lit(1)).alias("_linhas"),
        *[F.max(a).alias(a) for a in atributos],
        *[F.countDistinct(a).alias(f"_n_{a}") for a in atributos],
    )
    linhas_somadas = no_grao.filter("_linhas > 1").agg(F.sum(F.col("_linhas") - 1)).first()[0] or 0
    conflitos = no_grao.filter(" OR ".join(f"_n_{a} > 1" for a in atributos)).count()

    datas_col = F.create_map(*[x for (a, t), iso in
                               {(a, t): i for a, d in DATAS_GERAIS.items() for t, i in d.items()}.items()
                               for x in (F.lit(f"{a}-{t}"), F.lit(iso))])
    trusted = no_grao.select(
        "ano_eleicao", "nr_turno",
        F.to_date(datas_col[F.concat_ws("-", "ano_eleicao", "nr_turno")]).alias("dt_eleicao"),
        "cd_cargo",
        mapa(CARGOS, F.col("cd_cargo")).alias("ds_cargo"),
        mapa(REGIAO_POR_UF, F.col("sg_uf")).alias("regiao"),
        "sg_uf", "cd_municipio", "nm_municipio", "nr_zona", "sq_candidato", "nr_candidato",
        "nm_urna_candidato", "sg_partido", "qt_votos_validos",
    )
    for nome, tipo in COLUNAS:
        trusted = trusted.withColumn(nome, F.col(nome).cast(tipo))
    for col, val in filtro.items():
        trusted = trusted.filter(F.col(col) == val)

    # ------------------------------------------------------------------ 4. GRAVAR
    # Colunas de dado + chaves de partição por último; 1 arquivo por pasta de partição.
    dados = [n for n, _ in COLUNAS if n not in chaves]
    trusted = trusted.select(*dados, *chaves).cache()
    gravadas = trusted.count()
    pastas_run = sorted("/".join(f"{k}={r[k]}" for k in chaves)
                        for r in trusted.select(*chaves).distinct().collect())
    (trusted.repartition(*[F.col(c) for c in chaves])
        .write.mode("overwrite").partitionBy(*chaves)
        .option("compression", "snappy").parquet(destino))

    # ------------------------------------------------------------------ 5. CONFERIR a tabela inteira
    tabela = spark.read.parquet(destino)
    for c in chaves:
        tabela = tabela.withColumn(c, F.col(c).cast("int"))
    total = tabela.count()
    distintas = tabela.select(*CHAVE).distinct().count()
    soma = tabela.agg(F.sum("qt_votos_validos")).first()[0]
    por_ano = {str(r["ano_eleicao"]): r["count"] for r in tabela.groupBy("ano_eleicao").count().collect()}
    pres = {(r["ano_eleicao"], r["nr_candidato"]): r["v"] for r in
            tabela.filter("cd_cargo = 1 AND nr_turno = 2").groupBy("ano_eleicao", "nr_candidato")
            .agg(F.sum("qt_votos_validos").alias("v")).collect()}
    reconciliacao, ok = {}, True
    for ano in sorted(int(a) for a in por_ano):
        for nr, oficial in OFICIAL_PRESIDENTE_2T.get(ano, {}).items():
            obtido = pres.get((ano, nr), 0)
            reconciliacao[f"{ano}-{nr}"] = {"trusted": obtido, "oficial": oficial, "diferenca": obtido - oficial}
            ok = ok and obtido == oficial

    arquivos = n_bytes = 0
    for pagina in s3.get_paginator("list_objects_v2").paginate(Bucket=args["BUCKET_TRUSTED"], Prefix=f"{DESTINO_PASTA}/"):
        for obj in pagina.get("Contents", []):
            if obj["Key"].endswith(".parquet"):
                arquivos += 1
                n_bytes += obj["Size"]

    relatorio = {
        "job": "trusted_votos", "quando_utc": dt.datetime.utcnow().isoformat(timespec="seconds") + "Z",
        "chaves": chaves, "anos": anos, "filtro": filtro or "nenhum",
        "linhas_lidas_da_raw": lidas, "linhas_identicas_descartadas": duplicadas,
        "contagens": contagens, "votos_excluidos": votos_excluidos,
        "linhas_somadas_no_grao": linhas_somadas, "conflitos_de_atributo_no_grao": conflitos,
        "linhas_gravadas_neste_run": gravadas, "pastas_gravadas_neste_run": pastas_run,
        "tabela": {"linhas": total, "chaves_distintas": distintas, "soma_votos": soma,
                   "linhas_por_ano": por_ano, "arquivos_parquet": arquivos, "bytes_parquet": n_bytes},
        "reconciliacao_presidente_2t": reconciliacao, "reconciliacao_ok": ok,
    }
    relatorio["ok"] = ok and total == distintas
    texto = json.dumps(relatorio, indent=2, ensure_ascii=False, default=str)
    print(texto)
    s3.put_object(Bucket=args["BUCKET_JOBS"], Key="relatorios/trusted_votos.json",
                  Body=texto.encode("utf-8"), ContentType="application/json")
    if not relatorio["ok"]:
        raise RuntimeError("conferência falhou (grão ou reconciliação com o TSE): " + texto)


if __name__ == "__main__":
    main()
