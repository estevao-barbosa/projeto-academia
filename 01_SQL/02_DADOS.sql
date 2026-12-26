/* =============================================================================
   02_DADOS.sql | Carga de dados FICTICIOS para o banco ACADEMIA (versao 2)

   Como usar:
   1. Rode antes o 01_CRIACAO.sql (banco recem-criado e vazio).
   2. Rode este arquivo inteiro. Ele roda numa unica transacao: se algo falhar,
      nada e gravado.
   3. Para repetir, apague e recrie o banco (o script nao limpa as tabelas).

   Como funciona (resumo):
   - #NUM e uma tabela de numeros (1 a 20000). Com ela, um unico
     INSERT ... SELECT gera centenas ou milhares de linhas.
   - CHECKSUM(NEWID()) gera numeros aleatorios, usados para sortear nomes,
     datas, planos etc. a partir de listas pequenas.
   - Todas as regras do 01_CRIACAO.sql sao respeitadas (CHECKs, UNIQUEs,
     indices filtrados e trigger de capacidade).
   - Os alunos sao montados em etapas (#AL_RAW > #AL_A ... #AL_F): cada etapa
     calcula uma coisa (matricula, saida, troca de plano) a partir da anterior.

   REGRAS DE NEGOCIO SIMULADAS (versao 2, usada pelo Projeto 2 - Data Warehouse):
   - A academia "inaugura" no inicio do periodo (@MESES_HISTORICO meses atras).
     As matriculas crescem ao longo do tempo e sao mais frequentes em janeiro
     e fevereiro.
   - Cada aluno tem UMA matricula e treina so na unidade da matricula. Nao ha
     reativacao depois do cancelamento.
   - O vencimento e no dia da matricula (a 1a cobranca e paga na matricula) e se
     repete a cada periodo do plano (1, 3, 6 ou 12 meses). Pagamento sempre integral.
   - Pagadores pontuais, ocasionais (atrasam as vezes) e irregulares. Atraso gera
     multa de @PCT_MULTA. Cobrancas que vencem nos proximos @DIAS_A_VENCER dias
     ja existem, em aberto.
   - Cancelamento voluntario: o aluno sai no fim do ciclo ja pago (sem reembolso).
   - Cancelamento por inadimplencia: o aluno para de pagar e a matricula e cancelada
     @DIAS_CANCELA_INAD dias depois do vencimento nao pago. Quem ainda esta dentro
     desse prazo continua matriculado, mas inadimplente.
   - Bloqueio por falta de pagamento: passados @DIAS_TOLERANCIA dias do vencimento
     sem pagar, a entrada e bloqueada (sem check-in) ate o dia do pagamento. Enquanto
     a cobranca nao e paga, nenhuma nova e gerada: no maximo 1 cobranca vencida por aluno.
   - Troca de plano: parte dos alunos que ficam troca de plano uma vez. As cobrancas
     antigas mantem o plano antigo; ALUNO.ID_PLANO guarda o plano atual.
   - Durante o trancamento nao ha cobranca nem check-in.
   - Check-ins: segunda a sabado, na unidade do aluno, com picos de manha cedo e
     fim da tarde. A frequencia cai nos 30 dias antes de o aluno cancelar ou
     parar de pagar.
   - Nao ha transferencia de unidade nesta carga (o SCD tipo 2 do DW e demonstrado
     depois, alterando alunos no OLTP e rodando o ETL novamente).

   Todos os dados sao inventados. Os CPFs e CNPJs seguem um padrao sintetico
   (zeros a esquerda / prefixo 99) e nao pertencem a pessoas ou empresas reais.

   Requer SQL Server 2016 ou superior (DROP TABLE IF EXISTS, DATEFROMPARTS).
   ============================================================================= */

USE ACADEMIA;
GO

SET NOCOUNT ON;
SET XACT_ABORT ON;

-- ---------------------------------------------------------------------------
-- PARAMETROS (altere para gerar mais ou menos dados)
-- ---------------------------------------------------------------------------
DECLARE @QTD_ALUNOS        INT  = 1000;   -- maximo: 20000
DECLARE @QTD_INSTRUTORES   INT  = 24;     -- minimo: 12 (a grade de aulas usa 12 instrutores por horario)
DECLARE @QTD_PERSONAIS     INT  = 40;
DECLARE @EQUIP_POR_UNIDADE INT  = 60;
DECLARE @HOJE              DATE = CAST(GETDATE() AS DATE);
DECLARE @MESES_HISTORICO   INT          = 36;    -- meses de historico de matriculas ate hoje
DECLARE @DIAS_CANCELA_INAD INT          = 60;    -- dias sem pagar ate a academia cancelar a matricula
DECLARE @DIAS_TOLERANCIA   INT          = 5;     -- dias apos o vencimento em que a entrada ainda e liberada
DECLARE @DIAS_A_VENCER     INT          = 15;    -- cobrancas que vencem nos proximos N dias ja existem
DECLARE @PCT_MULTA         DECIMAL(4,2) = 0.02;  -- multa por atraso (2%)
DECLARE @QTD_TRANC_ENC     INT          = 85;    -- trancamentos encerrados
DECLARE @QTD_TRANC_ABERTOS INT          = 15;    -- trancamentos em aberto
DECLARE @QTD_CONT_ATIVOS   INT          = 60;    -- contratos de personal ativos
DECLARE @QTD_CONT_ENC      INT          = 140;   -- contratos de personal encerrados

-- Limpa tabelas temporarias de execucoes anteriores na mesma sessao
DROP TABLE IF EXISTS #NUM, #NOMES, #SOBRENOMES, #MARCAS, #MOTIVOS, #PROBLEMAS, #RELATORIOS,
                     #DIAS, #HORARIOS, #PLANOS, #UNIDADES, #CATEGORIAS, #TERCEIRIZADOS,
                     #MODALIDADES, #INSTRUTORES, #PERSONAIS, #EQUIPAMENTOS,
                     #INSTR_BASE, #PERS_BASE, #GRADE, #EQUIP_BASE, #MANUT_BASE, #MANUT_ABERTA_BASE,
                     #MESES_BASE, #MESES, #AL_RAW, #AL_A, #AL_B, #AL_C, #AL_D, #AL_E, #AL_F,
                     #ALUNO_FINAL, #TRANC_ABERTOS, #TRANC_ENC_BASE, #TRANC_FINAL,
                     #COB_BASE, #COB_FINAL, #BLOQUEIO, #CONT_ATIVOS_BASE, #CONT_ENC_BASE, #CAL, #CHK_BASE;

BEGIN TRY
BEGIN TRANSACTION;

-- ---------------------------------------------------------------------------
-- 0) TABELA DE NUMEROS
-- ---------------------------------------------------------------------------
SELECT TOP (20000) CAST(ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS INT) AS N
INTO #NUM
FROM sys.all_objects AS A
CROSS JOIN sys.all_objects AS B;

-- ---------------------------------------------------------------------------
-- 1) LISTAS AUXILIARES (de onde saem os sorteios)
-- ---------------------------------------------------------------------------
CREATE TABLE #NOMES (RN INT IDENTITY(1,1), NOME VARCHAR(50), SEXO CHAR(1));
INSERT INTO #NOMES (NOME, SEXO) VALUES
('Ana','F'),('Beatriz','F'),('Camila','F'),('Carolina','F'),('Daniela','F'),
('Eduarda','F'),('Fernanda','F'),('Gabriela','F'),('Helena','F'),('Isabela','F'),
('Juliana','F'),('Larissa','F'),('Letícia','F'),('Mariana','F'),('Natália','F'),
('Patrícia','F'),('Rafaela','F'),('Sabrina','F'),('Tatiana','F'),('Vanessa','F'),
('Alexandre','M'),('Bruno','M'),('Carlos','M'),('Daniel','M'),('Eduardo','M'),
('Felipe','M'),('Gabriel','M'),('Henrique','M'),('Igor','M'),('João','M'),
('Leonardo','M'),('Lucas','M'),('Marcelo','M'),('Mateus','M'),('Pedro','M'),
('Rafael','M'),('Rodrigo','M'),('Thiago','M'),('Vinícius','M'),('Wesley','M');

