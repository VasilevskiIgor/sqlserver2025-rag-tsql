/* 02_schema_seed.sql
   Online store returns table + synthetic data.
   16 typical return cases × 3 customer comments (2 × Polish, 1 × English) = 48 rows.

   Idea: when returning an item, the customer picks a reason from a list (ReasonCode) and adds a comment in their own words.
   The list code is coarse ("Size", "Damaged", "Other"); the real information is in the comment.
   The returns department records a diagnosis and a decision: what to do with the item and with the customer.
   The store is Polish: Diagnosis and Decision are written in Polish, customer comments are Polish or English.

   BaseId = case number; used ONLY to measure retrieval accuracy (04_search_eval.sql), the RAG procedure never reads it.
*/
USE RagDemo;
GO

-- 1. Table
DROP TABLE IF EXISTS dbo.ReturnCase;
GO
CREATE TABLE dbo.ReturnCase (
    ReturnCaseId    int IDENTITY(1,1) CONSTRAINT PK_ReturnCase PRIMARY KEY CLUSTERED,
    BaseId          int            NOT NULL,
    Category        varchar(20)    NOT NULL,   -- product category: APPAREL, SHOES, ELECTRONICS, HOME, COSMETICS
    ReasonCode      varchar(20)    NOT NULL,   -- reason picked by the customer from a list (often OTHER or not quite right)
    CustomerComment nvarchar(2000) NOT NULL,   -- free-text customer comment: THIS is what gets embedded
    Diagnosis       nvarchar(2000) NOT NULL,   -- what the returns department found
    Decision        nvarchar(2000) NOT NULL,   -- what was done with the item and the customer + prevention
    IsVolume        bit            NOT NULL CONSTRAINT DF_ReturnCase_IsVolume DEFAULT (0),
    CreatedAt       datetime2(0)   NOT NULL CONSTRAINT DF_ReturnCase_CreatedAt DEFAULT (SYSUTCDATETIME()),
    Embedding       vector(1024)   NULL
);
GO

-- 2. Return cases (diagnosis + decision)
DROP TABLE IF EXISTS #Base;
CREATE TABLE #Base (BaseId int PRIMARY KEY, Category varchar(20), Diagnosis nvarchar(2000), Decision nvarchar(2000));
INSERT #Base VALUES
(1,  'APPAREL',     N'Model jest szyty o rozmiar mniejszy, niż wynika z tabeli rozmiarów.',
                    N'Towar bez śladów użycia: przyjąć na stan jako pełnowartościowy. Klientowi zaproponować wymianę na większy rozmiar. Poprawić tabelę rozmiarów w opisie produktu.'),
(2,  'APPAREL',     N'Kolor na zdjęciu produktu różni się od rzeczywistego (zdjęcie robione w mocnym świetle studyjnym).',
                    N'Przyjąć na stan jako pełnowartościowy, zwrot pieniędzy. Zgłosić do zespołu treści wymianę zdjęć produktu.'),
(3,  'APPAREL',     N'Wada materiału: tkanina kurczy się i mechaci po pierwszym praniu zgodnie z instrukcją.',
                    N'Nie przyjmować na stan. Towar do kwarantanny, reklamacja do dostawcy. Uznać reklamację klienta. Sprawdzić inne zwroty tej partii.'),
(4,  'SHOES',       N'Długość buta zgodna z rozmiarem, ale kopyto jest wąskie; problem dotyczy szerokości stopy.',
                    N'Bez śladów noszenia: przyjąć na stan. Dopisać w opisie produktu informację o wąskim kopycie.'),
(5,  'SHOES',       N'Wada produkcyjna: podeszwa odkleja się po kilku dniach używania.',
                    N'Towar do kwarantanny, reklamacja do dostawcy. Klientowi wymiana na nową parę lub zwrot pieniędzy.'),
(6,  'ELECTRONICS', N'Uszkodzenie w transporcie: zgnieciony karton, pęknięty ekran.',
                    N'Spisać protokół szkody i złożyć reklamację u przewoźnika. Towar do serwisu lub utylizacji. Klientowi wysłać nowy egzemplarz. Sprawdzić sposób pakowania elektroniki.'),
(7,  'ELECTRONICS', N'Akcesorium niekompatybilne z urządzeniem klienta (np. ładowarka bez obsługi szybkiego ładowania danego standardu).',
                    N'Nieotwarte opakowanie: przyjąć na stan. Uzupełnić w opisie listę kompatybilnych urządzeń i standardów.'),
