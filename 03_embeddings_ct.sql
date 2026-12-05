/* 03_embeddings_ct.sql
   Keeping embeddings up to date: Change Tracking + a procedure that works in small batches + a SQL Server Agent job.
   Rule: NEVER call the model inside a transaction that writes business data.
   Only CustomerComment is embedded, because a new return arrives with exactly this kind of text.
*/
USE RagDemo;
GO

-- 1. Change Tracking on the database and the table
--    (with the column mask, so a change of the comment can be told apart from writing the embedding itself)
IF NOT EXISTS (SELECT 1 FROM sys.change_tracking_databases WHERE database_id = DB_ID())
    ALTER DATABASE CURRENT SET CHANGE_TRACKING = ON (CHANGE_RETENTION = 2 DAYS, AUTO_CLEANUP = ON);
GO
IF NOT EXISTS (SELECT 1 FROM sys.change_tracking_tables WHERE object_id = OBJECT_ID(N'dbo.ReturnCase'))
    ALTER TABLE dbo.ReturnCase ENABLE CHANGE_TRACKING WITH (TRACK_COLUMNS_UPDATED = ON);
GO

-- 2. Sync state (last processed Change Tracking version)
IF OBJECT_ID(N'dbo.EmbeddingSyncState') IS NULL
    CREATE TABLE dbo.EmbeddingSyncState (
        TableName   sysname      NOT NULL CONSTRAINT PK_EmbeddingSyncState PRIMARY KEY,
        LastVersion bigint       NOT NULL,
        LastRunAt   datetime2(0) NOT NULL,
        RowsDone    int          NOT NULL
    );
GO
-- The table was recreated in 02, so any old Change Tracking version is meaningless
DELETE FROM dbo.EmbeddingSyncState WHERE TableName = N'dbo.ReturnCase';
GO

-- 3. Procedure that refreshes embeddings
CREATE OR ALTER PROCEDURE dbo.usp_RefreshReturnEmbeddings
    @BatchSize int = 50
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    DECLARE @tableId int    = OBJECT_ID(N'dbo.ReturnCase');
    DECLARE @to      bigint = CHANGE_TRACKING_CURRENT_VERSION();       -- "to" version, taken at the start
    DECLARE @from    bigint = (SELECT LastVersion FROM dbo.EmbeddingSyncState WHERE TableName = N'dbo.ReturnCase');
    DECLARE @textCol int    = COLUMNPROPERTY(@tableId, 'CustomerComment', 'ColumnId');

    CREATE TABLE #todo (RowNum int IDENTITY(1,1) PRIMARY KEY, ReturnCaseId int NOT NULL UNIQUE);

    -- a) new rows and rows with a changed comment since the last run
    IF @from IS NOT NULL AND @from >= CHANGE_TRACKING_MIN_VALID_VERSION(@tableId)
        INSERT #todo (ReturnCaseId)
        SELECT ct.ReturnCaseId
        FROM CHANGETABLE(CHANGES dbo.ReturnCase, @from) AS ct
        WHERE ct.SYS_CHANGE_OPERATION = 'I'
           OR (ct.SYS_CHANGE_OPERATION = 'U'
               AND CHANGE_TRACKING_IS_COLUMN_IN_MASK(@textCol, ct.SYS_CHANGE_COLUMNS) = 1);

    -- b) rows without an embedding (first load, earlier failure, lost Change Tracking version)
    INSERT #todo (ReturnCaseId)
    SELECT r.ReturnCaseId
    FROM dbo.ReturnCase AS r
    WHERE r.Embedding IS NULL
      AND NOT EXISTS (SELECT 1 FROM #todo AS t WHERE t.ReturnCaseId = r.ReturnCaseId);

    -- c) in batches: every batch is a separate, short transaction (autocommit)
    DECLARE @n int = 0, @max int = ISNULL((SELECT MAX(RowNum) FROM #todo), 0);
    WHILE @n < @max
    BEGIN
        UPDATE r
        SET Embedding = AI_GENERATE_EMBEDDINGS(r.CustomerComment USE MODEL RagEmbeddings)
        FROM dbo.ReturnCase AS r
        JOIN #todo AS t ON t.ReturnCaseId = r.ReturnCaseId
        WHERE t.RowNum > @n AND t.RowNum <= @n + @BatchSize;

        SET @n += @BatchSize;
    END;

    -- d) save the version only after success; after a failure the next run simply processes everything again (idempotent)
    UPDATE dbo.EmbeddingSyncState
    SET LastVersion = @to, LastRunAt = SYSUTCDATETIME(), RowsDone = @max
    WHERE TableName = N'dbo.ReturnCase';

    IF @@ROWCOUNT = 0
        INSERT dbo.EmbeddingSyncState (TableName, LastVersion, LastRunAt, RowsDone)
        VALUES (N'dbo.ReturnCase', @to, SYSUTCDATETIME(), @max);

    SELECT @max AS RowsProcessed;
END;
GO

-- 4. First load (note the time: the first call also loads the model into memory)
DECLARE @t0 datetime2(3) = SYSDATETIME();
EXEC dbo.usp_RefreshReturnEmbeddings @BatchSize = 50;
SELECT DATEDIFF(millisecond, @t0, SYSDATETIME()) AS ElapsedMs;

SELECT COUNT(*) AS Total, COUNT(Embedding) AS WithEmbedding FROM dbo.ReturnCase;   -- 48 / 48
GO

-- 5. Incremental test: a new return is inserted immediately, its embedding appears after the procedure runs
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
VALUES (4, 'SHOES', 'SIZE', N'Na długość dobre, ale uciskają w szerokości',
        N'Długość buta zgodna z rozmiarem, ale kopyto jest wąskie; problem dotyczy szerokości stopy.',
        N'Bez śladów noszenia: przyjąć na stan. Dopisać w opisie produktu informację o wąskim kopycie.');

EXEC dbo.usp_RefreshReturnEmbeddings;   -- expected: RowsProcessed = 1
EXEC dbo.usp_RefreshReturnEmbeddings;   -- expected: RowsProcessed = 0 (writing the embedding does not trigger a recalculation)
GO

-- 6. SQL Server Agent job: every minute (optional; you can also run the procedure manually before tests)
--    Requires SQL Server Agent to be running.
USE msdb;
GO
IF EXISTS (SELECT 1 FROM msdb.dbo.sysjobs WHERE name = N'RagDemo - refresh embeddings')
    EXEC msdb.dbo.sp_delete_job @job_name = N'RagDemo - refresh embeddings';

EXEC msdb.dbo.sp_add_job        @job_name = N'RagDemo - refresh embeddings';
EXEC msdb.dbo.sp_add_jobstep    @job_name = N'RagDemo - refresh embeddings', @step_name = N'refresh',
                                @subsystem = N'TSQL', @database_name = N'RagDemo',
                                @command = N'EXEC dbo.usp_RefreshReturnEmbeddings @BatchSize = 50;';
EXEC msdb.dbo.sp_add_jobschedule @job_name = N'RagDemo - refresh embeddings', @name = N'every minute',
                                @freq_type = 4, @freq_interval = 1,
                                @freq_subday_type = 4, @freq_subday_interval = 1;
EXEC msdb.dbo.sp_add_jobserver  @job_name = N'RagDemo - refresh embeddings';
GO
USE RagDemo;
GO
