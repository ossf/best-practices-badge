#!/bin/bash
# SPDX-License-Identifier: MIT
#
# growth-or-gaming-dump.sh: export a compact snapshot of a local
# database (typically the development database loaded from production
# via "rake pull_production") for the growth-or-gaming analysis.
# See docs/growth-or-gaming-2026.md and script/growth-or-gaming.
#
# USAGE:
#   script/growth-or-gaming-dump.sh [DATABASE]
#
# Produces gzipped CSVs in the current directory (comma-prefixed, per
# the repository's temporary-file convention):
#   ,projects.csv.gz      one row per project, all columns; free text
#                         truncated to 200 chars, newlines flattened
#   ,users.csv.gz         one row per user; no emails, digests, tokens
#   ,project_stats.csv.gz daily site aggregates
set -euo pipefail

DB="${1:-development}"
PSQL="psql -X -d ${DB}"

echo "Dumping projects from ${DB}..."
# Build the SELECT list dynamically from the catalog so new criteria
# columns are picked up automatically. Text-heavy columns (description
# and *justification) get truncated to 200 chars with newlines/tabs
# flattened to spaces, which keeps the file small while preserving
# enough text to judge plausibility. chr() avoids backslash-escaping
# headaches in nested quotes. Note: PostgreSQL labels unaliased
# left(...) columns "left" in the CSV header; the analysis script
# recovers the real names positionally from db/schema.rb.
$PSQL -qAt -c "
SELECT 'SELECT ' || string_agg(
         CASE
           WHEN column_name = 'description' OR column_name LIKE '%justification'
           THEN 'left(replace(replace(replace(coalesce('
                || quote_ident(column_name) || '::text, '''')'
                || ', chr(10), '' ''), chr(13), '' ''), chr(9), '' ''), 200)'
           ELSE quote_ident(column_name)
         END,
         ', ' ORDER BY ordinal_position)
       || ' FROM projects'
       FROM information_schema.columns
       WHERE table_schema = 'public' AND table_name = 'projects'
" > ,projects_select.sql

# The \copy meta-command must be on ONE line; strip the newline the
# SELECT file ends with so the closing paren stays on the same line.
{ printf '\\copy ('; tr -d '\n' < ,projects_select.sql; \
  printf ') TO ,projects.csv WITH (FORMAT csv, HEADER true)\n'; } > ,projects_query.sql
$PSQL -f ,projects_query.sql
rm -f ,projects_select.sql ,projects_query.sql
gzip -f ,projects.csv

echo "Dumping users from ${DB}..."
# Deliberately excludes email fields (encrypted), digests, and tokens.
$PSQL -qAc "\copy (
  SELECT id,
         provider,
         coalesce(name, ''),
         coalesce(nickname, ''),
         created_at,
         activated,
         blocked,
         coalesce(role, ''),
         last_login_at
  FROM users
) TO ',users.csv' WITH (FORMAT csv, HEADER true)"
gzip -f ,users.csv

echo "Dumping project_stats from ${DB}..."
$PSQL -qAc "\copy (
  SELECT created_at,
         active_projects,
         active_in_progress,
         projects_edited,
         users,
         users_created_since_yesterday,
         users_with_passing_projects,
         users_with_silver_projects,
         users_with_gold_projects
  FROM project_stats ORDER BY created_at
) TO ',project_stats.csv' WITH (FORMAT csv, HEADER true)"
gzip -f ,project_stats.csv

ls -lh ,projects.csv.gz ,users.csv.gz ,project_stats.csv.gz
echo "Done. Run: script/growth-or-gaming db"