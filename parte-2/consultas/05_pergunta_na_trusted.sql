-- ============================================================================
-- COMPARAÇÃO DE CAMADAS: a mesma pergunta da consulta 01, lida na TRUSTED.
-- O resultado é idêntico ao da 01 (cmp); muda só quanto o Athena lê:
--   raw CSV (03, sem teto) ........ 194.561.331 B
--   trusted TSV (Parte 1) ......... 39.389.814 B
--   trusted Parquet (esta) ........ ~1,3 MB  (só as colunas usadas, comprimidas)
--   refined (01) .................. ~6 KB    (já somada por região)
-- Fica acima da meta da pergunta (meta_bytes_pergunta): é o que a meta pega se
-- alguém apontar a 01 de volta para a trusted. Cabe no teto do workgroup.
-- ============================================================================
WITH por_regiao AS (
    SELECT
        ano_eleicao,
        nr_turno,
        cd_cargo,
        ds_cargo,
        regiao,
        COALESCE(sg_partido, '(sem sigla)')                    AS sg_partido,
        CASE WHEN cd_cargo = 1 THEN nm_urna_candidato END     AS candidato_presidente,
        SUM(qt_votos_validos)                                  AS votos_validos
    FROM eda262_g06_trusted.votos_validos_zona
    GROUP BY 1, 2, 3, 4, 5, 6, 7
),
com_percentual AS (
    SELECT
        *,
        ROUND(100 * CAST(votos_validos AS double)
              / SUM(votos_validos) OVER (PARTITION BY ano_eleicao, nr_turno, cd_cargo, regiao), 2)
                                                               AS pct_votos_validos,
        RANK() OVER (PARTITION BY ano_eleicao, nr_turno, cd_cargo, regiao
                     ORDER BY votos_validos DESC)              AS posicao
    FROM por_regiao
)
SELECT
    ano_eleicao,
    nr_turno,
    ds_cargo,
    regiao,
    posicao,
    sg_partido,
    candidato_presidente,
    votos_validos,
    pct_votos_validos
FROM com_percentual
WHERE posicao <= 3
ORDER BY
    ano_eleicao,
    nr_turno,
    cd_cargo,
    CASE regiao WHEN 'N' THEN 1 WHEN 'NE' THEN 2 WHEN 'CO' THEN 3
                WHEN 'SE' THEN 4 WHEN 'S' THEN 5 ELSE 6 END,
    posicao