CREATE TABLE #SOBRENOMES (RN INT IDENTITY(1,1), SOBRENOME VARCHAR(50));
INSERT INTO #SOBRENOMES (SOBRENOME) VALUES
('Silva'),('Santos'),('Oliveira'),('Souza'),('Pereira'),('Costa'),('Rodrigues'),
('Almeida'),('Nascimento'),('Lima'),('Araújo'),('Fernandes'),('Carvalho'),('Gomes'),
('Martins'),('Rocha'),('Ribeiro'),('Alves'),('Monteiro'),('Mendes'),('Barros'),
('Freitas'),('Barbosa'),('Pinto'),('Moreira'),('Cardoso'),('Teixeira'),('Correia'),
('Cavalcanti'),('Dias');

CREATE TABLE #MARCAS (RN INT IDENTITY(1,1), MARCA VARCHAR(50));
INSERT INTO #MARCAS (MARCA) VALUES
('TitanFit'),('AlphaGym'),('Vigor'),('IronCore'),('MaxForce'),
('ProStrong'),('EvoFit'),('PowerLine'),('FlexPro'),('BodyTech');

CREATE TABLE #MOTIVOS (RN INT IDENTITY(1,1), MOTIVO VARCHAR(200));
INSERT INTO #MOTIVOS (MOTIVO) VALUES
('Viagem prolongada'),('Lesão'),('Dificuldades financeiras'),
('Mudança de cidade'),('Motivos pessoais'),('Tratamento de saúde');

CREATE TABLE #PROBLEMAS (RN INT IDENTITY(1,1), PROBLEMA VARCHAR(200));
INSERT INTO #PROBLEMAS (PROBLEMA) VALUES
('Esteira não liga'),('Ruído excessivo no motor'),('Cabo de aço desgastado'),
('Estofado rasgado'),('Display com erro'),('Correia desalinhada'),
('Pedal solto'),('Regulagem de assento travada');

CREATE TABLE #RELATORIOS (RN INT IDENTITY(1,1), RELATORIO VARCHAR(200));
INSERT INTO #RELATORIOS (RELATORIO) VALUES
('Peça substituída e equipamento testado.'),('Lubrificação e ajuste realizados.'),
('Troca do cabo e calibragem concluídas.'),('Estofado reparado e equipamento liberado.'),
('Revisão geral e testes de funcionamento.');

CREATE TABLE #DIAS (RN INT IDENTITY(1,1), DIA VARCHAR(7));
INSERT INTO #DIAS (DIA) VALUES ('SEGUNDA'),('TERÇA'),('QUARTA'),('QUINTA'),('SEXTA'),('SÁBADO');

CREATE TABLE #HORARIOS (RN INT IDENTITY(1,1), HORA TIME(0));
INSERT INTO #HORARIOS (HORA) VALUES ('07:00'),('09:00'),('18:00'),('19:30');

-- ---------------------------------------------------------------------------
-- 2) TABELAS DE DOMINIO (dados fixos)
-- ---------------------------------------------------------------------------
INSERT INTO CIDADE (NOME_CIDADE, UF) VALUES
('Vila Velha','ES'),('Vitória','ES'),('Serra','ES'),('Cariacica','ES');

INSERT INTO CEP (CODIGO_CEP, NOME_RUA, BAIRRO, ID_CIDADE)
SELECT V.CEP, V.RUA, V.BAIRRO, C.ID_CIDADE
FROM (VALUES
    ('29101001','Avenida das Palmeiras','Praia da Costa','Vila Velha'),
    ('29102002','Rua dos Ipês','Itaparica','Vila Velha'),
    ('29103003','Avenida das Acácias','Jardim da Penha','Vitória'),
    ('29104004','Rua das Orquídeas','Jardim Camburi','Vitória'),
    ('29105005','Avenida dos Cajueiros','Laranjeiras','Serra'),
    ('29106006','Rua das Mangueiras','Campo Grande','Cariacica')
) AS V(CEP, RUA, BAIRRO, CIDADE)
JOIN CIDADE AS C ON C.NOME_CIDADE = V.CIDADE AND C.UF = 'ES';

INSERT INTO UNIDADE (NOME_UNIDADE, CODIGO_CEP, NUMERO_ENDERECO, COMPLEMENTO) VALUES
('Praia da Costa','29101001','100',NULL),
('Itaparica','29102002','250','Loja 1'),
('Jardim da Penha','29103003','1020',NULL),
('Jardim Camburi','29104004','75','Térreo'),
('Laranjeiras','29105005','410',NULL),
('Campo Grande','29106006','88','Loja 2');

INSERT INTO CATEGORIA (NOME_CATEGORIA) VALUES
('Esteira'),('Bicicleta Ergométrica'),('Elíptico'),('Supino'),('Leg Press'),
('Halteres'),('Cabo Crossover'),('Remo'),('Cadeira Extensora'),('Puxador');

INSERT INTO TERCEIRIZADO (NOME_EMPRESA, CNPJ) VALUES
('TechFit Manutenções','99000000000001'),
('Reparo Rápido Fitness','99000000000002'),
('ProGym Assistência Técnica','99000000000003'),
('Capixaba Equipamentos Técnicos','99000000000004'),
('Equilibrium Serviços','99000000000005');

INSERT INTO PLANO (NOME_PLANO, VALOR_PLANO) VALUES
('MENSAL',99.90),('TRIMESTRAL',269.90),('SEMESTRAL',499.90),('ANUAL',899.90);

INSERT INTO MODALIDADE (NOME_MODALIDADE) VALUES
('Spinning'),('Funcional'),('Yoga'),('Zumba'),
('Pilates Solo'),('Jump'),('Alongamento'),('Muay Thai Fitness');

-- Listas de IDs reais (nao assume que os IDs comecam em 1)
SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_PLANO) AS INT) AS RN, ID_PLANO, VALOR_PLANO,
       CASE NOME_PLANO WHEN 'MENSAL' THEN 1 WHEN 'TRIMESTRAL' THEN 3
                       WHEN 'SEMESTRAL' THEN 6 ELSE 12 END AS PERIODO
INTO #PLANOS FROM PLANO;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_UNIDADE) AS INT) AS RN, ID_UNIDADE
INTO #UNIDADES FROM UNIDADE;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_CATEGORIA) AS INT) AS RN, ID_CATEGORIA
INTO #CATEGORIAS FROM CATEGORIA;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_TERCEIRIZADO) AS INT) AS RN, ID_TERCEIRIZADO
INTO #TERCEIRIZADOS FROM TERCEIRIZADO;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_MODALIDADE) AS INT) AS RN, ID_MODALIDADE
INTO #MODALIDADES FROM MODALIDADE;

