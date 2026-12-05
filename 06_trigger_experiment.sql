/* 06_trigger_experiment.sql
   Experiment: computing the embedding in a trigger (the "elegant" but wrong option).
   Measures: INSERT time with and without the trigger, and what happens to the INSERT when the model is unavailable.
   The trigger is dropped at the end.
*/
USE RagDemo;
GO

-- 1. INSERT without a trigger (baseline). Run it 3 times, note the times.
DECLARE @t0 datetime2(3) = SYSDATETIME();
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
VALUES (11, 'HOME', 'CHANGED_MIND', N'Test: zasłony nie pasują do pokoju 01', N'test', N'test');
SELECT DATEDIFF(millisecond, @t0, SYSDATETIME()) AS InsertMs_NoTrigger;
GO

-- 2. Trigger that computes the embedding inside the same transaction
CREATE OR ALTER TRIGGER dbo.trg_ReturnCase_Embedding
ON dbo.ReturnCase
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(CustomerComment) RETURN;

    UPDATE r
    SET Embedding = AI_GENERATE_EMBEDDINGS(r.CustomerComment USE MODEL RagEmbeddings)
    FROM dbo.ReturnCase AS r
    JOIN inserted AS ins ON ins.ReturnCaseId = r.ReturnCaseId;
END;
GO

-- 3. INSERT with the trigger. Run it 3 times, note the times.
--    If CREATE TRIGGER or the INSERT reports that AI_GENERATE_EMBEDDINGS is not allowed in a trigger,
--    note the message: that is a valid conclusion too.
DECLARE @t0 datetime2(3) = SYSDATETIME();
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
VALUES (11, 'HOME', 'CHANGED_MIND', N'Test: zasłony nie pasują do pokoju 02', N'test', N'test');
SELECT DATEDIFF(millisecond, @t0, SYSDATETIME()) AS InsertMs_WithTrigger;
GO

-- 4. A batch of 20 rows with the trigger (one transaction = locks held during 20 model calls)
DECLARE @t0 datetime2(3) = SYSDATETIME();
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
SELECT 11, 'HOME', 'CHANGED_MIND', CONCAT(N'Test: zasłony nie pasują do pokoju 1', value), N'test', N'test'
FROM GENERATE_SERIES(1, 20);
SELECT DATEDIFF(millisecond, @t0, SYSDATETIME()) AS InsertMs_20Rows_WithTrigger;
GO

-- 5. Model unavailable: quit Ollama (tray icon → Quit) OR stop the proxy (Stop-Process -Name caddy), then:
DECLARE @t0 datetime2(3) = SYSDATETIME();
BEGIN TRY
    INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
    VALUES (11, 'HOME', 'CHANGED_MIND', N'Test: zasłony nie pasują do pokoju 03', N'test', N'test');
    SELECT 'INSERT succeeded' AS Result, DATEDIFF(millisecond, @t0, SYSDATETIME()) AS Ms;
END TRY
BEGIN CATCH
    SELECT 'INSERT FAILED' AS Result, ERROR_NUMBER() AS ErrNo, ERROR_MESSAGE() AS ErrMsg,
           DATEDIFF(millisecond, @t0, SYSDATETIME()) AS Ms;
END CATCH;
-- Was the return saved? (in a real store: the customer clicked "send" and the return was lost?)
SELECT COUNT(*) AS RowSaved FROM dbo.ReturnCase WHERE CustomerComment = N'Test: zasłony nie pasują do pokoju 03';
GO

-- 6. For comparison, the Change Tracking approach with the model still down: without the trigger the INSERT succeeds,
--    only the refresh procedure (job) fails
DROP TRIGGER dbo.trg_ReturnCase_Embedding;
GO
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
VALUES (11, 'HOME', 'CHANGED_MIND', N'Test: zasłony nie pasują do pokoju 04', N'test', N'test');   -- succeeds
BEGIN TRY
    EXEC dbo.usp_RefreshReturnEmbeddings;   -- fails; the Change Tracking version is not saved, so the row waits for the next run
END TRY
BEGIN CATCH
    SELECT 'REFRESH FAILED (expected)' AS Result, ERROR_MESSAGE() AS ErrMsg;
END CATCH;
GO

-- 7. Start Ollama / the proxy again (.\start-demo.ps1) and remove the test rows
DELETE FROM dbo.ReturnCase WHERE Diagnosis = N'test';
EXEC dbo.usp_RefreshReturnEmbeddings;
GO
