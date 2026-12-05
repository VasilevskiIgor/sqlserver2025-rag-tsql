/* 04_search_eval.sql
   Semantic search + retrieval accuracy on test queries.
*/
USE RagDemo;
GO

-- 1. A single search (for a screenshot and the execution plan: Ctrl+M in SSMS)
--    First, for comparison, LIKE: it finds nothing, because nobody in the data wrote "uwierają" (= "pinch").
SELECT ReturnCaseId, CustomerComment FROM dbo.ReturnCase WHERE CustomerComment LIKE N'%uwieraj%';

SET STATISTICS TIME ON;

-- "The shoes pinch at the side, although the length is right"
DECLARE @q vector(1024) = AI_GENERATE_EMBEDDINGS(N'Buty uwierają z boku, choć długość się zgadza' USE MODEL RagEmbeddings);

SELECT TOP (5)
       ReturnCaseId, BaseId, Category, ReasonCode, CustomerComment,
       VECTOR_DISTANCE('cosine', @q, Embedding) AS Distance
FROM dbo.ReturnCase
WHERE Embedding IS NOT NULL
  AND IsVolume = 0
ORDER BY Distance;

SET STATISTICS TIME OFF;
GO

-- 2. Test queries: ExpectedBaseId = the case that should come first; NULL = nothing similar in the data
--    The texts deliberately avoid the keywords used in the data (different wording, colloquial, sometimes another language).
DROP TABLE IF EXISTS #TestQuery;
CREATE TABLE #TestQuery (QueryId int PRIMARY KEY, Category varchar(20), QueryText nvarchar(500), ExpectedBaseId int NULL);
INSERT #TestQuery VALUES
-- Polish, different wording than in the data
(1,  'PL',       N'Buty uwierają z boku, choć długość się zgadza', 4),        -- shoes pinch at the side, length is fine
(2,  'PL',       N'Koszulka po praniu zrobiła się dziecięca', 3),             -- after washing the T-shirt is child-sized
(3,  'PL',       N'Odcień zupełnie nie ten co w sklepie internetowym', 2),    -- the shade is not the one shown online
(4,  'PL',       N'Paczka cała mokra, coś się rozlało w środku', 13),         -- parcel soaked, something spilled inside
(5,  'PL',       N'Zamiast czajnika dostałem toster', 9),                     -- got a toaster instead of a kettle
(6,  'PL',       N'Nie da się uruchomić, zero reakcji', 8),                   -- cannot be started, no reaction
(7,  'PL',       N'Twarz mi spuchła po użyciu tego kremu', 12),               -- my face swelled after using the cream
(8,  'PL',       N'Za późno doszło, impreza już była', 14),                   -- arrived too late, the party was over
-- English, while the data also contains Polish comments
(9,  'EN',       N'Jacket is a size smaller than the chart says', 1),
(10, 'EN',       N'Charger only does slow charging with my Samsung', 7),
(11, 'EN',       N'Shoe sole is peeling off already', 5),
(12, 'EN',       N'Accidentally bought it twice', 15),
-- not a return at all (used to choose the similarity threshold)
(13, 'NO-MATCH', N'Kiedy dostanę fakturę VAT za zamówienie?', NULL),         -- when will I get the VAT invoice?
(14, 'NO-MATCH', N'Chcę zmienić adres dostawy w zamówieniu', NULL),           -- I want to change the delivery address
(15, 'NO-MATCH', N'Paczkomat nie otwiera skrytki', NULL);                     -- the parcel locker does not open

-- 3. TOP 5 for every query
DROP TABLE IF EXISTS #Result;
SELECT q.QueryId, q.Category, q.QueryText, q.ExpectedBaseId,
       r.Rnk, r.BaseId, r.CustomerComment, r.Distance
INTO #Result
FROM #TestQuery AS q
CROSS APPLY (SELECT CAST(AI_GENERATE_EMBEDDINGS(q.QueryText USE MODEL RagEmbeddings) AS vector(1024)) AS v) AS e
CROSS APPLY (
    SELECT TOP (5)
           rc.BaseId, rc.CustomerComment,
           VECTOR_DISTANCE('cosine', e.v, rc.Embedding) AS Distance,
           ROW_NUMBER() OVER (ORDER BY VECTOR_DISTANCE('cosine', e.v, rc.Embedding)) AS Rnk
    FROM dbo.ReturnCase AS rc
    WHERE rc.Embedding IS NOT NULL AND rc.IsVolume = 0
    ORDER BY Distance
) AS r;

SELECT * FROM #Result ORDER BY QueryId, Rnk;

-- 4. Summary per query
SELECT q.QueryId, q.Category, q.QueryText, q.ExpectedBaseId,
       MAX(CASE WHEN r.Rnk = 1 THEN r.BaseId END)                               AS Top1BaseId,
       MAX(CASE WHEN r.Rnk = 1 THEN r.Distance END)                             AS Top1Distance,
       CASE WHEN MAX(CASE WHEN r.Rnk = 1 AND r.BaseId = q.ExpectedBaseId THEN 1 END) = 1 THEN 1 ELSE 0 END AS HitTop1,
       CASE WHEN MAX(CASE WHEN r.BaseId = q.ExpectedBaseId THEN 1 END) = 1 THEN 1 ELSE 0 END            AS HitTop5
FROM #TestQuery AS q
JOIN #Result AS r ON r.QueryId = q.QueryId
GROUP BY q.QueryId, q.Category, q.QueryText, q.ExpectedBaseId
ORDER BY q.QueryId;

-- 5. Accuracy per category ("X of Y queries found the right case first")
WITH s AS (
    SELECT q.QueryId, q.Category,
           MAX(CASE WHEN r.Rnk = 1 AND r.BaseId = q.ExpectedBaseId THEN 1 ELSE 0 END) AS HitTop1,
           MAX(CASE WHEN r.BaseId = q.ExpectedBaseId THEN 1 ELSE 0 END)              AS HitTop5
    FROM #TestQuery AS q
    JOIN #Result AS r ON r.QueryId = q.QueryId
    WHERE q.ExpectedBaseId IS NOT NULL
    GROUP BY q.QueryId, q.Category
)
SELECT Category, COUNT(*) AS Queries, SUM(HitTop1) AS HitTop1, SUM(HitTop5) AS HitTop5
FROM s
GROUP BY ROLLUP (Category);

-- 6. Similarity threshold: compare the worst correct hit with the best result for queries that have no match.
--    Set @MaxDistance in the RAG procedure between these values. If the ranges overlap, no threshold separates them
--    perfectly: that is why the prompt also tells the model to say when the cases do not match.
SELECT
    (SELECT MAX(Distance) FROM #Result r JOIN #TestQuery q ON q.QueryId = r.QueryId
      WHERE r.Rnk = 1 AND q.ExpectedBaseId = r.BaseId)          AS WorstCorrectTop1Distance,
    (SELECT MIN(Distance) FROM #Result r JOIN #TestQuery q ON q.QueryId = r.QueryId
      WHERE r.Rnk = 1 AND q.ExpectedBaseId IS NULL)             AS BestNoMatchTop1Distance;
GO
