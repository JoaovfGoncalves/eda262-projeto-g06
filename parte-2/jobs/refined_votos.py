# refined_votos.py — job Glue da Parte 2: trusted -> refined (a resposta pronta).
#
# ENTRADA ....... s3://<BUCKET_TRUSTED>/votos_validos_zona/<chaves>/*.parquet
#                 a trusted: 1 linha por candidato e zona eleitoral.
# PROCESSAMENTO . soma os votos válidos por (ano, turno, cargo, região, partido,
#                 candidato a Presidente). Presidente por candidato (a disputa é a
#                 mesma no país); Governador e Senador por partido (cada UF tem os
#                 seus candidatos). Sem município, zona ou id de candidatura.
#                 Percentual e ranking NÃO são gravados: a consulta 01 os calcula
#                 no Athena, com a mesma expressão da Parte 1.
# SAÍDA ......... s3://<BUCKET_REFINED>/votos_regiao/ano_eleicao=<A>/part-*.snappy.parquet
#                 + s3://<BUCKET_JOBS>/relatorios/refined_votos.json (conferência).
#
# Argumentos:
#   --ANOS     todos | 2018 | 2022 | 2018,2022   (eleições recalculadas neste run)
#   --FILTRO   tem de ser "nenhum": a refined é particionada só por eleição, então
#              recalcular um pedaço de uma eleição trocaria a pasta inteira por ele.
#
# IDEMPOTÊNCIA: overwrite com partitionOverwriteMode=dynamic troca só as pastas
# ano_eleicao= deste run; rodar de novo dá o mesmo resultado.

import datetime as dt
import json
import sys

import boto3
from awsglue.context import GlueContext
from awsglue.utils import getResolvedOptions
from pyspark.context import SparkContext
from pyspark.sql import functions as F
from pyspark.sql import types as T

ORIGEM_PASTA = "votos_validos_zona"
DESTINO_PASTA = "votos_regiao"
GRUPO = ["ano_eleicao", "nr_turno", "cd_cargo", "ds_cargo", "regiao", "sg_partido", "candidato_presidente"]
# Tipos EXATOS da refined declarada no catalogo.tf.
TIPOS = {"nr_turno": T.IntegerType(), "cd_cargo": T.IntegerType(), "ds_cargo": T.StringType(),
         "regiao": T.StringType(), "sg_partido": T.StringType(), "candidato_presidente": T.StringType(),
         "votos_validos": T.LongType(), "ano_eleicao": T.IntegerType()}


def main():
    args = getResolvedOptions(sys.argv, ["BUCKET_TRUSTED", "BUCKET_REFINED", "BUCKET_JOBS", "ANOS", "FILTRO"])
    if args["FILTRO"].strip() != "nenhum":
        raise ValueError("a refined é particionada só por ano_eleicao: use --ANOS, não --FILTRO")
    origem = f"s3://{args['BUCKET_TRUSTED']}/{ORIGEM_PASTA}/"
    destino = f"s3://{args['BUCKET_REFINED']}/{DESTINO_PASTA}/"

    sc = SparkContext.getOrCreate()
    spark = GlueContext(sc).spark_session
    spark.conf.set("spark.sql.session.timeZone", "UTC")
    spark.conf.set("spark.sql.sources.partitionColumnTypeInference.enabled", "false")
    spark.conf.set("spark.sql.sources.partitionOverwriteMode", "dynamic")

    # 1. LER a trusted; as chaves de partição vêm do caminho como texto.
    trusted = spark.read.parquet(origem)
    for c in ("ano_eleicao", "nr_turno", "cd_cargo"):
        trusted = trusted.withColumn(c, F.col(c).cast("int"))
    if args["ANOS"].strip() != "todos":
        anos = sorted({int(a) for a in args["ANOS"].split(",") if a.strip()})
        trusted = trusted.filter(F.col("ano_eleicao").isin(anos))

    # 2. RESUMIR por região. Sai a resposta; ficam para trás município, zona e candidatura.
    refined = (trusted
               .withColumn("candidato_presidente",
                           F.when(F.col("cd_cargo") == 1, F.col("nm_urna_candidato")))
               .groupBy(*GRUPO)
               .agg(F.sum("qt_votos_validos").alias("votos_validos")))
    refined = refined.select(*[F.col(c).cast(t).alias(c) for c, t in TIPOS.items()]).cache()

    # 3. GRAVAR, uma pasta por eleição, um arquivo por pasta, trocando só as pastas deste run.
    gravadas = refined.count()
    anos_run = sorted(r["ano_eleicao"] for r in refined.select("ano_eleicao").distinct().collect())
    (refined.repartition("ano_eleicao")
        .write.mode("overwrite").partitionBy("ano_eleicao")
        .option("compression", "snappy").parquet(destino))

    # 4. CONFERIR: a refined soma exatamente os votos da trusted, eleição a eleição.
    tabela = spark.read.parquet(destino).withColumn("ano_eleicao", F.col("ano_eleicao").cast("int"))
    soma_ref = {r["ano_eleicao"]: r["v"] for r in tabela.groupBy("ano_eleicao").agg(F.sum("votos_validos").alias("v")).collect()}
    todo_trusted = spark.read.parquet(origem).withColumn("ano_eleicao", F.col("ano_eleicao").cast("int"))
    soma_tru = {r["ano_eleicao"]: r["v"] for r in todo_trusted.groupBy("ano_eleicao").agg(F.sum("qt_votos_validos").alias("v")).collect()}
    linhas = tabela.count()
    chaves = tabela.select(*GRUPO).distinct().count()

    s3 = boto3.client("s3")
    arquivos = n_bytes = 0
    for pagina in s3.get_paginator("list_objects_v2").paginate(Bucket=args["BUCKET_REFINED"], Prefix=f"{DESTINO_PASTA}/"):
        for obj in pagina.get("Contents", []):
            if obj["Key"].endswith(".parquet"):
                arquivos += 1
                n_bytes += obj["Size"]

    relatorio = {
        "job": "refined_votos", "quando_utc": dt.datetime.utcnow().isoformat(timespec="seconds") + "Z",
        "anos": args["ANOS"], "linhas_gravadas_neste_run": gravadas, "anos_gravados_neste_run": anos_run,
        "tabela": {"linhas": linhas, "chaves_distintas": chaves, "arquivos_parquet": arquivos, "bytes_parquet": n_bytes,
                   "soma_votos_por_ano": {str(k): v for k, v in sorted(soma_ref.items())}},
        "soma_votos_trusted_por_ano": {str(k): v for k, v in sorted(soma_tru.items())},
    }
    relatorio["ok"] = linhas == chaves and soma_ref == soma_tru
    texto = json.dumps(relatorio, indent=2, ensure_ascii=False, default=str)
    print(texto)
    s3.put_object(Bucket=args["BUCKET_JOBS"], Key="relatorios/refined_votos.json",
                  Body=texto.encode("utf-8"), ContentType="application/json")
    if not relatorio["ok"]:
        raise RuntimeError("conferência falhou (grão da refined ou soma diferente da trusted): " + texto)


if __name__ == "__main__":
    main()