(8,  'ELECTRONICS', N'Urządzenie zgłoszone jako niedziałające. Na stanowisku zwrotów: rozładowany akumulator, po naładowaniu działa poprawnie.',
                    N'Przetestować na stanowisku zwrotów. Działa: przyjąć do outletu jako towar klasy B (otwarte opakowanie). Nie działa: reklamacja do dostawcy. Dodać do opakowania informację o naładowaniu przed pierwszym użyciem.'),
(9,  'HOME',        N'Błąd kompletacji: wysłano inny towar z sąsiedniej lokalizacji, o podobnym wyglądzie i nazwie.',
                    N'Wysłać klientowi właściwy towar na koszt sklepu, zwrócony towar przyjąć na stan. Sprawdzić rozmieszczenie podobnych towarów w sąsiednich lokalizacjach i wymusić skan kodu przy kompletacji.'),
(10, 'HOME',        N'Zestaw niekompletny: brak elementu (np. jednego talerza z kompletu lub woreczka ze śrubami).',
                    N'Nie odbierać całego zestawu: dosłać brakujący element. Sprawdzić, czy brak wynika z pakowania, czy z dostawy od producenta.'),
(11, 'HOME',        N'Odstąpienie od umowy bez wady: produkt nie pasuje klientowi do wnętrza lub jest za duży.',
                    N'Nieotwarte opakowanie: przyjąć na stan. Otwarte, bez śladów użycia: outlet, klasa B. Zwrot pieniędzy w ustawowym terminie.'),
(12, 'COSMETICS',   N'Reakcja alergiczna na kosmetyk; produkt otwarty, bez wady.',
                    N'Produkt higieniczny po otwarciu nie wraca do sprzedaży: utylizacja. Decyzja o zwrocie środków według regulaminu sklepu.'),
(13, 'COSMETICS',   N'Produkt wylał się w paczce: niedokręcona lub niezabezpieczona nakrętka.',
                    N'Utylizacja, zwrot pieniędzy lub wysyłka nowej sztuki. Przy pakowaniu płynów zabezpieczać nakrętkę folią i pakować w osobny woreczek.'),
(14, 'APPAREL',     N'Przesyłka dotarła po terminie, na który klient potrzebował towaru (opóźnienie przewoźnika); produkt bez wady.',
                    N'Przyjąć na stan, zwrot pieniędzy. Sprawdzić terminowość przewoźnika na tej trasie.'),
(15, 'ELECTRONICS', N'Klient przypadkowo złożył to samo zamówienie dwa razy (ponowiona płatność lub podwójne kliknięcie).',
                    N'Przyjąć na stan, zwrot pieniędzy. Zgłosić do IT: blokada duplikatów zamówień o tej samej zawartości w krótkim czasie.'),
(16, 'APPAREL',     N'Klient zamówił ten sam model w dwóch rozmiarach, żeby przymierzyć, i odesłał niepasujący.',
                    N'Przyjąć na stan jako pełnowartościowy, zwrot pieniędzy za odesłaną sztukę. Rozważyć dokładniejszą rekomendację rozmiaru w opisie produktu.');

