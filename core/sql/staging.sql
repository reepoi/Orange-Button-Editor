-- Scratch tables for import, dropped when its connection closes
CREATE TEMP TABLE raw_document (body TEXT NOT NULL CHECK (json_valid(body)));
CREATE TEMP TABLE raw_schema (name TEXT PRIMARY KEY, body TEXT NOT NULL, kind TEXT);
CREATE TEMP TABLE import_problem (rule TEXT NOT NULL, name TEXT NOT NULL, detail TEXT);
