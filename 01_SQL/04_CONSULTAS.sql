USE ACADEMIA
GO

-- 1) Quantos alunos ativos existem em cada plano, e qual a participação percentual de cada plano no total?

DECLARE @total_alunos DECIMAL(10,2) = (SELECT COUNT(*) FROM ALUNO WHERE DATA_CANCELAMENTO IS NULL)

;WITH ALUNOS_POR_PLANO
AS
(
SELECT P.nome_plano,COUNT(A1.id_aluno) AS qtd_alunos
FROM ALUNO AS A1
INNER JOIN PLANO AS P ON A1.id_plano = P.id_plano
WHERE DATA_CANCELAMENTO IS NULL
GROUP BY P.nome_plano
)
SELECT nome_plano, qtd_alunos, CAST((qtd_alunos/@total_alunos) * 100 AS DECIMAL (5,2)) AS percentual_do_total
FROM ALUNOS_POR_PLANO
GO

-- 2) Quantas aulas coletivas existem por unidade e modalidade, e qual a capacidade total de cada combinação?

SELECT U.nome_unidade,M.nome_modalidade,COUNT(AC.id_aula) AS qtd_de_aulas, SUM(AC.capacidade_maxima) AS capacidade_total
FROM AULA_COLETIVA AS AC
INNER JOIN UNIDADE AS U ON AC.id_unidade = U.id_unidade
INNER JOIN MODALIDADE AS M ON AC.id_modalidade = M.id_modalidade
GROUP BY U.nome_unidade,M.nome_modalidade
ORDER BY U.nome_unidade,M.nome_modalidade
GO

-- 3) Qual o faturamento (valor pago) e o total de multas arrecadadas em cada mês dos últimos 12 meses?

DECLARE @data_inicio DATE = 
(
SELECT DATEADD(MONTH, -11, DATEFROMPARTS(YEAR(MAX(data_de_pagamento)), MONTH(MAX(data_de_pagamento)), 1)) FROM PAGAMENTO
);

SELECT YEAR(data_de_pagamento) AS ano,MONTH(data_de_pagamento) AS mes, SUM(valor_pago) AS total_pago,
	SUM(valor_multa) AS total_multa
FROM PAGAMENTO
WHERE data_de_pagamento IS NOT NULL AND data_de_pagamento >= @data_inicio
GROUP BY YEAR(data_de_pagamento),MONTH(data_de_pagamento)
ORDER BY ano ASC,mes ASC
GO

-- 4) Qual a taxa de ocupação (inscritos ÷ capacidade) de cada aula, e quais são as 10 mais lotadas e as 10 menos lotadas?

;WITH OCUPACAO
AS
(
SELECT AC.id_aula, COUNT(AAC.id_aluno) AS inscritos, AC.capacidade_maxima, 
	CAST(COUNT(AAC.id_aluno)* 100.00/AC.capacidade_maxima AS DECIMAL(5,2)) AS percentual_de_ocupacao
FROM AULA_COLETIVA AS AC
LEFT JOIN ALUNO_AULA_COLETIVA AS AAC ON AC.id_aula = AAC.id_aula
GROUP BY AC.id_aula,AC.capacidade_maxima
)
, CLASSIFICACAO
AS
(
SELECT *,
ROW_NUMBER() OVER(ORDER BY percentual_de_ocupacao ASC, id_aula ASC) AS rank_menor,
ROW_NUMBER() OVER(ORDER BY percentual_de_ocupacao DESC, id_aula ASC) AS rank_maior
FROM OCUPACAO 
)
SELECT 'MENOR OCUPAÇÃO' AS grupo, id_aula, inscritos,capacidade_maxima,percentual_de_ocupacao
FROM CLASSIFICACAO WHERE rank_menor <= 10
UNION ALL
SELECT 'MAIOR OCUPAÇÃO' AS grupo,id_aula, inscritos,capacidade_maxima,percentual_de_ocupacao
FROM CLASSIFICACAO WHERE rank_maior <= 10
ORDER BY grupo,id_aula
GO