DECLARE @QTD_NOMES       INT = (SELECT COUNT(*) FROM #NOMES);
DECLARE @QTD_SOBRENOMES  INT = (SELECT COUNT(*) FROM #SOBRENOMES);
DECLARE @QTD_PLANOS      INT = (SELECT COUNT(*) FROM #PLANOS);
DECLARE @QTD_CATEGORIAS  INT = (SELECT COUNT(*) FROM #CATEGORIAS);
DECLARE @QTD_TERC        INT = (SELECT COUNT(*) FROM #TERCEIRIZADOS);
DECLARE @QTD_MODAL       INT = (SELECT COUNT(*) FROM #MODALIDADES);
DECLARE @QTD_MARCAS      INT = (SELECT COUNT(*) FROM #MARCAS);
DECLARE @QTD_MOTIVOS     INT = (SELECT COUNT(*) FROM #MOTIVOS);
DECLARE @QTD_PROBLEMAS   INT = (SELECT COUNT(*) FROM #PROBLEMAS);
DECLARE @QTD_RELATORIOS  INT = (SELECT COUNT(*) FROM #RELATORIOS);

-- ---------------------------------------------------------------------------
-- 3) INSTRUTORES (maiores de 18 anos)
-- ---------------------------------------------------------------------------
SELECT N.N,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_NOMES)      AS IDX_NOME,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_SOBRENOMES) AS IDX_SOBRE,
       ABS(CHECKSUM(NEWID()) % (45 * 365))          AS DIAS
INTO #INSTR_BASE
FROM #NUM AS N
WHERE N.N <= @QTD_INSTRUTORES;

INSERT INTO INSTRUTOR (NOME_INSTRUTOR, SOBRENOME_INSTRUTOR, SEXO_INSTRUTOR,
                       DATA_NASCIMENTO_INSTRUTOR, CPF_INSTRUTOR)
SELECT NM.NOME, SB.SOBRENOME, NM.SEXO,
       DATEADD(DAY, -B.DIAS, DATEADD(YEAR, -19, @HOJE)),
       RIGHT('00000000000' + CAST(B.N + 100000 AS VARCHAR(11)), 11)
FROM #INSTR_BASE AS B
JOIN #NOMES      AS NM ON NM.RN = B.IDX_NOME
JOIN #SOBRENOMES AS SB ON SB.RN = B.IDX_SOBRE
ORDER BY B.N;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_INSTRUTOR) AS INT) AS RN, ID_INSTRUTOR
INTO #INSTRUTORES FROM INSTRUTOR;

-- ---------------------------------------------------------------------------
-- 4) PERSONAIS (maiores de 18 anos)
-- ---------------------------------------------------------------------------
SELECT N.N,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_NOMES)      AS IDX_NOME,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_SOBRENOMES) AS IDX_SOBRE,
       ABS(CHECKSUM(NEWID()) % (45 * 365))          AS DIAS
INTO #PERS_BASE
FROM #NUM AS N
WHERE N.N <= @QTD_PERSONAIS;

INSERT INTO PERSONAL (NOME_PERSONAL, SOBRENOME_PERSONAL, SEXO_PERSONAL,
                      DATA_NASCIMENTO_PERSONAL, CPF_PERSONAL)
SELECT NM.NOME, SB.SOBRENOME, NM.SEXO,
       DATEADD(DAY, -B.DIAS, DATEADD(YEAR, -19, @HOJE)),
       RIGHT('00000000000' + CAST(B.N + 200000 AS VARCHAR(11)), 11)
FROM #PERS_BASE AS B
JOIN #NOMES      AS NM ON NM.RN = B.IDX_NOME
JOIN #SOBRENOMES AS SB ON SB.RN = B.IDX_SOBRE
ORDER BY B.N;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_PERSONAL) AS INT) AS RN, ID_PERSONAL
INTO #PERSONAIS FROM PERSONAL;

DECLARE @QTD_PERSONAIS_REAL INT = (SELECT COUNT(*) FROM #PERSONAIS);
DECLARE @QTD_INSTR_REAL     INT = (SELECT COUNT(*) FROM #INSTRUTORES);

-- ---------------------------------------------------------------------------
-- 5) ALUNOS (historico de @MESES_HISTORICO meses; idade minima de 12 anos NA MATRICULA)
--    Montados em etapas. Cada etapa calcula uma coisa a partir da anterior:
--      #MESES  : meses do periodo com um "peso" (sazonalidade + crescimento)
--      #AL_RAW : todos os numeros aleatorios de cada aluno (sorteados uma unica vez)
--      #AL_A   : unidade, plano, data de matricula e idade
--      #AL_B   : plano 1 (valor, periodo em meses) e ciclos possiveis ate hoje
--      #AL_C   : ajuste do numero de ciclos possiveis (KM)
--      #AL_D   : tipo de saida (0 = fica, 1 = cancela, 2 = para de pagar) e ciclos pagos (K)
--      #AL_E   : data de cancelamento e data da troca de plano
--      #AL_F   : plano 2 (o plano para o qual o aluno troca, se trocar)
-- ---------------------------------------------------------------------------
DECLARE @PRIMEIRO_MES DATE = DATEADD(MONTH, -@MESES_HISTORICO, DATEFROMPARTS(YEAR(@HOJE), MONTH(@HOJE), 1));

-- Um peso por mes: meses de janeiro/fevereiro pesam mais, e o peso cresce com o tempo.
-- No mes atual so conta os dias que ja passaram.
SELECT M.N - 1 AS I,
       DATEADD(MONTH, M.N - 1, @PRIMEIRO_MES) AS PRIMEIRO_DIA,
       CASE WHEN DATEADD(MONTH, M.N - 1, @PRIMEIRO_MES) = DATEFROMPARTS(YEAR(@HOJE), MONTH(@HOJE), 1)
            THEN DAY(@HOJE)
            ELSE DAY(EOMONTH(DATEADD(MONTH, M.N - 1, @PRIMEIRO_MES))) END AS DIAS_DISP,
       CASE MONTH(DATEADD(MONTH, M.N - 1, @PRIMEIRO_MES))
            WHEN 1 THEN 200 WHEN 2 THEN 150 WHEN 3 THEN 120 WHEN 4 THEN 100
            WHEN 5 THEN 90  WHEN 6 THEN 90  WHEN 7 THEN 110 WHEN 8 THEN 110
            WHEN 9 THEN 90  WHEN 10 THEN 80 WHEN 11 THEN 70 ELSE 60 END AS SAZON
INTO #MESES_BASE
FROM #NUM AS M
WHERE M.N <= @MESES_HISTORICO + 1;

SELECT X.I, X.PRIMEIRO_DIA, X.DIAS_DISP, X.PESO,
       SUM(X.PESO) OVER (ORDER BY X.I ROWS UNBOUNDED PRECEDING) - X.PESO AS INI,
       SUM(X.PESO) OVER (ORDER BY X.I ROWS UNBOUNDED PRECEDING)          AS FIM
INTO #MESES
FROM (
    SELECT B.I, B.PRIMEIRO_DIA, B.DIAS_DISP,
           B.SAZON * (100 + 2 * B.I) * B.DIAS_DISP / DAY(EOMONTH(B.PRIMEIRO_DIA)) AS PESO
    FROM #MESES_BASE AS B
) AS X;

DECLARE @PESO_TOTAL INT = (SELECT SUM(PESO) FROM #MESES);

SELECT N.N,
       RIGHT('00000000000' + CAST(N.N AS VARCHAR(11)), 11) AS CPF,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_NOMES)      AS IDX_NOME,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_SOBRENOMES) AS IDX_SOBRE,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_UNID,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_PLANO,
       ABS(CHECKSUM(NEWID()) % @PESO_TOTAL)         AS R_MES,
       ABS(CHECKSUM(NEWID()) % 1000)                AS R_DIA,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_IDADE,
       ABS(CHECKSUM(NEWID()) % 1000)                AS R_IDADE2,
       ABS(CHECKSUM(NEWID()) % 365)                 AS R_NASC,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_SAIDA,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_TIPO_SAIDA,
       ABS(CHECKSUM(NEWID()) % 10000)               AS R_K,
       1 + ABS(CHECKSUM(NEWID()) % 10)              AS R_ANTES,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_TROCA,
       ABS(CHECKSUM(NEWID()) % 4)                   AS R_N1,
       ABS(CHECKSUM(NEWID()) % 3)                   AS R_PLANO2,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_PAGADOR,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_FREQ,
       ABS(CHECKSUM(NEWID()) % 100)                 AS R_TURNO
INTO #AL_RAW
FROM #NUM AS N
WHERE N.N <= @QTD_ALUNOS;

-- Etapa A: unidade (com pesos), plano (com pesos), data de matricula e idade na matricula
SELECT R.N, R.CPF, R.IDX_NOME, R.IDX_SOBRE,
       CASE WHEN R.R_UNID < 24 THEN 1 WHEN R.R_UNID < 42 THEN 2 WHEN R.R_UNID < 62 THEN 3
            WHEN R.R_UNID < 79 THEN 4 WHEN R.R_UNID < 91 THEN 5 ELSE 6 END AS UNID_RN,
       CASE WHEN R.R_PLANO < 50 THEN 1 WHEN R.R_PLANO < 75 THEN 2
            WHEN R.R_PLANO < 90 THEN 3 ELSE 4 END AS PLANO1_RN,
       DATEADD(DAY, R.R_DIA % M.DIAS_DISP, M.PRIMEIRO_DIA) AS MAT,
       CASE WHEN R.R_IDADE < 15 THEN 13 + R.R_IDADE2 % 5
            WHEN R.R_IDADE < 55 THEN 18 + R.R_IDADE2 % 12
            WHEN R.R_IDADE < 85 THEN 30 + R.R_IDADE2 % 15
            ELSE 45 + R.R_IDADE2 % 21 END AS IDADE_MAT,
       R.R_NASC, R.R_SAIDA, R.R_TIPO_SAIDA, R.R_K, R.R_ANTES, R.R_TROCA, R.R_N1,
       R.R_PLANO2, R.R_PAGADOR, R.R_FREQ, R.R_TURNO
