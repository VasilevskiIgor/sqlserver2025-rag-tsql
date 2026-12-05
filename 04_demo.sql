/* 04_demo.sql
   Ask the store assistant (dbo.usp_AskStore from 03_rag.sql).
   With RAG every call returns two result sets: the FAQ fragments found (with distance) and the answer.
   The first call may take longer: it loads the model into memory.
*/
USE RagDemo;
GO

/* The same question without and with RAG */

-- Without RAG the model does not know this store: it answers with something plausible (often wrong)
EXEC dbo.usp_AskStore N'Ile mam dni na zwrot towaru?', @UseRag = 0;

-- With RAG: the answer comes from the FAQ table
EXEC dbo.usp_AskStore N'Ile mam dni na zwrot towaru?';

/* More questions */
EXEC dbo.usp_AskStore N'Od jakiej kwoty mam darmową dostawę?';
EXEC dbo.usp_AskStore N'Czy mogę oddać krem, który już otworzyłam?';
EXEC dbo.usp_AskStore N'How long do I have to return an item?';   -- English question, Polish data
EXEC dbo.usp_AskStore N'Czy sprzedajecie rowery?';                  -- not in the FAQ: the model is not called
