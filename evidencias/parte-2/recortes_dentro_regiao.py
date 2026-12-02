#!/usr/bin/env python3
"""Recortes abaixo da região: 2º turno de Presidente, 2018 x 2022.

Calculados LOCALMENTE a partir da trusted da Parte 1
(parte-1/dados/trusted/votos_validos_zona/*.tsv), que a trusted Parquet da
Parte 2 reproduz número a número (DECISOES §1). Não são medições do Athena:
não há bytes varridos para estes recortes.

Margem = (votos do 1º − votos do 2º) / votos válidos do recorte, em pontos
percentuais, no 2º turno de Presidente. É a mesma definição da coluna
margem_pp da consulta 02; o script confere que as margens por região batem
com evidencias/parte-2/resultado_02_presidente_2t_por_regiao.tsv e falha se
não baterem.

Saídas (em evidencias/parte-2/):
  recorte_01_margem_uf.tsv              margem por UF, 2018 e 2022
  recorte_02_municipios_que_viraram.tsv municípios em que o partido à frente mudou
  recorte_03_sp_capital_interior.tsv    capital de SP x restante do estado

Uso (da raiz do repositório): python3 evidencias/parte-2/recortes_dentro_regiao.py
"""
import csv
import glob
import os
import sys
from collections import defaultdict

RAIZ = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
TRUSTED = os.path.join(RAIZ, "parte-1", "dados", "trusted", "votos_validos_zona")
SAIDA = os.path.dirname(os.path.abspath(__file__))
REFERENCIA = os.path.join(SAIDA, "resultado_02_presidente_2t_por_regiao.tsv")
CAPITAL_SP = "SÃO PAULO"  # nome do município da capital na base do TSE (sg_uf = SP)


def ler():
    """votos[(ano, regiao, uf, cd_municipio)][(candidato, partido)] e nomes dos municípios."""
    votos = defaultdict(lambda: defaultdict(int))
    nomes = {}
    for caminho in sorted(glob.glob(os.path.join(TRUSTED, "*.tsv"))):
        with open(caminho, encoding="utf-8") as f:
            for r in csv.DictReader(f, delimiter="\t"):
                if r["cd_cargo"] != "1" or r["nr_turno"] != "2":
                    continue
                chave = (r["ano_eleicao"], r["regiao"], r["sg_uf"], r["cd_municipio"])
                votos[chave][(r["nm_urna_candidato"], r["sg_partido"])] += int(r["qt_votos_validos"])
                nomes[(r["sg_uf"], r["cd_municipio"])] = r["nm_municipio"]
    return votos, nomes


def somar(votos, filtro, agrupar):
    out = defaultdict(lambda: defaultdict(int))
    for chave, cands in votos.items():
        if filtro(chave):
            for c, v in cands.items():
                out[agrupar(chave)][c] += v
    return out


def margem(cands):
    """(candidato à frente, partido, margem em p.p. com 2 casas, total) ou None se empate."""
    ordem = sorted(cands.items(), key=lambda x: -x[1])
    total = sum(cands.values())
    (c1, v1), (_, v2) = ordem[0], ordem[1] if len(ordem) > 1 else (None, 0)
    if v1 == v2:
        return None
    return c1[0], c1[1], round(100 * (v1 - v2) / total, 2), total


def gravar(nome, cabecalho, linhas):
    with open(os.path.join(SAIDA, nome), "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f, delimiter="\t", lineterminator="\n")
        w.writerow(cabecalho)
        w.writerows(linhas)


def main():
    votos, nomes = ler()

    # conferência: margem por região igual à consulta 02
    reg = somar(votos, lambda k: True, lambda k: (k[0], k[1]))
    with open(REFERENCIA, encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            m = margem(reg[(r["ano_eleicao"], r["regiao"])])
            if f"{m[2]:.2f}" != f"{float(r['margem_pp']):.2f}":
                sys.exit(f"margem de {r['ano_eleicao']}/{r['regiao']} não bate: {m[2]} x {r['margem_pp']}")

    # 01 · margem por UF
    uf = somar(votos, lambda k: True, lambda k: (k[0], k[1], k[2]))
    linhas = []
    for (ano, regiao, sg) in sorted(uf, key=lambda k: (k[1], k[2], k[0])):
        c, p, m, t = margem(uf[(ano, regiao, sg)])
        linhas.append([ano, regiao, sg, f"{c} ({p})", f"{m:.2f}", t])
    gravar("recorte_01_margem_uf.tsv",
           ["ano_eleicao", "regiao", "sg_uf", "a_frente", "margem_pp", "votos_validos"], linhas)

    # 02 · municípios em que o partido à frente mudou (PT x não-PT)
    linhas = []
    municipios = {(k[1], k[2], k[3]) for k in votos}
    for (regiao, sg, cd) in sorted(municipios):
        a, b = votos.get(("2018", regiao, sg, cd)), votos.get(("2022", regiao, sg, cd))
        if not a or not b:
            continue
        ma, mb = margem(a), margem(b)
        if ma is None or mb is None:
            continue
        if (ma[1] == "PT") != (mb[1] == "PT"):
            linhas.append([regiao, sg, cd, nomes[(sg, cd)], f"{ma[0]} ({ma[1]})", f"{ma[2]:.2f}",
                           f"{mb[0]} ({mb[1]})", f"{mb[2]:.2f}"])
    gravar("recorte_02_municipios_que_viraram.tsv",
           ["regiao", "sg_uf", "cd_municipio", "nm_municipio", "a_frente_2018", "margem_pp_2018",
            "a_frente_2022", "margem_pp_2022"], linhas)

    # 03 · capital de SP x restante do estado
    sp = somar(votos, lambda k: k[2] == "SP",
               lambda k: (k[0], "capital" if nomes[("SP", k[3])] == CAPITAL_SP else "restante do estado"))
    linhas = []
    for (ano, parte) in sorted(sp):
        c, p, m, t = margem(sp[(ano, parte)])
        linhas.append([ano, parte, f"{c} ({p})", f"{m:.2f}", t])
    gravar("recorte_03_sp_capital_interior.tsv",
           ["ano_eleicao", "recorte", "a_frente", "margem_pp", "votos_validos"], linhas)

    # resumo para a apresentação
    comparaveis = defaultdict(int)
    for (regiao, sg, cd) in municipios:
        if votos.get(("2018", regiao, sg, cd)) and votos.get(("2022", regiao, sg, cd)):
            comparaveis[regiao] += 1
    viradas = defaultdict(lambda: defaultdict(int))
    with open(os.path.join(SAIDA, "recorte_02_municipios_que_viraram.tsv"), encoding="utf-8") as f:
        for r in csv.DictReader(f, delimiter="\t"):
            sentido = "para PT" if r["a_frente_2022"].endswith("(PT)") else "para não-PT"
            viradas[r["regiao"]][sentido] += 1
    print("municípios com resultado nos dois anos e quantos viraram:")
    for regiao in sorted(comparaveis):
        print(f"  {regiao}: {comparaveis[regiao]} · {dict(viradas[regiao])}")
    print("margens por região conferidas com resultado_02: OK")


if __name__ == "__main__":
    main()