INTO #AL_A
FROM #AL_RAW AS R
JOIN #MESES AS M ON R.R_MES >= M.INI AND R.R_MES < M.FIM;

-- Etapa B: plano 1 e quantos ciclos de cobranca cabem entre a matricula e hoje
SELECT A.*, PL.ID_PLANO AS ID_PLANO1, PL.VALOR_PLANO AS VALOR1, PL.PERIODO AS PER1,
       DATEDIFF(MONTH, A.MAT, @HOJE) / PL.PERIODO AS KM0
INTO #AL_B
FROM #AL_A AS A
JOIN #PLANOS AS PL ON PL.RN = A.PLANO1_RN;

-- Etapa C: KM = numero de ciclos completos ate hoje (se o ultimo passar de hoje, tira 1)
SELECT B.*,
       CASE WHEN DATEADD(MONTH, B.KM0 * B.PER1, B.MAT) > @HOJE THEN B.KM0 - 1 ELSE B.KM0 END AS KM
INTO #AL_C
FROM #AL_B AS B;

-- Etapa D: tipo de saida e K (quantos ciclos o aluno paga antes de sair).
--   Probabilidade de sair: mensal 40%, trimestral 26%, semestral 18%, anual 10%
--   (alunos muito recentes ainda nao chegam a sair; o resultado fica entre 25% e 30%).
--   Entre os que saem: 60% param de pagar (2) e 40% cancelam por conta propria (1).
--   K usa R_K ao quadrado: a maioria sai cedo e poucos ficam muito tempo.
SELECT C.*,
       CASE WHEN C.KM < 1 THEN 0
            WHEN C.R_SAIDA < CASE C.PLANO1_RN WHEN 1 THEN 40 WHEN 2 THEN 26 WHEN 3 THEN 18 ELSE 10 END
                 THEN CASE WHEN C.R_TIPO_SAIDA < 60 THEN 2 ELSE 1 END
            ELSE 0 END AS SAIDA_EFET,
       1 + CAST(CAST(C.R_K AS BIGINT) * C.R_K * CASE WHEN C.KM < 1 THEN 1 ELSE C.KM END / 100000000 AS INT) AS K
INTO #AL_D
FROM #AL_C AS C;

-- Etapa E: data de cancelamento e data da troca de plano
--   Saida 1: cancela poucos dias antes do proximo vencimento (nao paga o ciclo seguinte).
--   Saida 2: o K-esimo vencimento nao e pago e a matricula e cancelada @DIAS_CANCELA_INAD
--            dias depois (se esse prazo ainda nao passou, o aluno segue ativo e inadimplente).
--   Troca de plano: so quem fica (saida 0), ~12%, depois de 1 a 4 ciclos do plano 1.
SELECT D.*,
       CASE D.SAIDA_EFET
            WHEN 1 THEN DATEADD(DAY, -D.R_ANTES, DATEADD(MONTH, D.K * D.PER1, D.MAT))
            WHEN 2 THEN CASE WHEN DATEADD(DAY, @DIAS_CANCELA_INAD, DATEADD(MONTH, D.K * D.PER1, D.MAT)) <= @HOJE
                             THEN DATEADD(DAY, @DIAS_CANCELA_INAD, DATEADD(MONTH, D.K * D.PER1, D.MAT)) END
       END AS CANC,
       CASE WHEN D.SAIDA_EFET = 0 AND D.R_TROCA < 12
                 AND DATEADD(MONTH, (1 + D.R_N1) * D.PER1, D.MAT) <= @HOJE
            THEN DATEADD(MONTH, (1 + D.R_N1) * D.PER1, D.MAT) END AS DATA_TROCA
INTO #AL_E
FROM #AL_D AS D;

-- Etapa F: plano 2 = qualquer plano diferente do plano 1
SELECT E.*, P2.ID_PLANO AS ID_PLANO2, P2.VALOR_PLANO AS VALOR2, P2.PERIODO AS PER2
INTO #AL_F
FROM #AL_E AS E
JOIN #PLANOS AS P2 ON P2.RN = 1 + ((E.PLANO1_RN + E.R_PLANO2) % 4);

INSERT INTO ALUNO (ID_PLANO, ID_UNIDADE, NOME_ALUNO, SOBRENOME_ALUNO, SEXO_ALUNO,
                   DATA_NASCIMENTO_ALUNO, CPF_ALUNO, DATA_MATRICULA, DATA_CANCELAMENTO)
SELECT CASE WHEN F.DATA_TROCA IS NOT NULL THEN F.ID_PLANO2 ELSE F.ID_PLANO1 END,
       U.ID_UNIDADE, NM.NOME, SB.SOBRENOME, NM.SEXO,
       DATEADD(DAY, -F.R_NASC, DATEADD(YEAR, -F.IDADE_MAT, F.MAT)),
       F.CPF, F.MAT, F.CANC
FROM #AL_F AS F
JOIN #NOMES      AS NM ON NM.RN = F.IDX_NOME
JOIN #SOBRENOMES AS SB ON SB.RN = F.IDX_SOBRE
JOIN #UNIDADES   AS U  ON U.RN  = F.UNID_RN
ORDER BY F.N;

-- Tabela de trabalho com os alunos ja gravados (ID_ALUNO real) e tudo que as
-- proximas secoes precisam: periodo de permanencia, planos, perfil de pagador e de frequencia.
--   END_EXCL : primeiro dia em que o aluno ja NAO esta mais na academia
--   LIM_VENC : vencimentos ate essa data (exclusive) viram cobranca
--   INI_QUEDA: inicio da queda de frequencia (30 dias antes de cancelar ou de parar de pagar)
SELECT A.ID_ALUNO, A.ID_UNIDADE, A.DATA_MATRICULA AS MAT, A.DATA_CANCELAMENTO,
       COALESCE(A.DATA_CANCELAMENTO, DATEADD(DAY, 1, @HOJE))                  AS END_EXCL,
       COALESCE(A.DATA_CANCELAMENTO, DATEADD(DAY, @DIAS_A_VENCER + 1, @HOJE)) AS LIM_VENC,
       F.SAIDA_EFET, F.K, F.PER1, F.ID_PLANO1, F.VALOR1, F.PER2, F.ID_PLANO2, F.VALOR2, F.DATA_TROCA,
       CASE WHEN F.R_PAGADOR < 70 THEN 1 WHEN F.R_PAGADOR < 92 THEN 2 ELSE 3 END AS PERFIL,
       CASE WHEN F.R_FREQ < 10 THEN 1 WHEN F.R_FREQ < 35 THEN 2 WHEN F.R_FREQ < 65 THEN 3
            WHEN F.R_FREQ < 90 THEN 4 ELSE 5 END AS FREQ,
       CASE WHEN F.R_TURNO < 35 THEN 1 WHEN F.R_TURNO < 45 THEN 2 ELSE 3 END AS TURNO,
       CASE F.SAIDA_EFET
            WHEN 1 THEN DATEADD(DAY, -30, A.DATA_CANCELAMENTO)
            WHEN 2 THEN DATEADD(DAY, -30, DATEADD(MONTH, F.K * F.PER1, F.MAT)) END AS INI_QUEDA
INTO #ALUNO_FINAL
FROM ALUNO AS A
JOIN #AL_F AS F ON F.CPF = A.CPF_ALUNO;

-- ---------------------------------------------------------------------------
-- 6) TRANCAMENTOS: 85 encerrados + 15 em aberto (alunos distintos)
--    Sempre dentro do periodo em que o aluno esta matriculado.
--    Trancamento vale de DATA_INICIO (inclusive) ate DATA_FIM (exclusive: no dia
--    do fim o aluno ja voltou). Quem esta parando de pagar nao tranca.
-- ---------------------------------------------------------------------------
SELECT TOP (@QTD_TRANC_ABERTOS) F.ID_ALUNO,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_MOTIVOS) AS IDX_MOTIVO,
       1 + ABS(CHECKSUM(NEWID()) % 30)           AS DIAS_ABERTO
