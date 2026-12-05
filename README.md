# RAG in T-SQL on SQL Server 2025

Retrieval-augmented generation in a single stored procedure: no Python, no separate vector database.
SQL Server 2025 embeds text with a local model, finds similar rows with `VECTOR_DISTANCE`, and asks a local LLM
for an answer through `sp_invoke_external_rest_endpoint`. Everything runs on your machine (Ollama), so no data leaves it.

All data is synthetic.

## The scenario

An online store's returns department. When returning an item, the customer picks a reason from a list
("Size", "Damaged", "Other") and adds a comment in their own words. The list code is coarse or simply wrong;
the useful information is in the comment, and every customer phrases it differently:

> "Długość ok, ale cisną po bokach" · "But jest bardzo wąski" · "Right length but far too narrow"

Three ways of describing the same problem (a narrow shoe fit). The returns team already decided once what to do with such an item,
but `LIKE '%...%'` will not find it: it matches letters, not meaning.

Given a new comment, the procedure returns a suggestion: the likely cause, what to do with the item
(restock / outlet / supplier claim / dispose) and with the customer, what to fix (product description, packaging, picking),
and the IDs of the past returns it was based on.

The demo store is Polish: comments are in Polish or English, and the team's notes (`Diagnosis`, `Decision`) are in Polish.
The multilingual embedding model matches across languages, which the test queries in `04_search_eval.sql` check.

## How it works

```
customer comment
  → AI_GENERATE_EMBEDDINGS            (local embedding model, bge-m3)
  → VECTOR_DISTANCE + WHERE Category  (exact search, similarity threshold)  → TOP 5 similar past returns
  → FOR JSON PATH                     (context for the model)
  → sp_invoke_external_rest_endpoint  (local LLM, Ollama /api/chat)
  → JSON_VALUE                        → answer + source ReturnCaseId values
```

```
SSMS / application
   │ EXEC dbo.usp_AskReturnsAssistant
   ▼
SQL Server 2025 (database RagDemo)
   │ AI_GENERATE_EMBEDDINGS / sp_invoke_external_rest_endpoint   (HTTPS only)
   ▼
Caddy   https://localhost:11435     ← reverse proxy with a local certificate
   ▼
Ollama  http://localhost:11434
   ├─ bge-m3     embeddings, 1024 dimensions, multilingual
   └─ llama3.2   answers (small and fast; a larger model gives better answers, especially in Polish)
```

Why the proxy: SQL Server calls external endpoints **over HTTPS only**, and Ollama serves plain HTTP.

### Design decisions

- **Embeddings are not computed in a trigger.** A trigger would make an HTTP call inside the write transaction:
  the INSERT waits for the model and holds its locks meanwhile, and if the model is down the INSERT fails.
  Instead, Change Tracking (with a column mask) marks new or changed comments, and an Agent job embeds them
  in small batches, each in its own short transaction. `06_trigger_experiment.sql` shows the difference.
- **No context, no model call.** If nothing passes the similarity threshold, the procedure answers
  "new case" without calling the LLM. Without context the model would guess.
- **The threshold is not enough on its own.** Off-topic questions can land closer to the data than the hardest real match.
  The prompt is the second line of defence: the model must say when the cases do not match.
  `04_search_eval.sql` (section 6) shows where your threshold should be.
- **`sp_invoke_external_rest_endpoint`, not `xp_cmdshell`.** No OS shell, JSON built with `JSON_OBJECT`
  (proper escaping), `"stream": false` for a single response, `nvarchar` all the way (no lost characters).

## Requirements

