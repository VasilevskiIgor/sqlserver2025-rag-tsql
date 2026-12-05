/* 07_scale.sql (optional)
   ~19k rows: embedding time, search time, table size. Optionally a vector index (preview).
   Note: the rows are copies (they differ only by an order number), so the TOP 5 will contain "duplicates" of the same case.
   Measure quality on the base set (IsVolume = 0); this script measures performance only.
*/
USE RagDemo;
GO

-- 1. Size before
EXEC sp_spaceused N'dbo.ReturnCase';
GO

-- 2. 48 comments × 400 order numbers = 19,200 rows
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision, IsVolume)
SELECT r.BaseId, r.Category, r.ReasonCode,
       CONCAT(N'Zamówienie ', 100000 + s.value, N'. ', r.CustomerComment),   -- "Order 100001. <comment>"
       r.Diagnosis, r.Decision, 1
FROM dbo.ReturnCase AS r
CROSS JOIN GENERATE_SERIES(1, 400) AS s
WHERE r.IsVolume = 0;

SELECT IsVolume, COUNT(*) AS Cnt FROM dbo.ReturnCase GROUP BY IsVolume;
GO

-- 3. Embeddings for the volume rows: note the time (several minutes; much longer without a GPU).
--    If the Agent job is running, disable it during the measurement so the work does not run twice:
EXEC msdb.dbo.sp_update_job @job_name = N'RagDemo - refresh embeddings', @enabled = 0;

DECLARE @t0 datetime2(3) = SYSDATETIME();
EXEC dbo.usp_RefreshReturnEmbeddings @BatchSize = 200;
SELECT DATEDIFF(second, @t0, SYSDATETIME()) AS ElapsedSec;

EXEC msdb.dbo.sp_update_job @job_name = N'RagDemo - refresh embeddings', @enabled = 1;
GO

-- 4. Size after (compare "data": 1024 × 4 bytes ≈ 4 KB per row for the vector alone)
EXEC sp_spaceused N'dbo.ReturnCase';
GO

-- 5. Exact search (ENN) on ~19k rows. Run it a few times, note CPU/elapsed from the Messages tab.
--    Turn on Actual Execution Plan (Ctrl+M): full scan + Sort, as expected for exact search.
DECLARE @q vector(1024) = AI_GENERATE_EMBEDDINGS(N'Buty uwierają z boku, choć długość się zgadza' USE MODEL RagEmbeddings);

SET STATISTICS TIME, IO ON;
SELECT TOP (5) ReturnCaseId, BaseId, CustomerComment,
       VECTOR_DISTANCE('cosine', @q, Embedding) AS Distance
FROM dbo.ReturnCase
WHERE Embedding IS NOT NULL
ORDER BY Distance;

-- with a relational filter ("WHERE + vector")
SELECT TOP (5) ReturnCaseId, BaseId, CustomerComment,
       VECTOR_DISTANCE('cosine', @q, Embedding) AS Distance
FROM dbo.ReturnCase
WHERE Embedding IS NOT NULL
  AND Category = 'SHOES'
ORDER BY Distance;
SET STATISTICS TIME, IO OFF;
GO

/* 6. OPTIONAL: vector index (DiskANN), in PREVIEW in SQL Server 2025.
   Check the documentation first (CREATE VECTOR INDEX, VECTOR_SEARCH):
   - requires ALTER DATABASE SCOPED CONFIGURATION SET PREVIEW_FEATURES = ON,
   - preview limitations (e.g. whether the table can still be modified after the index is created),
   - the current syntax of approximate search.
   At ~19k rows the documentation still recommends exact search, so this is mainly for comparison.

ALTER DATABASE SCOPED CONFIGURATION SET PREVIEW_FEATURES = ON;

CREATE VECTOR INDEX VIX_ReturnCase_Embedding
ON dbo.ReturnCase (Embedding)
WITH (METRIC = 'cosine', TYPE = 'diskann');

DECLARE @q vector(1024) = AI_GENERATE_EMBEDDINGS(N'Buty uwierają z boku, choć długość się zgadza' USE MODEL RagEmbeddings);
SELECT t.ReturnCaseId, t.CustomerComment, s.distance
FROM VECTOR_SEARCH(
        TABLE      = dbo.ReturnCase AS t,
        COLUMN     = Embedding,
        SIMILAR_TO = @q,
        METRIC     = 'cosine',
        TOP_N      = 5
     ) AS s
ORDER BY s.distance;
*/

-- 7. Remove the volume rows after measuring, so the RAG tests run on clean data
-- DELETE FROM dbo.ReturnCase WHERE IsVolume = 1;