INTO #TRANC_ABERTOS
FROM #ALUNO_FINAL AS F
WHERE F.DATA_CANCELAMENTO IS NULL
  AND F.SAIDA_EFET = 0
  AND DATEDIFF(DAY, F.MAT, @HOJE) >= 120
ORDER BY NEWID();

SELECT TOP (@QTD_TRANC_ENC) F.ID_ALUNO, F.MAT,
       DATEDIFF(DAY, F.MAT, F.END_EXCL)          AS TEN,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_MOTIVOS) AS IDX_MOTIVO,
       15 + ABS(CHECKSUM(NEWID()) % 46)          AS DURACAO,
       ABS(CHECKSUM(NEWID()) % 100000)           AS R_INI
INTO #TRANC_ENC_BASE
FROM #ALUNO_FINAL AS F
WHERE F.SAIDA_EFET <> 2
  AND DATEDIFF(DAY, F.MAT, F.END_EXCL) >= 150
  AND F.ID_ALUNO NOT IN (SELECT ID_ALUNO FROM #TRANC_ABERTOS)
ORDER BY NEWID();

SELECT X.ID_ALUNO, X.INI, X.FIM, X.IDX_MOTIVO
INTO #TRANC_FINAL
FROM (
    SELECT B.ID_ALUNO,
           DATEADD(DAY, 45 + B.R_INI % (B.TEN - 45 - B.DURACAO), B.MAT) AS INI,
           DATEADD(DAY, B.DURACAO,
                   DATEADD(DAY, 45 + B.R_INI % (B.TEN - 45 - B.DURACAO), B.MAT)) AS FIM,
           B.IDX_MOTIVO
    FROM #TRANC_ENC_BASE AS B
    UNION ALL
    SELECT O.ID_ALUNO, DATEADD(DAY, -O.DIAS_ABERTO, @HOJE), CAST(NULL AS DATE), O.IDX_MOTIVO
    FROM #TRANC_ABERTOS AS O
) AS X;

INSERT INTO TRANCAMENTO (ID_ALUNO, DATA_INICIO_TRANCAMENTO, DATA_FIM_TRANCAMENTO, MOTIVO_DO_TRANCAMENTO)
SELECT T.ID_ALUNO, T.INI, T.FIM, M.MOTIVO
FROM #TRANC_FINAL AS T
JOIN #MOTIVOS AS M ON M.RN = T.IDX_MOTIVO
ORDER BY T.ID_ALUNO;

-- ---------------------------------------------------------------------------
-- 7) PAGAMENTOS (cobrancas): uma linha por vencimento, do dia da matricula ate o
--    cancelamento (ou ate @DIAS_A_VENCER dias a frente, para quem segue ativo).
--    Plano 1 vale ate a troca; depois da troca vale o plano 2.
--    Nao ha cobranca com vencimento dentro de um trancamento.
--    Quem para de pagar (saida 2) nao paga o ciclo K, e depois dele nao ha nova cobranca.
--    Cobranca cuja data de pagamento sorteada cai depois de hoje fica em aberto.
-- ---------------------------------------------------------------------------
SELECT X.ID_ALUNO, X.SEG, X.CICLO, X.VENC, X.ID_PLANO, X.VALOR, X.PERFIL, X.SAIDA_EFET, X.K,
       ABS(CHECKSUM(NEWID()) % 100)    AS SORTEIO,
       1 + ABS(CHECKSUM(NEWID()) % 20) AS ATRASO,
       ABS(CHECKSUM(NEWID()) % 6)      AS ANTECIPA
INTO #COB_BASE
FROM (
    SELECT F.ID_ALUNO, 1 AS SEG, CI.CICLO,
           DATEADD(MONTH, CI.CICLO * F.PER1, F.MAT) AS VENC,
           F.ID_PLANO1 AS ID_PLANO, F.VALOR1 AS VALOR, F.PERFIL, F.SAIDA_EFET, F.K
    FROM #ALUNO_FINAL AS F
    JOIN (SELECT N - 1 AS CICLO FROM #NUM WHERE N <= 39) AS CI ON 1 = 1
    WHERE DATEADD(MONTH, CI.CICLO * F.PER1, F.MAT) < COALESCE(F.DATA_TROCA, F.LIM_VENC)
    UNION ALL
    SELECT F.ID_ALUNO, 2, CI.CICLO,
           DATEADD(MONTH, CI.CICLO * F.PER2, F.DATA_TROCA),
           F.ID_PLANO2, F.VALOR2, F.PERFIL, F.SAIDA_EFET, F.K
    FROM #ALUNO_FINAL AS F
    JOIN (SELECT N - 1 AS CICLO FROM #NUM WHERE N <= 39) AS CI ON 1 = 1
    WHERE F.DATA_TROCA IS NOT NULL
      AND DATEADD(MONTH, CI.CICLO * F.PER2, F.DATA_TROCA) < F.LIM_VENC
) AS X
WHERE NOT (X.SAIDA_EFET = 2 AND X.CICLO > X.K)
  AND NOT EXISTS (SELECT 1 FROM #TRANC_FINAL AS T
                  WHERE T.ID_ALUNO = X.ID_ALUNO
                    AND X.VENC >= T.INI
                    AND (T.FIM IS NULL OR X.VENC < T.FIM));

SELECT Y.ID_ALUNO, Y.ID_PLANO, Y.VALOR, Y.VENC,
       CASE WHEN Y.DATA_CAND > @HOJE THEN NULL ELSE Y.DATA_CAND END AS DATA_PAG
INTO #COB_FINAL
FROM (
    SELECT B.ID_ALUNO, B.ID_PLANO, B.VALOR, B.VENC,
           CASE WHEN B.SAIDA_EFET = 2 AND B.SEG = 1 AND B.CICLO = B.K THEN NULL
                WHEN B.SEG = 1 AND B.CICLO = 0 THEN B.VENC
                WHEN B.SORTEIO < CASE B.PERFIL WHEN 1 THEN 0 WHEN 2 THEN 20 ELSE 60 END
                     THEN DATEADD(DAY, B.ATRASO, B.VENC)
                ELSE DATEADD(DAY, -B.ANTECIPA, B.VENC) END AS DATA_CAND
    FROM #COB_BASE AS B
) AS Y;

INSERT INTO PAGAMENTO (ID_ALUNO, ID_PLANO, VALOR_DEVIDO, VALOR_PAGO,
                       DATA_DE_VENCIMENTO, DATA_DE_PAGAMENTO, VALOR_MULTA)
SELECT ID_ALUNO, ID_PLANO, VALOR,
       CASE WHEN DATA_PAG IS NULL THEN NULL ELSE VALOR END,
       VENC, DATA_PAG,
       CASE WHEN DATA_PAG > VENC THEN ROUND(VALOR * @PCT_MULTA, 2) ELSE 0 END
FROM #COB_FINAL
ORDER BY ID_ALUNO, VENC;

-- ---------------------------------------------------------------------------
-- 8) CONTRATOS COM PERSONAL: 60 ativos + 140 encerrados (alunos distintos)
--    Dentro do periodo de matricula: ativos so para alunos que seguem na academia
--    e encerrados terminam antes do cancelamento (ou antes de hoje).
-- ---------------------------------------------------------------------------
SELECT TOP (@QTD_CONT_ATIVOS) F.ID_ALUNO, F.MAT,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_PERSONAIS_REAL) AS IDX_PERSONAL,
       ABS(CHECKSUM(NEWID()) % 6)                       AS FAIXA,
       ABS(CHECKSUM(NEWID()) % 150)                     AS DIAS_A
INTO #CONT_ATIVOS_BASE
FROM #ALUNO_FINAL AS F
WHERE F.DATA_CANCELAMENTO IS NULL
  AND F.SAIDA_EFET = 0
  AND F.ID_ALUNO NOT IN (SELECT ID_ALUNO FROM #TRANC_ABERTOS)
  AND DATEDIFF(DAY, F.MAT, @HOJE) >= 40
ORDER BY NEWID();

SELECT TOP (@QTD_CONT_ENC) F.ID_ALUNO, F.MAT,
       DATEDIFF(DAY, F.MAT, F.END_EXCL)                 AS TEN,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_PERSONAIS_REAL) AS IDX_PERSONAL,
       ABS(CHECKSUM(NEWID()) % 6)                       AS FAIXA,
       30 + ABS(CHECKSUM(NEWID()) % 91)                 AS DUR,
       ABS(CHECKSUM(NEWID()) % 100000)                  AS R_INI
