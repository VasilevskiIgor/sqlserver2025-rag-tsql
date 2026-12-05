# RAG in T-SQL on SQL Server 2025

A minimal retrieval-augmented generation (RAG) demo: two tables, one stored procedure, four short scripts.
No Python, no separate vector database. The models run locally in Ollama, so no data leaves your machine.

## The idea

A language model does not know your data. Ask it about the return policy of a store it has never seen,
and it answers with something plausible:

| Question | Without RAG | With RAG |
|---|---|---|
| *Ile mam dni na zwrot towaru?* (How many days do I have to return an item?) | "14 days" (a guess, wrong) | "30 days from delivery (section: Returns)" |

With RAG, the database first finds the fragments of the store's FAQ that are closest in meaning to the question,
and the model answers **only from those fragments**, citing the section.

The store and its FAQ are fictional (Polish, with deliberately unusual values such as 30 days for returns),
so a correct answer can only come from the database.

## How it works

```
question
  → AI_GENERATE_EMBEDDINGS            question as a vector (bge-m3, 1024 dimensions)
  → VECTOR_DISTANCE, TOP 3            the closest FAQ fragments           ┐ retrieval
  → FOR JSON PATH                     fragments as context for the model  ┘
  → sp_invoke_external_rest_endpoint  question + context → local LLM      ┐ generation
  → JSON_VALUE                        the answer                          ┘
```

If no fragment is close enough (`@MaxDistance`), the procedure answers "not found in the FAQ"
without calling the model, because without context the model would make something up.

```
SQL Server 2025 ──HTTPS──► Caddy (https://localhost:11435) ──► Ollama (http://localhost:11434)
                                                                ├─ bge-m3    embeddings
                                                                └─ llama3.2  answers
```

SQL Server calls external endpoints over HTTPS only and Ollama serves plain HTTP, hence the Caddy proxy.

## Requirements

- Windows 10/11, SQL Server 2025 (Developer Edition is free) with sysadmin rights, SSMS
- [Ollama](https://ollama.com/download) and [Caddy](https://caddyserver.com/download)
- About 3.5 GB of disk for the two models; a GPU helps, CPU works too (slower answers)

## Setup

**1. Models**

```powershell
ollama pull bge-m3
ollama pull llama3.2
```

**2. HTTPS proxy** (PowerShell as administrator, once)

```powershell
winget install CaddyServer.Caddy
caddy trust
```

The certificate must be in the **machine** store, because the SQL Server service runs under its own account.
If `caddy trust` added it for your user only:

```powershell
Import-Certificate -FilePath "$env:APPDATA\Caddy\pki\authorities\local\root.crt" -CertStoreLocation Cert:\LocalMachine\Root
```

Restart the SQL Server service afterwards.

**3. Start the proxy** (after every reboot, no admin rights needed)

```powershell
.\start-demo.ps1
```

It starts Caddy with the `Caddyfile` from this folder and checks SQL Server's path to Ollama end to end.

**4. Run the scripts in SSMS, in order**

| Script | What it does |
|---|---|
| `01_setup.sql` | allows outbound REST calls, creates database `RagDemo` and the embedding model `RagEmbeddings` |
| `02_data.sql` | table `dbo.StoreFaq` with 17 FAQ fragments, their embeddings in `dbo.StoreFaqEmbedding` (one `INSERT ... SELECT`), a retrieval-only example |
| `03_rag.sql` | creates the procedure `dbo.usp_AskStore` (retrieval + generation) |
| `04_demo.sql` | example questions, with and without RAG |

## Usage

```sql
EXEC dbo.usp_AskStore N'Od jakiej kwoty mam darmową dostawę?';      -- with RAG
EXEC dbo.usp_AskStore N'Ile mam dni na zwrot towaru?', @UseRag = 0; -- the model alone, for comparison
EXEC dbo.usp_AskStore N'How long do I have to return an item?';    -- an English question finds Polish fragments
```

With RAG the procedure returns two result sets: the fragments found (with their distance) and the answer.

Parameters: `@UseRag` (default 1), `@Top` (default 3), `@MaxDistance` (default 0.5), `@Model` (default `llama3.2`).

## Troubleshooting

| Symptom | Fix |
|---|---|
| Msg 31608, `HRESULT: 0x80072efd` | nothing listens on `https://localhost:11435`: run `.\start-demo.ps1` |
| SSL / certificate error | Caddy's root certificate is not in `LocalMachine\Root` (step 2); restart SQL Server after adding it |
| HTTP 404 from Ollama | model not pulled (`ollama list`) |
| timeout on the first answer | the first request loads the model into memory; run it again |

## Notes

- This is a learning demo, not a production design.
- `llama3.2` (3B) is small: the answers are correct but its Polish grammar is not always perfect.
  A larger model can be passed in `@Model` if your hardware allows it.
- Embeddings are stored in their own table and written with `INSERT ... SELECT` rather than an `UPDATE` of the FAQ table:
  a vector adds ~4 KB to a row (here 17 fragments take 8 KB of text and 136 KB of vectors), so on a large table
  an `UPDATE` means page splits and much more log. A separate table also keeps the FAQ table narrow and lets you
  rebuild all embeddings (`TRUNCATE` + `INSERT`, e.g. for a new model) without touching the business data.
- Embeddings are computed once in `02_data.sql`. Keeping them up to date when data changes is a topic of its own.

## License

MIT
