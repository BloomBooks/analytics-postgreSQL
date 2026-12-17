-- Materialized View: common.mv_download_book

-- DROP MATERIALIZED VIEW common.mv_download_book;

CREATE MATERIALIZED VIEW common.mv_download_book AS
    SELECT  *
    FROM    bloomlibrary_org.v_download_book;

-- Be sure to recreate these if you need to drop the view.
CREATE INDEX idx_mvdownload_book_id
    ON common.mv_download_book USING btree
    (book_id COLLATE pg_catalog."default" ASC NULLS LAST)
    TABLESPACE pg_default;

CREATE INDEX idx_mvdownload_book_instance_id
    ON common.mv_download_book USING btree
    (book_instance_id COLLATE pg_catalog."default" ASC NULLS LAST)
    TABLESPACE pg_default;

CREATE INDEX idx_mvdownload_book_id_and_time_utc
    ON common.mv_download_book USING btree
    (book_id COLLATE pg_catalog."default" ASC NULLS LAST, time_utc ASC NULLS LAST)
    TABLESPACE pg_default;

CREATE INDEX idx_mvdownload_book_id_and_time_utc_and_event_type
    ON common.mv_download_book USING btree
    (book_id COLLATE pg_catalog."default" ASC NULLS LAST, time_utc ASC NULLS LAST, event_type COLLATE pg_catalog."default" ASC NULLS LAST)
    TABLESPACE pg_default;

-- common.process_reading_overview reads a book's downloads from this index alone, where they sit together.
-- A column that its downloadsInScope uses must be in this index.
CREATE INDEX idx_mvdownload_book_id_and_time_utc_with_overview_columns
    ON common.mv_download_book USING btree
    (book_id COLLATE pg_catalog."default" ASC NULLS LAST, time_utc ASC NULLS LAST)
    INCLUDE (event_type, topic, book_instance_id)
    TABLESPACE pg_default;

-- common.get_reading_perbook_download_events reads a book's downloads from this index alone, where they sit together.
-- A column that it uses must be in this index.
CREATE INDEX idx_mvdownload_instance_id_and_time_utc_with_perbook_columns
    ON common.mv_download_book USING btree
    (book_instance_id COLLATE pg_catalog."default" ASC NULLS LAST, time_utc ASC NULLS LAST)
    INCLUDE (event_type, book_title, book_branding)
    TABLESPACE pg_default;