INTO #CONT_ENC_BASE
FROM #ALUNO_FINAL AS F
WHERE DATEDIFF(DAY, F.MAT, F.END_EXCL) >= 130
  AND F.ID_ALUNO NOT IN (SELECT ID_ALUNO FROM #CONT_ATIVOS_BASE)
ORDER BY NEWID();

INSERT INTO CONTRATO (ID_ALUNO, ID_PERSONAL, VALOR_CONTRATO, INICIO_CONTRATO, FIM_CONTRATO, STATUS_CONTRATO)
SELECT B.ID_ALUNO, P.ID_PERSONAL, 150 + B.FAIXA * 25,
       CASE WHEN DATEADD(DAY, -(10 + B.DIAS_A), @HOJE) < B.MAT THEN B.MAT
            ELSE DATEADD(DAY, -(10 + B.DIAS_A), @HOJE) END,
       NULL, 'ATIVO'
FROM #CONT_ATIVOS_BASE AS B
JOIN #PERSONAIS AS P ON P.RN = B.IDX_PERSONAL;

INSERT INTO CONTRATO (ID_ALUNO, ID_PERSONAL, VALOR_CONTRATO, INICIO_CONTRATO, FIM_CONTRATO, STATUS_CONTRATO)
SELECT B.ID_ALUNO, P.ID_PERSONAL, 150 + B.FAIXA * 25,
       DATEADD(DAY, B.R_INI % (B.TEN - B.DUR), B.MAT),
       DATEADD(DAY, B.DUR, DATEADD(DAY, B.R_INI % (B.TEN - B.DUR), B.MAT)),
       'INATIVO'
FROM #CONT_ENC_BASE AS B
JOIN #PERSONAIS AS P ON P.RN = B.IDX_PERSONAL;

-- ---------------------------------------------------------------------------
-- 9) AULAS COLETIVAS: 6 unidades x 2 salas x 6 dias x 4 horarios = 288 aulas
--    A distribuicao dos instrutores evita conflito de horario (UNIQUE).
-- ---------------------------------------------------------------------------
SELECT U.RN AS U_RN, U.ID_UNIDADE, S.SALA_N, D.RN AS D_RN, D.DIA, H.RN AS H_RN, H.HORA,
       15 + ABS(CHECKSUM(NEWID()) % 16) AS CAPACIDADE
INTO #GRADE
FROM #UNIDADES AS U
CROSS JOIN (VALUES (1), (2)) AS S(SALA_N)
CROSS JOIN #DIAS     AS D
CROSS JOIN #HORARIOS AS H;

INSERT INTO AULA_COLETIVA (ID_MODALIDADE, ID_UNIDADE, ID_INSTRUTOR, SALA,
                           DIA_DA_SEMANA, HORARIO, CAPACIDADE_MAXIMA)
SELECT M.ID_MODALIDADE, G.ID_UNIDADE, I.ID_INSTRUTOR,
       'Sala ' + CAST(G.SALA_N AS VARCHAR(1)),
       G.DIA, G.HORA, G.CAPACIDADE
FROM #GRADE AS G
JOIN #INSTRUTORES AS I
     ON I.RN = 1 + (((G.U_RN - 1) * 2 + (G.SALA_N - 1) + G.D_RN * 7 + G.H_RN * 5) % @QTD_INSTR_REAL)
JOIN #MODALIDADES AS M
     ON M.RN = 1 + ((G.U_RN + G.SALA_N + G.D_RN + G.H_RN) % @QTD_MODAL)
ORDER BY G.U_RN, G.D_RN, G.H_RN, G.SALA_N;

-- ---------------------------------------------------------------------------
-- 10) INSCRICOES EM AULAS: cada aula recebe ate 80% da capacidade
--     So alunos ATIVOS (sem cancelamento) e da MESMA UNIDADE da aula
--     (a trigger de capacidade nunca e violada)
-- ---------------------------------------------------------------------------
INSERT INTO ALUNO_AULA_COLETIVA (ID_ALUNO, ID_AULA)
SELECT X.ID_ALUNO, X.ID_AULA
FROM (
    SELECT A.ID_AULA, A.CAPACIDADE_MAXIMA, AL.ID_ALUNO,
           ROW_NUMBER() OVER (PARTITION BY A.ID_AULA ORDER BY NEWID()) AS RN
    FROM AULA_COLETIVA AS A
    JOIN ALUNO AS AL ON AL.ID_UNIDADE = A.ID_UNIDADE
                    AND AL.DATA_CANCELAMENTO IS NULL
) AS X
WHERE X.RN <= (X.CAPACIDADE_MAXIMA * 8) / 10;

-- ---------------------------------------------------------------------------
-- 11) EQUIPAMENTOS
-- ---------------------------------------------------------------------------
SELECT U.ID_UNIDADE, N.N AS SEQ,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_CATEGORIAS) AS IDX_CAT,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_MARCAS)     AS IDX_MARCA,
       ABS(CHECKSUM(NEWID()) % 100)                 AS SORTEIO
INTO #EQUIP_BASE
FROM #UNIDADES AS U
JOIN #NUM AS N ON N.N <= @EQUIP_POR_UNIDADE;

INSERT INTO EQUIPAMENTO (ID_UNIDADE, ID_CATEGORIA, MARCA, ESTADO)
SELECT B.ID_UNIDADE, C.ID_CATEGORIA, M.MARCA,
       CASE WHEN B.SORTEIO < 25 THEN 'PRATICAMENTE NOVO'
            WHEN B.SORTEIO < 65 THEN 'BOM'
            WHEN B.SORTEIO < 85 THEN 'REGULAR'
            WHEN B.SORTEIO < 95 THEN 'RUIM'
            ELSE 'QUEBRADO' END
FROM #EQUIP_BASE AS B
JOIN #CATEGORIAS AS C ON C.RN = B.IDX_CAT
JOIN #MARCAS     AS M ON M.RN = B.IDX_MARCA
ORDER BY B.ID_UNIDADE, B.SEQ;

SELECT CAST(ROW_NUMBER() OVER (ORDER BY ID_EQUIPAMENTO) AS INT) AS RN, ID_EQUIPAMENTO
INTO #EQUIPAMENTOS FROM EQUIPAMENTO;

DECLARE @QTD_EQUIP INT = (SELECT COUNT(*) FROM #EQUIPAMENTOS);

-- ---------------------------------------------------------------------------
-- 12) MANUTENCOES: 200 concluidas + 15 em aberto (equipamentos distintos)
-- ---------------------------------------------------------------------------
SELECT N.N,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_EQUIP)      AS IDX_EQUIP,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_TERC)       AS IDX_TERC,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_PROBLEMAS)  AS IDX_PROB,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_RELATORIOS) AS IDX_REL,
       30 + ABS(CHECKSUM(NEWID()) % 700)            AS DIAS,
       1 + ABS(CHECKSUM(NEWID()) % 20)              AS DURACAO
INTO #MANUT_BASE
FROM #NUM AS N
WHERE N.N <= 200;

INSERT INTO MANUTENCAO (ID_EQUIPAMENTO, ID_TERCEIRIZADO, DATA_REQUISICAO, DATA_FIM_MANUTENCAO,
                        DESCRICAO_PROBLEMA, RELATORIO_DO_QUE_FOI_FEITO)
SELECT E.ID_EQUIPAMENTO, T.ID_TERCEIRIZADO,
       DATEADD(DAY, -B.DIAS, @HOJE),
       DATEADD(DAY, B.DURACAO, DATEADD(DAY, -B.DIAS, @HOJE)),
       P.PROBLEMA, R.RELATORIO
FROM #MANUT_BASE AS B
JOIN #EQUIPAMENTOS   AS E ON E.RN = B.IDX_EQUIP
JOIN #TERCEIRIZADOS  AS T ON T.RN = B.IDX_TERC
JOIN #PROBLEMAS      AS P ON P.RN = B.IDX_PROB
JOIN #RELATORIOS     AS R ON R.RN = B.IDX_REL
ORDER BY B.N;