-- 3. Customer comments (the reason code picked from the list is often not accurate)
DROP TABLE IF EXISTS #Comment;
CREATE TABLE #Comment (BaseId int, ReasonCode varchar(20), CustomerComment nvarchar(2000));
INSERT #Comment VALUES
(1,  'SIZE',             N'Bluza za ciasna, zwykle noszę M i zawsze pasuje, a ta jest jak S'),
(1,  'SIZE',             N'Rozmiarówka zaniżona, w ramionach ciągnie, nie da się podnieść rąk'),
(1,  'SIZE',             N'Runs small, I ordered my usual size and it is too tight across the chest'),
(2,  'NOT_AS_DESCRIBED', N'Na zdjęciu butelkowa zieleń, a przyszło coś w stronę khaki'),
(2,  'OTHER',            N'Kolor zupełnie inny niż na stronie, dużo ciemniejszy'),
(2,  'NOT_AS_DESCRIBED', N'The colour looks nothing like the photos, much duller in real life'),
(3,  'DAMAGED',          N'Po pierwszym praniu w 30 stopniach skurczyła się o dwa rozmiary'),
(3,  'OTHER',            N'Sweter zmechacony po jednym założeniu, wygląda jak stary'),
(3,  'DAMAGED',          N'Shrank badly after one wash even though I followed the care label'),
(4,  'SIZE',             N'Długość ok, ale cisną po bokach, mam szeroką stopę'),
(4,  'SIZE',             N'But jest bardzo wąski, nie da się w nim chodzić dłużej niż godzinę'),
(4,  'OTHER',            N'Right length but far too narrow, they pinch at the sides'),
(5,  'DAMAGED',          N'Podeszwa zaczęła odchodzić po tygodniu chodzenia'),
(5,  'OTHER',            N'Klej puścił przy czubku, but się rozkleja'),
(5,  'DAMAGED',          N'The sole came off after a few days of normal walking'),
(6,  'DAMAGED',          N'Karton był zgnieciony, a ekran tabletu pęknięty w rogu'),
(6,  'DAMAGED',          N'Przyszło rozbite, paczka wyglądała jakby ktoś po niej skakał'),
(6,  'DAMAGED',          N'Box arrived crushed and the screen has a crack'),
(7,  'NOT_AS_DESCRIBED', N'Ładowarka nie ładuje szybko mojego telefonu, ładuje jak zwykła'),
(7,  'OTHER',            N'Nie współpracuje z moim laptopem, port pasuje, ale nic się nie dzieje'),
(7,  'NOT_AS_DESCRIBED', N'Not compatible with my phone, fast charging does not work'),
(8,  'DAMAGED',          N'Słuchawki nie włączają się w ogóle, dioda nie świeci'),
(8,  'OTHER',            N'Urządzenie martwe od początku, brak jakiejkolwiek reakcji na przycisk'),
(8,  'DAMAGED',          N'Dead on arrival, will not power on at all'),
(9,  'WRONG_ITEM',       N'Zamawiałam patelnię 28 cm, a przyszedł garnek'),
(9,  'OTHER',            N'W paczce był zupełnie inny produkt niż w zamówieniu'),
(9,  'WRONG_ITEM',       N'I received a different item from the one I ordered'),
(10, 'OTHER',            N'W komplecie miało być 6 talerzy, a jest 5'),
(10, 'DAMAGED',          N'Brakuje śrub do złożenia regału, nie mam jak go skręcić'),
(10, 'OTHER',            N'The set is incomplete, one piece is missing from the box'),
(11, 'CHANGED_MIND',     N'Lampa ładna, ale nie pasuje mi do salonu'),
(11, 'CHANGED_MIND',     N'Dywan okazał się za duży do pokoju, nie przewidziałam'),
(11, 'CHANGED_MIND',     N'Changed my mind, it does not match my interior'),
(12, 'OTHER',            N'Po kremie dostałam wysypki i zaczerwienienia na twarzy'),
(12, 'OTHER',            N'Skóra mnie piecze po tym serum, uczulenie'),
(12, 'OTHER',            N'I had an allergic reaction, my skin got red and itchy'),
(13, 'DAMAGED',          N'Szampon wylał się w paczce, wszystko było mokre i lepkie'),
(13, 'DAMAGED',          N'Nakrętka była odkręcona i połowa balsamu wyciekła'),
(13, 'DAMAGED',          N'The bottle leaked during shipping, the parcel was soaked'),
(14, 'OTHER',            N'Sukienka miała być na wesele w sobotę, przyszła w poniedziałek'),
(14, 'OTHER',            N'Kurier dowiózł po terminie, już niepotrzebne'),
(14, 'OTHER',            N'Arrived too late for the event I bought it for'),
(15, 'OTHER',            N'Zamówiłem dwa razy przez przypadek, strona się zawiesiła przy płatności'),
(15, 'OTHER',            N'Przyszły dwie takie same paczki, potrzebuję tylko jednej'),
(15, 'OTHER',            N'I accidentally placed the same order twice'),
(16, 'SIZE',             N'Wzięłam M i L do przymierzenia, zostawiam M'),
(16, 'SIZE',             N'Zamówiłem dwa rozmiary, jeden pasuje, drugi odsyłam'),
(16, 'SIZE',             N'Ordered two sizes to try on, keeping the smaller one');

-- 4. Base set: 48 rows, Embedding = NULL (computed by 03_embeddings_ct.sql)
INSERT dbo.ReturnCase (BaseId, Category, ReasonCode, CustomerComment, Diagnosis, Decision)
SELECT b.BaseId, b.Category, c.ReasonCode, c.CustomerComment, b.Diagnosis, b.Decision
FROM #Comment AS c
JOIN #Base    AS b ON b.BaseId = c.BaseId;

SELECT Category, COUNT(*) AS Cnt FROM dbo.ReturnCase GROUP BY Category;   -- 48 in total

-- How useful is the list code? Many comments are OTHER or mislabeled (synthetic data, not a statistic)
SELECT ReasonCode, COUNT(*) AS Cnt FROM dbo.ReturnCase GROUP BY ReasonCode ORDER BY Cnt DESC;
GO