--5) Quais equipamentos estão em estado RUIM ou QUEBRADO e sem manutenção em aberto? 

SELECT E.id_equipamento, E.marca, E.estado
FROM EQUIPAMENTO AS E
WHERE E.estado IN ('RUIM', 'QUEBRADO')
  AND NOT EXISTS (SELECT 1 FROM MANUTENCAO AS M 
					WHERE E.id_equipamento = M.id_equipamento AND M.data_fim_manutencao IS NULL )
GO

-- 6) Qual o faturamento mensal, com o total acumulado ao longo dos meses e a variação percentual em relação ao mês anterior?

;WITH FATURAMENTO_MENSAL
AS
(
SELECT FORMAT(data_de_pagamento,'yyyy-MM') AS data , SUM(valor_pago + valor_multa) AS faturamento
FROM PAGAMENTO
WHERE data_de_pagamento IS NOT NULL
GROUP BY FORMAT(data_de_pagamento,'yyyy-MM')
),
FAT_COMPARADO_MES_ANTERIOR
AS
(
SELECT *,
LAG(faturamento,1) OVER(ORDER BY data) AS mes_anterior,
CAST((faturamento - LAG(faturamento,1) OVER(ORDER BY data))
/ NULLIF(LAG(faturamento,1) OVER(ORDER BY data),0) * 100 AS DECIMAL(10,2)) AS variacao_comparado_mes_ant
FROM FATURAMENTO_MENSAL
)
SELECT *, 
SUM(faturamento) OVER(ORDER BY data ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS acumulado
FROM FAT_COMPARADO_MES_ANTERIOR
ORDER BY data 
GO

--7) Qual o ranking de instrutores por número de alunos inscritos nas suas aulas, reiniciando a classificação em cada unidade?

;WITH QTD_ALUNOS_POR_INSTRUTOR
AS
(
SELECT U.nome_unidade,I.id_instrutor,CONCAT(nome_instrutor,' ',sobrenome_instrutor) AS nome_instrutor,
COUNT(DISTINCT AAC.id_aluno) AS qtd_alunos
FROM INSTRUTOR AS I
INNER JOIN AULA_COLETIVA AS AC ON I.id_instrutor = AC.id_instrutor
INNER JOIN UNIDADE AS U ON AC.id_unidade = U.id_unidade
LEFT JOIN ALUNO_AULA_COLETIVA AS AAC ON AC.id_aula = AAC.id_aula
GROUP BY U.nome_unidade,I.id_instrutor,CONCAT(nome_instrutor,' ',sobrenome_instrutor)
)
SELECT *,
DENSE_RANK() OVER(PARTITION BY nome_unidade ORDER BY qtd_alunos DESC) AS rank_instrutores
FROM QTD_ALUNOS_POR_INSTRUTOR
ORDER BY nome_unidade,rank_instrutores
GO

--8) Quais alunos tiveram 3 ou mais cobranças em atraso (pagas com atraso ou em aberto) nos últimos 12 meses, quanto pagaram de multa e quanto ainda devem?

DECLARE @HOJE DATE = CAST(GETDATE() AS DATE);

DECLARE @DATA_INICIO DATE = (SELECT DATEADD(MONTH, -11, DATEFROMPARTS(YEAR(@HOJE), MONTH(@HOJE), 1)));

