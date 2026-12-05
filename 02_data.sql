/* 02_data.sql
   Knowledge base: the FAQ / terms of a fictional online store, split into short fragments.
   The values (30 days for returns, free delivery from 199 zł, ...) are made up on purpose:
   a language model cannot know them, so a correct answer proves it came from the database.
   The store is Polish, so the content is in Polish (an English summary is in the comment after each row).

   Embeddings live in a separate table and are written with INSERT ... SELECT, not with an UPDATE of the FAQ table:
   - an UPDATE would grow every existing row by ~4 KB (1024 × 4 bytes): page splits and more log on a large table,
   - an INSERT into an empty table writes sequentially (with TABLOCK it can be minimally logged),
   - the FAQ table stays narrow, and embeddings can be rebuilt (TRUNCATE + INSERT, e.g. for a new model)
     without touching the business data.
*/
USE RagDemo;
GO

DROP TABLE IF EXISTS dbo.StoreFaqEmbedding;
DROP TABLE IF EXISTS dbo.StoreFaq;
GO
CREATE TABLE dbo.StoreFaq (
    FaqId    int IDENTITY(1,1) CONSTRAINT PK_StoreFaq PRIMARY KEY,
    Section  nvarchar(50)   NOT NULL,
    Content  nvarchar(1000) NOT NULL
);
CREATE TABLE dbo.StoreFaqEmbedding (
    FaqId     int          NOT NULL CONSTRAINT PK_StoreFaqEmbedding PRIMARY KEY
                                    CONSTRAINT FK_StoreFaqEmbedding_StoreFaq REFERENCES dbo.StoreFaq (FaqId),
    Embedding vector(1024) NOT NULL          -- the meaning of the fragment as 1024 numbers
);
GO

INSERT dbo.StoreFaq (Section, Content) VALUES
(N'Zwroty',      N'Masz 30 dni na zwrot towaru bez podania przyczyny, liczone od dnia dostarczenia przesyłki.'),                    -- 30 days to return
(N'Zwroty',      N'Zwrot przez automat paczkowy jest bezpłatny. Zwrot kurierem kosztuje 12 zł i jest potrącany z kwoty zwrotu.'),           -- free via parcel locker, 12 zł by courier
(N'Zwroty',      N'Pieniądze za zwrot oddajemy w ciągu 5 dni roboczych od przyjęcia paczki w magazynie, tą samą metodą płatności.'), -- refund within 5 working days
(N'Zwroty',      N'Kosmetyków i bielizny po otwarciu opakowania nie można zwrócić, chyba że produkt jest wadliwy.'),                  -- opened cosmetics/underwear: no return
(N'Wymiana',     N'Wymiana rozmiaru jest bezpłatna jeden raz na zamówienie. Zgłoś ją w panelu klienta, kurier odbierze paczkę.'),     -- one free size exchange
(N'Reklamacje',  N'Reklamację rozpatrujemy w ciągu 7 dni. Do reklamacji dołącz zdjęcie wady i numer zamówienia.'),                    -- complaints answered within 7 days
(N'Dostawa',     N'Dostawa jest darmowa dla zamówień od 199 zł. Poniżej tej kwoty kurier kosztuje 14,99 zł, a automat paczkowy 11,99 zł.'), -- free delivery from 199 zł
(N'Dostawa',     N'Zamówienia złożone w dni robocze do godziny 13:00 wysyłamy tego samego dnia.'),                                  -- same-day dispatch before 13:00
(N'Dostawa',     N'Wysyłamy tylko do krajów Unii Europejskiej. Dostawa za granicę kosztuje 49 zł niezależnie od kwoty zamówienia.'), -- EU only, 49 zł abroad
(N'Zamówienia',  N'Zamówienie można anulować w panelu klienta w ciągu 1 godziny od złożenia. Później jest już kompletowane w magazynie.'), -- cancel within 1 hour
(N'Zamówienia',  N'Adres dostawy można zmienić do momentu spakowania zamówienia, kontaktując się z obsługą klienta.'),               -- address change until packed
(N'Płatności',   N'Przyjmujemy BLIK, karty płatnicze i przelew online. Płatność przy odbiorze kosztuje dodatkowo 9 zł.'),            -- cash on delivery +9 zł
(N'Faktury',     N'Fakturę VAT wystawiamy automatycznie, jeśli podasz NIP przy zamówieniu. Później można o nią poprosić mailowo do 3 miesięcy.'), -- VAT invoice
(N'Lojalność',   N'W programie lojalnościowym dostajesz 1 punkt za każde wydane 1 zł. 100 punktów to rabat 10 zł.'),                -- 1 point per 1 zł, 100 points = 10 zł
(N'Karty',       N'Karta podarunkowa jest ważna 12 miesięcy od zakupu i można ją wykorzystać w kilku zamówieniach.'),               -- gift card valid 12 months
(N'Kontakt',     N'Obsługa klienta odpowiada od poniedziałku do piątku w godzinach 8:00–18:00, na czacie i pod adresem pomoc@example.com.'), -- support hours
(N'Ceny',        N'Jeśli w ciągu 7 dni od zakupu obniżymy cenę produktu, oddamy różnicę w punktach lojalnościowych.');               -- price drop within 7 days
GO

-- Embeddings: one INSERT ... SELECT, the model is called for every row
INSERT dbo.StoreFaqEmbedding WITH (TABLOCK) (FaqId, Embedding)
SELECT FaqId, AI_GENERATE_EMBEDDINGS(CONCAT(Section, N': ', Content) USE MODEL RagEmbeddings)
FROM dbo.StoreFaq;
GO

SELECT f.FaqId, f.Section, f.Content, LEFT(CAST(e.Embedding AS nvarchar(max)), 60) AS EmbeddingPreview
FROM dbo.StoreFaq AS f
JOIN dbo.StoreFaqEmbedding AS e ON e.FaqId = f.FaqId;
GO

-- Retrieval alone (the "R" in RAG): which fragments are closest in meaning to the question?
-- Note: the question shares no keywords with the answer ("oddać" vs "zwrot", "ile czasu" vs "30 dni").
DECLARE @q vector(1024) = AI_GENERATE_EMBEDDINGS(N'Ile czasu mam, żeby oddać buty?' USE MODEL RagEmbeddings);

SELECT TOP (3) f.FaqId, f.Section, f.Content,
       VECTOR_DISTANCE('cosine', @q, e.Embedding) AS Distance   -- 0 = same meaning, the lower the closer
FROM dbo.StoreFaqEmbedding AS e
JOIN dbo.StoreFaq AS f ON f.FaqId = e.FaqId
ORDER BY Distance;
GO
