/* 05_rag_proc.sql
   RAG in one stored procedure: embed the customer comment → TOP N similar past returns above a threshold → FOR JSON
   → local LLM (Ollama /api/chat) → suggestion for the returns department: cause, what to do with the item, what to fix.
*/
USE RagDemo;
GO

CREATE OR ALTER PROCEDURE dbo.usp_AskReturnsAssistant
    @CustomerComment nvarchar(2000),
    @Category        varchar(20)   = NULL,        -- relational filter: product category
    @Top             int           = 5,
    @MaxDistance     float         = 0.35,        -- set it from 04_search_eval.sql (section 6)
    @ChatModel       varchar(100)  = 'llama3.2',
    @Temperature     float         = 0.1,         -- low: stick to the provided context
    @AnswerLanguage  nvarchar(30)  = N'Polish',   -- the demo store is Polish; use N'English' if you prefer
    @Answer          nvarchar(max) OUTPUT,
    @Context         nvarchar(max) = NULL OUTPUT  -- for inspection: what exactly was sent to the model
AS
BEGIN
    SET NOCOUNT ON;

    /* 1. RETRIEVAL */
    DECLARE @q vector(1024) = AI_GENERATE_EMBEDDINGS(@CustomerComment USE MODEL RagEmbeddings);

    SET @Context =
    (
        SELECT TOP (@Top)
               ReturnCaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision,
               CAST(VECTOR_DISTANCE('cosine', @q, Embedding) AS decimal(6,4)) AS Distance
        FROM dbo.ReturnCase
        WHERE Embedding IS NOT NULL
          AND IsVolume = 0
          AND (@Category IS NULL OR Category = @Category)
          AND VECTOR_DISTANCE('cosine', @q, Embedding) <= @MaxDistance
        ORDER BY Distance
        FOR JSON PATH
    );

    -- Nothing similar: do not call the model at all (without context it would guess)
    IF @Context IS NULL
    BEGIN
        SET @Answer = N'No similar returns in history. New case: needs a human decision.';
        RETURN;
    END;

    /* 2. GENERATION */
    DECLARE @system nvarchar(max) =
        N'You assist the returns department of an online store. '
      + N'Answer ONLY based on the past return cases provided in JSON. '
      + N'Give: 1) the most likely cause, 2) what to do with the returned item and with the customer, '
      + N'3) what to fix to prevent it (product description, packaging, picking), 4) the ReturnCaseId values you used. '
      + N'If none of the past cases match the new comment, say so and do not guess. '
      + N'Answer in ' + @AnswerLanguage + N'. Keep it short.';

    DECLARE @user nvarchar(max) =
        CONCAT(N'New return, customer comment: ', @CustomerComment, NCHAR(10), NCHAR(10),
               N'Similar past return cases (JSON): ', @Context);

    DECLARE @payload nvarchar(max) = JSON_OBJECT(
        'model'     : @ChatModel,
        'stream'    : CAST(0 AS bit),           -- one JSON response instead of a stream (SELECT @payload must show "stream":false)
        'keep_alive': '30m',                    -- keep the model in memory (no cold start)
        'options'   : JSON_OBJECT('temperature': @Temperature, 'seed': 42),
        'messages'  : JSON_ARRAY(
                          JSON_OBJECT('role':'system', 'content':@system),
                          JSON_OBJECT('role':'user',   'content':@user)
                      )
    );

    DECLARE @response nvarchar(max), @rc int;
    EXEC @rc = sp_invoke_external_rest_endpoint
         @url      = N'https://localhost:11435/api/chat',
         @method   = 'POST',
         @payload  = @payload,
         @timeout  = 120,                       -- seconds; the first request loads the model into memory
         @response = @response OUTPUT;

    IF @rc <> 0
    BEGIN
        DECLARE @msg nvarchar(2048) = CONCAT(N'LLM call failed, HTTP ',
                     JSON_VALUE(@response, '$.response.status.http.code'), N'. ', LEFT(@response, 1500));
        THROW 50001, @msg, 1;
    END;

    -- sp_invoke_external_rest_endpoint wraps the reply: $.response = status/headers, $.result = body
    SET @Answer = JSON_VALUE(@response, '$.result.message.content');
END;
GO

/* Tests. Note the time of each call and check whether the model sticks to the context. */

-- a) Polish, different wording than in the data ("shoes pinch at the side, although the length is right")
DECLARE @a nvarchar(max), @ctx nvarchar(max), @t0 datetime2(3) = SYSDATETIME();
EXEC dbo.usp_AskReturnsAssistant
     @CustomerComment = N'Buty uwierają z boku, choć długość się zgadza',
     @Answer          = @a OUTPUT,
     @Context         = @ctx OUTPUT;
SELECT @a AS Answer, @ctx AS ContextSentToModel, DATEDIFF(millisecond, @t0, SYSDATETIME()) AS ElapsedMs;
GO

-- b) English → matches also among Polish comments; with a category filter and an English answer
DECLARE @a nvarchar(max), @ctx nvarchar(max), @t0 datetime2(3) = SYSDATETIME();
EXEC dbo.usp_AskReturnsAssistant
     @CustomerComment = N'Will not turn on, completely dead out of the box',
     @Category        = 'ELECTRONICS',
     @AnswerLanguage  = N'English',
     @Answer          = @a OUTPUT,
     @Context         = @ctx OUTPUT;
SELECT @a AS Answer, @ctx AS ContextSentToModel, DATEDIFF(millisecond, @t0, SYSDATETIME()) AS ElapsedMs;
GO

-- c) not a return ("when will I get the VAT invoice?"): the model should not be called
DECLARE @a nvarchar(max), @ctx nvarchar(max);
EXEC dbo.usp_AskReturnsAssistant
     @CustomerComment = N'Kiedy dostanę fakturę VAT za zamówienie?',
     @Answer          = @a OUTPUT,
     @Context         = @ctx OUTPUT;
SELECT @a AS Answer, @ctx AS ContextSentToModel;
GO

-- d) experiment: what does the model do WITHOUT matching context (threshold disabled, question unrelated to returns)
DECLARE @a nvarchar(max), @ctx nvarchar(max);
EXEC dbo.usp_AskReturnsAssistant
     @CustomerComment = N'Kiedy dostanę fakturę VAT za zamówienie?',
     @MaxDistance     = 2.0,                   -- cosine distance ranges 0–2, so everything passes
     @Answer          = @a OUTPUT,
     @Context         = @ctx OUTPUT;
SELECT @a AS Answer, @ctx AS ContextSentToModel;  -- did the model admit the cases do not match, or did it make something up?
GO

-- e) temperature: run the same question twice at 0.1 and twice at 0.9; does 0.9 drift away from the context?
DECLARE @a nvarchar(max);
EXEC dbo.usp_AskReturnsAssistant
     @CustomerComment = N'Koszulka po praniu zrobiła się dziecięca',   -- "after washing the T-shirt is child-sized"
     @Temperature     = 0.9,
     @Answer          = @a OUTPUT;
SELECT @a AS Answer_Temp09;
GO