SELECT X.ID_EQUIPAMENTO,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_TERC)      AS IDX_TERC,
       1 + ABS(CHECKSUM(NEWID()) % @QTD_PROBLEMAS) AS IDX_PROB,
       1 + ABS(CHECKSUM(NEWID()) % 20)             AS DIAS
INTO #MANUT_ABERTA_BASE
FROM (SELECT TOP (15) ID_EQUIPAMENTO
      FROM EQUIPAMENTO
      WHERE ESTADO IN ('RUIM','QUEBRADO')
      ORDER BY NEWID()) AS X;

INSERT INTO MANUTENCAO (ID_EQUIPAMENTO, ID_TERCEIRIZADO, DATA_REQUISICAO, DATA_FIM_MANUTENCAO,
                        DESCRICAO_PROBLEMA, RELATORIO_DO_QUE_FOI_FEITO)
SELECT B.ID_EQUIPAMENTO, T.ID_TERCEIRIZADO,
       DATEADD(DAY, -B.DIAS, @HOJE),
       NULL,
       P.PROBLEMA,
       NULL
FROM #MANUT_ABERTA_BASE AS B
JOIN #TERCEIRIZADOS AS T ON T.RN = B.IDX_TERC
JOIN #PROBLEMAS     AS P ON P.RN = B.IDX_PROB;

