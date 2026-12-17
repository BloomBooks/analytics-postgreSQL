-- DROP FUNCTION common.process_reading_overview(common.book_id_input[], BOOLEAN, DATE, DATE, TEXT, TEXT);

CREATE OR REPLACE FUNCTION common.process_reading_overview(
    b_input common.book_id_input[], -- null & ignored if not required
    p_usebookids boolean,
    p_from date DEFAULT ((20000101)::TEXT)::date,
    p_to date DEFAULT ((30000101)::TEXT)::date,
    p_branding TEXT DEFAULT NULL::TEXT,       -- null & ignored if not required
    p_country TEXT DEFAULT NULL::TEXT         -- null & ignored if not required
) RETURNS TABLE (
    bookcount bigint,
    languagecount bigint,
    topiccount bigint,

    -- These device counts are obsolete but must remain until
    -- related changes are deployed in blorg.
    devicemobilecount bigint,
    devicepccount bigint,

    userappcount bigint,
    userbloomreadercount bigint,
    userbloompubviewercount bigint,
    userwebcount bigint,

    downloadsepubcount bigint,
    downloadsbloompubcount bigint,
    downloadspdfcount bigint,
    downloadsshellbookscount bigint,

    readsbloomreadercount bigint,
    readswebcount bigint,
    readsappscount bigint,

    countrycount bigint
) LANGUAGE plpgsql
-- The hash aggregates below hold one entry per user. With the server's default of 4MB they go to disk.
SET work_mem = '64MB'
-- The query below is planned for the arguments of each call. A plan made for any arguments would have to
-- allow for both ways of choosing the events, and so could use neither index.
SET plan_cache_mode = force_custom_plan
AS $function$
/*
 * This processing logic for common.get_reading_overview() returns general
 * stats on reading data. The calling function must aggregate & cast temp
 * table data for passing to this child function.
 *
 * The events are chosen in one of two ways: by the books in b_input (when
 * p_usebookids), or else by p_branding and p_country. Either way, each of
 * readsInScope and downloadsInScope has one WHERE clause that covers both,
 * and the planner drops the half that p_usebookids rules out.
 *
 * When the events are chosen by book, both are read from an index alone:
 * book_instance_id_and_date_local_with_overview_columns on mv_pages_read and
 * idx_mvdownload_book_id_and_time_utc_with_overview_columns on
 * mv_download_book. Those indexes keep each book's events together; in the
 * views themselves they are scattered, and reading them there takes many
 * seconds. So a column added to readsInScope or downloadsInScope must also be
 * added to the INCLUDE list of its index.
 */
DECLARE
    -- Two books in b_input can have the same book_instance_id. Each id is
    -- listed once here, so that such a book's events are counted once.
    bookInstanceIds TEXT[];
    bookIds TEXT[];