;WITH QUANTIDADES_ATRASOS
AS
(
SELECT id_aluno, 
SUM(CASE WHEN data_de_pagamento IS NOT NULL THEN 1 ELSE 0 END) AS qtd_pagos_com_atraso,
COUNT(*) AS total_ocorrencias, 
SUM(valor_multa) AS total_multa,
SUM(CASE WHEN data_de_pagamento IS NULL THEN valor_devido ELSE 0 END) AS valor_em_aberto,
MAX(CASE WHEN data_de_pagamento IS NULL THEN 'Sim' ELSE 'Não' END) AS tem_divida_em_aberto
FROM PAGAMENTO 
WHERE data_de_vencimento >= @DATA_INICIO
AND data_de_vencimento < @HOJE
AND (data_de_pagamento IS NULL OR data_de_pagamento > data_de_vencimento)
GROUP BY id_aluno
HAVING COUNT(*) >= 3
)
SELECT * FROM QUANTIDADES_ATRASOS
ORDER BY total_ocorrencias DESC, valor_em_aberto DESC
GO

--9) Qual o valor e o % de inadimplência por mês e por plano?

DECLARE @HOJE DATE = CAST(GETDATE() AS DATE)

;WITH INADIMPLENCIA
AS
(
SELECT FORMAT(data_de_vencimento, 'yyyy-MM') AS mes,
PL.nome_plano,
SUM(CASE WHEN DATA_DE_PAGAMENTO IS NULL THEN VALOR_DEVIDO ELSE 0 END) as valor_nao_pago,
SUM(VALOR_DEVIDO) AS valor_devido_tt
FROM PAGAMENTO AS PA
INNER JOIN PLANO AS PL ON PA.ID_PLANO = PL.ID_PLANO
WHERE data_de_vencimento < @HOJE
GROUP BY FORMAT(data_de_vencimento, 'yyyy-MM'),PL.nome_plano
)
SELECT *,CAST((valor_nao_pago/NULLIF(valor_devido_tt, 0)) * 100 AS DECIMAL(5,2)) AS percentual_de_inadimplencia
FROM INADIMPLENCIA
ORDER BY mes,nome_plano
GO

--10) Quantos alunos ativos por mês e qual o churn mensal (matrículas, cancelamentos, ativos no fim do mês)?

;WITH MATRICULAS
AS
(
SELECT FORMAT(DATA_MATRICULA, 'yyyy-MM') AS mes,COUNT(*) AS qtd_de_matriculas
FROM ALUNO
GROUP BY FORMAT(DATA_MATRICULA, 'yyyy-MM')
),
CANCELAMENTOS 
AS
(
SELECT FORMAT(DATA_CANCELAMENTO, 'yyyy-MM') AS mes,COUNT(*) AS qtd_de_cancelamentos
FROM ALUNO
WHERE DATA_CANCELAMENTO IS NOT NULL
GROUP BY FORMAT(DATA_CANCELAMENTO, 'yyyy-MM')
),
ATIVOS
AS
(
SELECT M.mes,M.qtd_de_matriculas,
ISNULL(C.qtd_de_cancelamentos,0) AS qtd_cancelamentos,
SUM(M.qtd_de_matriculas - ISNULL(C.qtd_de_cancelamentos,0)) OVER(ORDER BY M.mes ASC ROWS UNBOUNDED PRECEDING) AS ativos_fim_do_mes
FROM MATRICULAS AS M
LEFT JOIN CANCELAMENTOS AS C ON M.mes = C.mes
)
SELECT *,
CAST(qtd_cancelamentos * 100.0 / NULLIF(LAG(ativos_fim_do_mes,1) OVER(ORDER BY mes ASC),0) AS DECIMAL (5,2)) AS churn_percentual
FROM ATIVOS
ORDER BY mes
GO

--11) Quais os Top 5 dias da semana e horários que mais concentram check-ins?

SELECT TOP 5
DATENAME(WEEKDAY, DATA_CHECKIN) AS dia_da_semana,
DATEPART(HOUR,HORARIO_CHECKIN) AS hora,
COUNT(*) AS qtd_checkins,
DENSE_RANK() OVER(ORDER BY COUNT(*) DESC) AS rank_de_checkins
FROM CHECKIN
GROUP BY DATENAME(WEEKDAY, DATA_CHECKIN), DATEPART(HOUR,HORARIO_CHECKIN)
ORDER BY qtd_checkins DESC
GO