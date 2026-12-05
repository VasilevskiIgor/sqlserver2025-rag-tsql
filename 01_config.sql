/* 01_config.sql
   SQL Server 2025 setup: allow outbound REST calls, create the demo database and the external embedding model.
   Requires: Ollama (bge-m3, llama3.2) behind an HTTPS proxy on https://localhost:11435 (README, steps 1-2).
*/

-- 1. Allow calls to external REST endpoints (sp_invoke_external_rest_endpoint, AI_GENERATE_EMBEDDINGS)
EXEC sp_configure 'external rest endpoint enabled', 1;
RECONFIGURE WITH OVERRIDE;
GO

-- 2. Demo database
IF DB_ID(N'RagDemo') IS NULL
    CREATE DATABASE RagDemo;
GO
USE RagDemo;
GO

-- Uncomment only if a later step reports that a feature is in preview:
-- ALTER DATABASE SCOPED CONFIGURATION SET PREVIEW_FEATURES = ON;
-- GO

-- 3. Embedding model (Ollama through the HTTPS proxy)
IF EXISTS (SELECT 1 FROM sys.external_models WHERE name = N'RagEmbeddings')
    DROP EXTERNAL MODEL RagEmbeddings;
GO
CREATE EXTERNAL MODEL RagEmbeddings
WITH (
    LOCATION   = 'https://localhost:11435/api/embed',
    API_FORMAT = 'Ollama',
    MODEL_TYPE = EMBEDDINGS,
    MODEL      = 'bge-m3'                 -- 1024 dimensions, multilingual
);
GO

-- 4. Embedding test: should return a vector with 1024 dimensions
DECLARE @v vector(1024) = AI_GENERATE_EMBEDDINGS(N'Shoes are too narrow' USE MODEL RagEmbeddings);
SELECT VECTORPROPERTY(@v, 'Dimensions') AS Dimensions,   -- expected: 1024
       LEFT(CAST(@v AS nvarchar(max)), 120) AS VectorPreview;
GO

-- 5. Direct REST call test (list of models in Ollama)
DECLARE @response nvarchar(max), @rc int;
EXEC @rc = sp_invoke_external_rest_endpoint
     @url      = N'https://localhost:11435/api/tags',
     @method   = 'GET',
     @response = @response OUTPUT;
SELECT @rc AS ReturnCode,                                                     -- 0 = OK
       JSON_VALUE(@response, '$.response.status.http.code') AS HttpStatus,    -- 200
       @response AS RawResponse;
GO

/* Common errors:
   - "external rest endpoint" disabled → step 1 did not run (check: SELECT * FROM sys.configurations WHERE name LIKE 'external rest%')
   - Msg 31608, HRESULT 0x80072efd → nothing listens on https://localhost:11435: start the proxy (.\start-demo.ps1)
   - SSL / certificate error → the Caddy root certificate is not in Cert:\LocalMachine\Root; after adding it restart the SQL Server service
   - HTTP 404 → model not pulled in Ollama (ollama list) or wrong path (/api/embed)
*/