-- ---------------------------------------------------------------------------
-- 13) CHECK-INS (o maior volume de linhas do banco)
--     Para cada aluno, olha cada dia entre a matricula e o cancelamento (ou hoje)
--     e sorteia se ele foi treinar. Regras:
--       - segunda a sabado, sempre na unidade do aluno, no maximo 1 por dia
--       - nunca durante um trancamento
--       - nunca com a entrada bloqueada por falta de pagamento (tabela #BLOQUEIO)
--       - cada aluno tem um perfil de frequencia (1 a 5 vezes por semana)
--         e um turno preferido (manha, almoco ou noite); 20% das vezes vai em outro turno
--       - a frequencia varia com o mes (janeiro forte, julho e dezembro fracos)
--       - nos 30 dias antes de cancelar ou parar de pagar a frequencia cai (~35% do normal)
--       - sabado so de manha (08:00 a 11:59)
-- ---------------------------------------------------------------------------
-- Calendario: um dia por linha. DOW: 0 = segunda ... 5 = sabado, 6 = domingo
-- (01/01/1900 foi uma segunda-feira, entao nao depende da configuracao de idioma)
SELECT X.DT,
       DATEDIFF(DAY, CAST('19000101' AS DATE), X.DT) % 7 AS DOW,
       CASE MONTH(X.DT)
            WHEN 1 THEN 130 WHEN 2 THEN 115 WHEN 3 THEN 105 WHEN 4 THEN 100
            WHEN 5 THEN 100 WHEN 6 THEN 90  WHEN 7 THEN 85  WHEN 8 THEN 100
            WHEN 9 THEN 100 WHEN 10 THEN 100 WHEN 11 THEN 95 ELSE 85 END AS SAZ
INTO #CAL
FROM (
    SELECT DATEADD(DAY, N.N - 1, @PRIMEIRO_MES) AS DT
    FROM #NUM AS N
    WHERE DATEADD(DAY, N.N - 1, @PRIMEIRO_MES) <= @HOJE
) AS X;

-- Bloqueios: de INI (primeiro dia apos a tolerancia) ate FIM (exclusive: no dia do
-- pagamento o aluno ja entra). FIM nulo = nao pagou, continua bloqueado.
SELECT C.ID_ALUNO,
       DATEADD(DAY, @DIAS_TOLERANCIA + 1, C.VENC) AS INI,
       C.DATA_PAG AS FIM
INTO #BLOQUEIO
FROM #COB_FINAL AS C
WHERE DATEADD(DAY, @DIAS_TOLERANCIA + 1, C.VENC) <= @HOJE
  AND (C.DATA_PAG IS NULL OR C.DATA_PAG > DATEADD(DAY, @DIAS_TOLERANCIA + 1, C.VENC));

-- Etapa 1: sorteia quais dias cada aluno foi treinar (probabilidade em "por mil")
SELECT F.ID_ALUNO, F.ID_UNIDADE, C.DT, C.DOW, F.TURNO,
       ABS(CHECKSUM(NEWID()) % 100)    AS R_PREF,
       ABS(CHECKSUM(NEWID()) % 100)    AS R_TURNO_ALT,
       ABS(CHECKSUM(NEWID()) % 100000) AS R_HORA
INTO #CHK_BASE
FROM #ALUNO_FINAL AS F
JOIN #CAL AS C ON C.DT >= F.MAT AND C.DT < F.END_EXCL
WHERE C.DOW <= 5
  AND NOT EXISTS (SELECT 1 FROM #TRANC_FINAL AS T
                  WHERE T.ID_ALUNO = F.ID_ALUNO
                    AND C.DT >= T.INI
                    AND (T.FIM IS NULL OR C.DT < T.FIM))
  AND NOT EXISTS (SELECT 1 FROM #BLOQUEIO AS BL
                  WHERE BL.ID_ALUNO = F.ID_ALUNO
                    AND C.DT >= BL.INI
                    AND (BL.FIM IS NULL OR C.DT < BL.FIM))
  AND ABS(CHECKSUM(NEWID()) % 1000) <
      (F.FREQ * 1000 / 6) * C.SAZ / 100
      * CASE WHEN C.DT >= F.INI_QUEDA THEN 35 ELSE 100 END / 100;

-- Etapa 2: escolhe o horario. Turnos: 1 = 06:00-08:59, 2 = 11:30-13:29, 3 = 17:30-20:59
INSERT INTO CHECKIN (ID_ALUNO, ID_UNIDADE, DATA_CHECKIN, HORARIO_CHECKIN)
SELECT B.ID_ALUNO, B.ID_UNIDADE, B.DT,
       DATEADD(SECOND,
               CASE B.TURNO_EF
                    WHEN 0 THEN 28800 + B.R_HORA % 14400
                    WHEN 1 THEN 21600 + B.R_HORA % 10800
                    WHEN 2 THEN 41400 + B.R_HORA % 7200
                    ELSE        63000 + B.R_HORA % 12600 END,
               CAST('00:00:00' AS TIME(0)))
FROM (
    SELECT K.ID_ALUNO, K.ID_UNIDADE, K.DT, K.R_HORA,
           CASE WHEN K.DOW = 5 THEN 0
                WHEN K.R_PREF < 80 THEN K.TURNO
                WHEN K.R_TURNO_ALT < 35 THEN 1
                WHEN K.R_TURNO_ALT < 45 THEN 2
                ELSE 3 END AS TURNO_EF
    FROM #CHK_BASE AS K
) AS B
ORDER BY B.DT, B.ID_ALUNO;

COMMIT TRANSACTION;

-- ---------------------------------------------------------------------------
-- CONFERENCIA 1: linhas por tabela
-- ---------------------------------------------------------------------------
SELECT 'CIDADE' AS TABELA, COUNT(*) AS LINHAS FROM CIDADE
UNION ALL SELECT 'CEP',                 COUNT(*) FROM CEP
UNION ALL SELECT 'UNIDADE',             COUNT(*) FROM UNIDADE
UNION ALL SELECT 'CATEGORIA',           COUNT(*) FROM CATEGORIA
UNION ALL SELECT 'TERCEIRIZADO',        COUNT(*) FROM TERCEIRIZADO
UNION ALL SELECT 'PLANO',               COUNT(*) FROM PLANO
UNION ALL SELECT 'MODALIDADE',          COUNT(*) FROM MODALIDADE
UNION ALL SELECT 'INSTRUTOR',           COUNT(*) FROM INSTRUTOR
UNION ALL SELECT 'PERSONAL',            COUNT(*) FROM PERSONAL
UNION ALL SELECT 'ALUNO',               COUNT(*) FROM ALUNO
UNION ALL SELECT 'PAGAMENTO',           COUNT(*) FROM PAGAMENTO
UNION ALL SELECT 'TRANCAMENTO',         COUNT(*) FROM TRANCAMENTO
UNION ALL SELECT 'CONTRATO',            COUNT(*) FROM CONTRATO
UNION ALL SELECT 'CHECKIN',             COUNT(*) FROM CHECKIN
UNION ALL SELECT 'AULA_COLETIVA',       COUNT(*) FROM AULA_COLETIVA
UNION ALL SELECT 'ALUNO_AULA_COLETIVA', COUNT(*) FROM ALUNO_AULA_COLETIVA
UNION ALL SELECT 'EQUIPAMENTO',         COUNT(*) FROM EQUIPAMENTO
UNION ALL SELECT 'MANUTENCAO',          COUNT(*) FROM MANUTENCAO;

-- ---------------------------------------------------------------------------
-- CONFERENCIA 2: a "historia" que o dashboard vai contar
-- ---------------------------------------------------------------------------
-- Alunos: total, cancelados e quantos estao trancados hoje
SELECT COUNT(*) AS TOTAL_ALUNOS,
       SUM(CASE WHEN A.DATA_CANCELAMENTO IS NOT NULL THEN 1 ELSE 0 END) AS CANCELADOS,
       CAST(100.0 * SUM(CASE WHEN A.DATA_CANCELAMENTO IS NOT NULL THEN 1 ELSE 0 END) / COUNT(*)
            AS DECIMAL(5,2)) AS PCT_CANCELADOS,
       (SELECT COUNT(*) FROM TRANCAMENTO WHERE DATA_FIM_TRANCAMENTO IS NULL) AS TRANCADOS_HOJE,
       MIN(A.DATA_MATRICULA) AS PRIMEIRA_MATRICULA,
       MAX(A.DATA_MATRICULA) AS ULTIMA_MATRICULA
FROM ALUNO AS A;

-- Situacao das cobrancas (4 situacoes, calculadas a partir das datas)
SELECT CASE WHEN DATA_DE_PAGAMENTO IS NOT NULL AND DATA_DE_PAGAMENTO <= DATA_DE_VENCIMENTO THEN '1 - PAGO EM DIA'
            WHEN DATA_DE_PAGAMENTO IS NOT NULL                                             THEN '2 - PAGO COM ATRASO'
            WHEN DATA_DE_VENCIMENTO >= @HOJE                                               THEN '3 - EM ABERTO (A VENCER)'
            ELSE                                                                                '4 - INADIMPLENTE' END AS SITUACAO,
       COUNT(*)            AS QTD,
       SUM(VALOR_DEVIDO)   AS VALOR_DEVIDO_TOTAL
FROM PAGAMENTO
GROUP BY CASE WHEN DATA_DE_PAGAMENTO IS NOT NULL AND DATA_DE_PAGAMENTO <= DATA_DE_VENCIMENTO THEN '1 - PAGO EM DIA'
              WHEN DATA_DE_PAGAMENTO IS NOT NULL                                             THEN '2 - PAGO COM ATRASO'
              WHEN DATA_DE_VENCIMENTO >= @HOJE                                               THEN '3 - EM ABERTO (A VENCER)'
              ELSE                                                                                '4 - INADIMPLENTE' END
ORDER BY SITUACAO;

-- Horarios de pico: check-ins por hora do dia
SELECT DATEPART(HOUR, HORARIO_CHECKIN) AS HORA, COUNT(*) AS CHECKINS
FROM CHECKIN
GROUP BY DATEPART(HOUR, HORARIO_CHECKIN)
ORDER BY HORA;

-- ---------------------------------------------------------------------------
-- CONFERENCIA 3: validacoes de coerencia (a coluna VIOLACOES deve ser 0 em todas)
-- ---------------------------------------------------------------------------
SELECT 'Check-in antes da matricula ou depois do cancelamento' AS REGRA, COUNT(*) AS VIOLACOES
FROM CHECKIN AS C
JOIN ALUNO AS A ON A.ID_ALUNO = C.ID_ALUNO
WHERE C.DATA_CHECKIN < A.DATA_MATRICULA
   OR (A.DATA_CANCELAMENTO IS NOT NULL AND C.DATA_CHECKIN >= A.DATA_CANCELAMENTO)
UNION ALL
SELECT 'Check-in em unidade diferente da unidade do aluno', COUNT(*)
FROM CHECKIN AS C
JOIN ALUNO AS A ON A.ID_ALUNO = C.ID_ALUNO
WHERE C.ID_UNIDADE <> A.ID_UNIDADE
UNION ALL
SELECT 'Check-in durante trancamento', COUNT(*)
FROM CHECKIN AS C
JOIN TRANCAMENTO AS T ON T.ID_ALUNO = C.ID_ALUNO
WHERE C.DATA_CHECKIN >= T.DATA_INICIO_TRANCAMENTO
  AND (T.DATA_FIM_TRANCAMENTO IS NULL OR C.DATA_CHECKIN < T.DATA_FIM_TRANCAMENTO)
UNION ALL
SELECT 'Check-in com entrada bloqueada por falta de pagamento', COUNT(*)
FROM CHECKIN AS C
JOIN PAGAMENTO AS P ON P.ID_ALUNO = C.ID_ALUNO
WHERE C.DATA_CHECKIN > DATEADD(DAY, @DIAS_TOLERANCIA, P.DATA_DE_VENCIMENTO)
  AND (P.DATA_DE_PAGAMENTO IS NULL OR C.DATA_CHECKIN < P.DATA_DE_PAGAMENTO)
UNION ALL
SELECT 'Aluno com mais de uma cobranca vencida e nao paga', COUNT(*)
FROM (
    SELECT ID_ALUNO
    FROM PAGAMENTO
    WHERE DATA_DE_PAGAMENTO IS NULL AND DATA_DE_VENCIMENTO < @HOJE
    GROUP BY ID_ALUNO
    HAVING COUNT(*) > 1
) AS X
UNION ALL
SELECT 'Cobranca com vencimento durante trancamento', COUNT(*)
FROM PAGAMENTO AS P
JOIN TRANCAMENTO AS T ON T.ID_ALUNO = P.ID_ALUNO
WHERE P.DATA_DE_VENCIMENTO >= T.DATA_INICIO_TRANCAMENTO
  AND (T.DATA_FIM_TRANCAMENTO IS NULL OR P.DATA_DE_VENCIMENTO < T.DATA_FIM_TRANCAMENTO)
UNION ALL
SELECT 'Cobranca com vencimento antes da matricula ou depois do cancelamento', COUNT(*)
FROM PAGAMENTO AS P
JOIN ALUNO AS A ON A.ID_ALUNO = P.ID_ALUNO
WHERE P.DATA_DE_VENCIMENTO < A.DATA_MATRICULA
   OR (A.DATA_CANCELAMENTO IS NOT NULL AND P.DATA_DE_VENCIMENTO >= A.DATA_CANCELAMENTO)
UNION ALL
SELECT 'Trancamento fora do periodo de matricula', COUNT(*)
FROM TRANCAMENTO AS T
JOIN ALUNO AS A ON A.ID_ALUNO = T.ID_ALUNO
WHERE T.DATA_INICIO_TRANCAMENTO < A.DATA_MATRICULA
   OR (A.DATA_CANCELAMENTO IS NOT NULL
       AND COALESCE(T.DATA_FIM_TRANCAMENTO, @HOJE) >= A.DATA_CANCELAMENTO)
UNION ALL
SELECT 'Contrato com personal fora do periodo de matricula', COUNT(*)
FROM CONTRATO AS C
JOIN ALUNO AS A ON A.ID_ALUNO = C.ID_ALUNO
WHERE C.INICIO_CONTRATO < A.DATA_MATRICULA
   OR (A.DATA_CANCELAMENTO IS NOT NULL
       AND COALESCE(C.FIM_CONTRATO, @HOJE) >= A.DATA_CANCELAMENTO)
UNION ALL
SELECT 'Aluno matriculado em aula de outra unidade', COUNT(*)
FROM ALUNO_AULA_COLETIVA AS I
JOIN ALUNO AS A ON A.ID_ALUNO = I.ID_ALUNO
JOIN AULA_COLETIVA AS AC ON AC.ID_AULA = I.ID_AULA
WHERE AC.ID_UNIDADE <> A.ID_UNIDADE;

SELECT TOP (5) * FROM VW_ALUNO_COM_IDADE ORDER BY ID_ALUNO;

END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
