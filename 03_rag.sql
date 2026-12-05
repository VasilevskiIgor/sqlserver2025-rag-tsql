/* 03_rag.sql
   RAG in one stored procedure:
     1. Retrieval:  question → embedding → TOP 3 closest FAQ fragments (VECTOR_DISTANCE)
     2. Generation: question + fragments → local LLM (Ollama /api/chat) → answer with the source section
   @UseRag = 0 sends the question to the model alone, for comparison.
*/
USE RagDemo;
GO

CREATE OR ALTER PROCEDURE dbo.usp_AskStore
    @Question nvarchar(1000),
    @UseRag   bit          = 1,
    @Top         int          = 3,
    @MaxDistance float        = 0.5,      -- fragments farther than this are not relevant (cosine distance: 0 = same meaning)
    @Model       varchar(100) = 'llama3.2'
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @context nvarchar(max), @system nvarchar(max), @user nvarchar(max);

    IF @UseRag = 1
    BEGIN
        /* 1. RETRIEVAL: find the fragments closest in meaning to the question */
        DECLARE @q vector(1024) = AI_GENERATE_EMBEDDINGS(@Question USE MODEL RagEmbeddings);

        SELECT TOP (@Top) f.FaqId, f.Section, f.Content,
               CAST(VECTOR_DISTANCE('cosine', @q, e.Embedding) AS decimal(5,3)) AS Distance
        INTO #found
        FROM dbo.StoreFaqEmbedding AS e
        JOIN dbo.StoreFaq AS f ON f.FaqId = e.FaqId
        WHERE VECTOR_DISTANCE('cosine', @q, e.Embedding) <= @MaxDistance
        ORDER BY Distance;

        SELECT * FROM #found ORDER BY Distance;            -- result 1: what the database found

        -- Nothing relevant: do not ask the model at all (it would make something up)
        IF NOT EXISTS (SELECT 1 FROM #found)
        BEGIN
            SELECT @Question AS Question, 'RAG' AS Mode,
                   N'Nie znalazłem tego w regulaminie.' AS Answer;
            RETURN;
        END;

        SET @context = (SELECT Section, Content FROM #found ORDER BY Distance FOR JSON PATH);

        SET @system = N'Jesteś asystentem sklepu internetowego. Odpowiadaj WYŁĄCZNIE na podstawie fragmentów regulaminu '
                    + N'podanych w JSON. Na końcu podaj w nawiasie sekcję, z której pochodzi odpowiedź. '
                    + N'Jeśli fragmenty nie zawierają odpowiedzi, napisz: "Nie znalazłem tego w regulaminie." '
                    + N'Odpowiadaj krótko, po polsku.';
        SET @user   = CONCAT(N'Pytanie klienta: ', @Question, NCHAR(10), N'Fragmenty regulaminu: ', @context);
    END
    ELSE
    BEGIN
        /* No RAG: the model only sees the question */
        SET @system = N'Jesteś asystentem sklepu internetowego. Odpowiadaj krótko, po polsku.';
        SET @user   = @Question;
    END;

    /* 2. GENERATION: one HTTPS call to the local model */
    DECLARE @payload nvarchar(max) = JSON_OBJECT(
        'model'     : @Model,
        'stream'    : CAST(0 AS bit),                        -- one JSON response, not a stream
        'keep_alive': '30m',                                 -- keep the model in memory between questions
        'options'   : JSON_OBJECT('temperature': 0, 'seed': 42),
        'messages'  : JSON_ARRAY(
                          JSON_OBJECT('role':'system', 'content':@system),
                          JSON_OBJECT('role':'user',   'content':@user)));

    DECLARE @response nvarchar(max), @rc int;
    EXEC @rc = sp_invoke_external_rest_endpoint
         @url      = N'https://localhost:11435/api/chat',
         @method   = 'POST',
         @payload  = @payload,
         @timeout  = 120,
         @response = @response OUTPUT;

    IF @rc <> 0
    BEGIN
        DECLARE @msg nvarchar(2048) = CONCAT(N'LLM call failed: ', LEFT(@response, 1500));
        THROW 50001, @msg, 1;
    END;

    -- result 2: the answer ($.result = the body returned by Ollama)
    SELECT @Question AS Question,
           IIF(@UseRag = 1, 'RAG', 'no RAG') AS Mode,
           JSON_VALUE(@response, '$.result.message.content') AS Answer;
END;
GO

/* Demo: the same question without and with RAG */

-- Without RAG the model does not know this store: it answers with something plausible (often wrong)
EXEC dbo.usp_AskStore N'Ile mam dni na zwrot towaru?', @UseRag = 0;

-- With RAG: the answer comes from the FAQ table
EXEC dbo.usp_AskStore N'Ile mam dni na zwrot towaru?';

-- More questions
EXEC dbo.usp_AskStore N'Od jakiej kwoty mam darmową dostawę?';
EXEC dbo.usp_AskStore N'Czy mogę oddać krem, który już otworzyłam?';
EXEC dbo.usp_AskStore N'How long do I have to return an item?';   -- English question, Polish data
EXEC dbo.usp_AskStore N'Czy sprzedajecie rowery?';                  -- not in the FAQ: the model should say so