BEGIN
    IF p_usebookids THEN
        bookInstanceIds := ARRAY(
            SELECT DISTINCT b.book_instance_id FROM UNNEST(b_input) AS b WHERE b.book_instance_id IS NOT NULL
        );
        bookIds := ARRAY(
            SELECT DISTINCT b.book_id FROM UNNEST(b_input) AS b WHERE b.book_id IS NOT NULL
        );
    END IF;

    RETURN QUERY
        WITH readsInScope AS NOT MATERIALIZED (
            SELECT
                r.book_instance_id,
                -- Aug 2022 we were forced to stop collecting actual device ID by Android policy changes.
                -- Segment switched to a new "device ID" but that meant all our device stats were going
                -- to double over time. So we switched to user data instead. See BL-11380.
                r.anonymous_id,
                r.country_code,
                r.book_language_code,
                -- This represents some cruft in our model.
                -- Currently, everything comes into either the
                -- 'bloomreader' segment source or the 'bloomlibrary'
                -- one. But what that actually means is the Android sdk
                -- vs the js one (i.e. reported from bloom-player).
                -- So RAB and BloomPUB Viewer, which currently report
                -- directly using bloom-player, are mislabled with the
                -- 'bloomlibrary' source. We use the host field to distinguish.
                r."source",
                -- Null for the 'bloomreader' source, whose events count together whatever their host.
                CASE WHEN r."source" = 'bloomlibrary' THEN COALESCE(r.host, 'bloomlibrary') END AS host
            FROM common.mv_pages_read AS r
            WHERE
                r.date_local BETWEEN p_from AND p_to
                AND (
                    (p_usebookids AND r.book_instance_id = ANY (bookInstanceIds))
                    OR (
                        NOT p_usebookids
                        AND (p_branding IS NULL OR r.book_branding = p_branding)
                        AND (p_country IS NULL OR r.country = p_country)
                    )
                )
        ),
        -- Users are counted by grouping twice, here and in readsPerApp, because
        -- COUNT(DISTINCT anonymous_id) would sort every event.
        readsPerUser AS (
            SELECT r."source", r.host, r.anonymous_id, COUNT(*) AS reads
            FROM readsInScope AS r
            GROUP BY r."source", r.host, r.anonymous_id
        ),
        readsPerApp AS (
            SELECT u."source", u.host, COUNT(u.anonymous_id) AS users, CAST(SUM(u.reads) AS BIGINT) AS reads
            FROM readsPerUser AS u
            GROUP BY u."source", u.host
        ),
        -- Few rows: one for each country and language that the events have together.
        countriesAndLanguages AS (
            SELECT r.country_code, r.book_language_code
            FROM readsInScope AS r
            GROUP BY r.country_code, r.book_language_code
        ),
        booksReadInBloomReader AS (
            SELECT DISTINCT r.book_instance_id
            FROM readsInScope AS r
            WHERE r."source" = 'bloomreader'
        ),
        downloadsInScope AS NOT MATERIALIZED (
            SELECT d.book_instance_id, d.topic, d.event_type
            FROM common.mv_download_book AS d
            WHERE
                -- we would normally use date_local,
                -- but the web events don't include timezone
                d.time_utc BETWEEN p_from AND p_to
                AND (
                    (p_usebookids AND d.book_id = ANY (bookIds))
                    OR (
                        NOT p_usebookids
                        AND (p_branding IS NULL OR d.book_branding = p_branding)
                        AND (p_country IS NULL OR d.country = p_country)
                    )
                )
        ),
        -- Few rows: at most one for each book, topic and event type.
        downloadCounts AS (
            SELECT d.book_instance_id, d.topic, d.event_type, COUNT(*) AS cnt
            FROM downloadsInScope AS d
            GROUP BY d.book_instance_id, d.topic, d.event_type
        ),
        -- unique event_types are pivoted below into separate columns
        dEvent AS (
            SELECT d.event_type, CAST(SUM(d.cnt) AS BIGINT) AS cnt
            FROM downloadCounts AS d
            GROUP BY d.event_type
        )
        SELECT
            (
                SELECT COUNT(DISTINCT u.book_instance_id)
                FROM (
                        SELECT d.book_instance_id FROM downloadCounts AS d
                    UNION ALL
                        SELECT b.book_instance_id FROM booksReadInBloomReader AS b
                ) AS u
            ) AS bookCount,
            (SELECT COUNT(DISTINCT c.book_language_code) FROM countriesAndLanguages AS c) AS languageCount,
            (SELECT COUNT(DISTINCT d.topic) FROM downloadCounts AS d) AS topicCount,

            -- See comment above about these being obsolete
            COALESCE((SELECT a.users FROM readsPerApp AS a WHERE a."source" = 'bloomreader'), 0) AS deviceMobileCount,
            CAST(0 AS BIGINT) AS devicePCCount,

            COALESCE((SELECT a.users FROM readsPerApp AS a WHERE a.host = 'readerapp'), 0) AS userAppCount,
            COALESCE((SELECT a.users FROM readsPerApp AS a WHERE a."source" = 'bloomreader'), 0) AS userBloomReaderCount,
            COALESCE((SELECT a.users FROM readsPerApp AS a WHERE a.host = 'bloompubviewer'), 0) AS userBloomPUBViewerCount,
            COALESCE((SELECT a.users FROM readsPerApp AS a WHERE a.host = 'bloomlibrary'), 0) AS userWebCount,

            COALESCE((SELECT e.cnt FROM dEvent AS e WHERE e.event_type = 'epub'), 0) AS downloadsEpubCount,
            COALESCE((SELECT e.cnt FROM dEvent AS e WHERE e.event_type = 'bloompub'), 0) AS downloadsBloomPubCount,
            COALESCE((SELECT e.cnt FROM dEvent AS e WHERE e.event_type = 'pdf'), 0) AS downloadsPdfCount,
            COALESCE((SELECT e.cnt FROM dEvent AS e WHERE e.event_type = 'shell'), 0) AS downloadsShellbooksCount,
            COALESCE((SELECT a.reads FROM readsPerApp AS a WHERE a."source" = 'bloomreader'), 0) AS readsBloomReaderCount,
            COALESCE((SELECT e.cnt FROM dEvent AS e WHERE e.event_type = 'read'), 0) AS readsWebCount,
            CAST(0 AS BIGINT) AS readsAppsCount,
            (SELECT COUNT(DISTINCT c.country_code) FROM countriesAndLanguages AS c) AS countryCount;
END;
$function$;