- Windows 10/11
- SQL Server 2025 (Developer Edition is free) installed on Windows, sysadmin rights, SQL Server Agent (for the optional job)
- SSMS (the folder is also an SSMS solution: open `SQL Server RagDemo.slnx`)
- [Ollama](https://ollama.com/download) and [Caddy](https://caddyserver.com/download)
- About 3.5 GB of disk for the two models. A GPU helps but is not required; on CPU the answers are slower.

Developed and tested on Windows 11, SQL Server 2025 Developer Edition, Ollama on a laptop GPU with 6 GB VRAM.

## Setup

### 1. Ollama and models

```powershell
ollama pull bge-m3
ollama pull llama3.2

# test without SQL Server: expected output 1024
$body = '{"model":"bge-m3","input":"Shoes are too narrow"}'
(Invoke-RestMethod -Uri http://localhost:11434/api/embed -Method Post -Body $body -ContentType 'application/json').embeddings[0].Count
```

### 2. HTTPS in front of Ollama (Caddy)

1. Install Caddy (PowerShell as administrator): `winget install CaddyServer.Caddy`
2. Trust Caddy's local certificate authority, once (PowerShell **as administrator**, in this folder):
   ```powershell
   caddy trust
   ```
   The certificate must end up in the **machine** store (`Cert:\LocalMachine\Root`), because the SQL Server service
   runs under a different account than you. If `caddy trust` added it for your user only, import it manually:
   ```powershell
   Import-Certificate -FilePath "$env:APPDATA\Caddy\pki\authorities\local\root.crt" -CertStoreLocation Cert:\LocalMachine\Root
   ```
   Then restart the SQL Server service.
3. Start the proxy (also after every reboot; no admin rights needed):
   ```powershell
   .\start-demo.ps1
   ```
   It starts Caddy with the `Caddyfile` from this folder and checks HTTPS → Caddy → Ollama end to end.

### 3. Run the scripts in SSMS, in order

| Script | What it does |
|---|---|
| `01_config.sql` | enables outbound REST calls, creates database `RagDemo` and `EXTERNAL MODEL RagEmbeddings`, tests both |
| `02_schema_seed.sql` | table `dbo.ReturnCase` + 48 returns (16 cases × 3 customer comments, Polish and English) |
| `03_embeddings_ct.sql` | Change Tracking + `dbo.usp_RefreshReturnEmbeddings` (batches) + an Agent job running every minute |
| `04_search_eval.sql` | semantic search vs `LIKE`, retrieval accuracy on 15 test queries, threshold analysis |
| `05_rag_proc.sql` | the RAG procedure `dbo.usp_AskReturnsAssistant` + test calls |
| `06_trigger_experiment.sql` | experiment: embedding in a trigger, including an INSERT with the model switched off |
| `07_scale.sql` | optional: ~19k rows, embedding and search times, table size, optional vector index (preview) |

`BaseId` in the table only says which case a row belongs to, so `04_search_eval.sql` can measure accuracy.
The RAG procedure never reads it.

## Usage

```sql
DECLARE @a nvarchar(max), @ctx nvarchar(max);
EXEC dbo.usp_AskReturnsAssistant
     @CustomerComment = N'Buty uwierają z boku, choć długość się zgadza',  -- "pinch at the side, length is right"
     @Category        = 'SHOES',              -- optional filter
     @AnswerLanguage  = N'English',           -- default: Polish
     @Answer          = @a OUTPUT,
     @Context         = @ctx OUTPUT;          -- what was sent to the model
SELECT @a AS Answer, @ctx AS ContextSentToModel;
```

Other parameters: `@Top` (default 5), `@MaxDistance` (similarity threshold, default 0.35),
`@ChatModel` (default `llama3.2`), `@Temperature` (default 0.1).

A new return is a plain `INSERT` into `dbo.ReturnCase`. Its embedding is computed by the Agent job within a minute,
or right away with `EXEC dbo.usp_RefreshReturnEmbeddings;`.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Msg 31608, `HRESULT: 0x80072efd` | nothing listens on `https://localhost:11435`: run `.\start-demo.ps1` |
| SSL / certificate chain error | Caddy's root certificate is not in `LocalMachine\Root` (step 2.2); restart SQL Server after adding it |
| "only https is supported" | the URL starts with `http://`; use `https://localhost:11435` |
| HTTP 404 from Ollama | model not pulled (`ollama list`) or a typo in its name |
| error about a preview feature | `ALTER DATABASE SCOPED CONFIGURATION SET PREVIEW_FEATURES = ON;` in `RagDemo` |
| `@Answer` is NULL | check the raw `@response`; if it is a stream of many JSON objects, `"stream": false` is missing |
| timeout on the first answer | the first request loads the model into memory; run it again or raise `@timeout` |

## Notes

- This is a demo, not a production design: no security model for the endpoint, no prompt-injection handling,
  no monitoring of the job.
- `llama3.2` (3B) is small. It is fine for showing the mechanism; for better answers, especially in Polish,
  try a larger model via `@ChatModel` if your hardware allows it.
- Exact search (`VECTOR_DISTANCE` + `ORDER BY`) is enough for this data size. A vector index (DiskANN) is in preview
  in SQL Server 2025; see `07_scale.sql`.

## License

MIT
