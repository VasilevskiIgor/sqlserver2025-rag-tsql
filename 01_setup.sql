/* 01_setup.sql
   SQL Server 2025 setup: allow outbound REST calls, create the demo database and the embedding model.
   Requires: Ollama (bge-m3, llama3.2) behind an HTTPS proxy on https://localhost:11435 (README, steps 1-2).
*/

-- 1. Allow calls to external REST endpoints (used by AI_GENERATE_EMBEDDINGS and sp_invoke_external_rest_endpoint)
EXEC sp_configure 'external rest endpoint enabled', 1;
RECONFIGURE WITH OVERRIDE;
GO

-- 2. Demo database
IF DB_ID(N'RagDemo') IS NULL
    CREATE DATABASE RagDemo;
GO
USE RagDemo;
GO

-- 3. Embedding model: Ollama + bge-m3 (1024 dimensions, multilingual) through the HTTPS proxy
IF EXISTS (SELECT 1 FROM sys.external_models WHERE name = N'RagEmbeddings')
    DROP EXTERNAL MODEL RagEmbeddings;
GO
CREATE EXTERNAL MODEL RagEmbeddings
WITH (
    LOCATION   = 'https://localhost:11435/api/embed',
    API_FORMAT = 'Ollama',
    MODEL_TYPE = EMBEDDINGS,
    MODEL      = 'bge-m3'
);
GO

-- 4. Test: text → vector. Expected: 1024
DECLARE @v vector(1024) = AI_GENERATE_EMBEDDINGS(N'Ile mam dni na zwrot?' USE MODEL RagEmbeddings);
SELECT VECTORPROPERTY(@v, 'Dimensions') AS Dimensions,
       LEFT(CAST(@v AS nvarchar(max)), 100) AS VectorPreview;
GO

/* Common errors:
   - Msg 31608, HRESULT 0x80072efd → nothing listens on https://localhost:11435: run .\start-demo.ps1
   - SSL / certificate error → Caddy's root certificate is not in Cert:\LocalMachine\Root; restart SQL Server after adding it
   - HTTP 404 → model not pulled in Ollama (ollama list)
*/
