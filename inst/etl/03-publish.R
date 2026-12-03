# Stage 3 — Publish parquet outputs to GitHub Releases.
#
# Uploads every parquet under
# <workspace>/out/parquet/<group>/<dataset>/ as an asset of the moving
# release "mirror-<group>-<dataset>-latest" (the `<group>` segment was
# introduced in Sessao 08 of v0.1.0.9000). Encodes the Hive-style
# partition path in the asset name via "__" separators, because GitHub
# Releases asset names are flat (no slashes allowed).
#
# Example: parquet/dfp/bpa/report_type=ind/year=2024/part-0.parquet
#       -> asset "bpa__report_type=ind__year=2024__part-0.parquet"
#       -> URL https://github.com/<repo>/releases/download/<tag>/<asset>
#
# Note: `gh release upload path#label` makes `label` only a *display*
# string on the release UI — the asset name (and download URL) always
# comes from the file basename. Since every parquet on disk is named
# "part-0.parquet" (Hive-style layout), we stage a renamed copy in a
# temp dir before uploading, so each asset lands with its encoded
# partition name and they don't collide on basename.
#
# Change detection: before republishing, the script computes the SHA-256
# of the CVM META files and of the content of every parquet (via
# util-hash.R) and compares it against the `__source_hash.json` asset of
# the previous release. If they match, the publish is skipped (exit 0,
# log line). Otherwise the new hash is written into the stage dir as
# `__source_hash.json` and uploaded alongside the parquets.
#
# History of superseded filings (since 2026-10, Part 3 of the versions
# work): for every partition whose content hash moved, the parquet of
# the previous release is downloaded and compared with the new one
# filing by filing (util-history.R). The rows of the filings the new
# file replaces or drops are appended to the history asset of that
# partition, `<table>__report_type=R__year=Y__history.parquet`, which
# accumulates across runs and is never deleted as stale. The `-latest`
# parquets are untouched, and clients ignore the history assets
# (`parse_mirror_asset_name()` rejects the name). The JSON gains a
# `history` map ({partition: content sha256}) that the next run uses to
# know which history assets exist; the `hash` field keeps its meaning.
#
# Dated snapshots (since 2026-10-25, util-snapshot.R): every run that
# publishes also writes the release
# `mirror-<group>-<dataset>-snapshot-<YYYY-MM-DD>` with ONLY the
# partitions whose content changed (every partition on the first run)
# and the complete `__source_hash.json`, whose `releases` map says, for
# each partition, which snapshot release holds its bytes; `snapshots`
# lists every date published and `files` carries the sha256 and size of
# each parquet. `-latest` still carries every partition, so installed
# clients keep working (since 2026-12-03 only the changed ones are
# uploaded to it, latest_upload_plan()); a client pinned to a date
# reads the snapshot sidecar and follows the pointers. Snapshot
# releases are never deleted. A sidecar without `releases` (written
# before this feature) forces a publish even when the hash is
# unchanged, so the first snapshot gets created.
#
# After the upload each release is forced out of draft and checked
# without credentials: on 2026-10-19 the vlmo release had been a draft
# since June, so it answered 404 to every user while the job was green.
#
# R/source-mirror-duckdb.R reconstructs the partition tree client-side
# from the encoded names and reads the parquets with DuckDB.
#
# Requires `gh` CLI on PATH and an authenticated token (built-in on
# GitHub Actions via GITHUB_TOKEN; locally via `gh auth login`).
#
# Usage:
#   Rscript inst/etl/03-publish.R --group companhias --dataset cad
#   Rscript inst/etl/03-publish.R --group companhias --dataset dfp --dry-run
#
# `--dry-run` computes the hash and the history against the live release
# and lists what would be uploaded, without touching the release (local
# smoke test after 01/02 with `--year`).

source("inst/etl/00-config.R")
source("inst/etl/util-hash.R")
source("inst/etl/util-history.R")
source("inst/etl/util-privacy.R")
source("inst/etl/util-snapshot.R")
source("inst/etl/util-gh.R")
source("inst/etl/util-release.R")

args <- commandArgs(trailingOnly = TRUE)
group <- NULL
dataset <- NULL
dry_run <- FALSE
allow_unsuppress <- FALSE
i <- 1L
while (i <= length(args)) {
  if (args[i] == "--group") {
    group <- args[i + 1L]
    i <- i + 2L
    next
  }
  if (args[i] == "--dataset") {
    dataset <- args[i + 1L]
    i <- i + 2L
    next
  }
  if (args[i] == "--dry-run") {
    dry_run <- TRUE
    i <- i + 1L
    next
  }
  if (args[i] == "--allow-unsuppress") {
    allow_unsuppress <- TRUE
    i <- i + 1L
    next
  }
  i <- i + 1L
}
if (is.null(group)) {
  stop("--group is required", call. = FALSE)
}
if (is.null(dataset)) {
  stop("--dataset is required", call. = FALSE)
}
if (!mirror_pair_valid(group, dataset)) {
  stop(
    sprintf("(%s, %s) not in mirror_datasets_v0_1", group, dataset),
    call. = FALSE
  )
}

gh_bin <- Sys.which("gh")
if (!nzchar(gh_bin)) {
  stop("`gh` CLI not found on PATH", call. = FALSE)
}

workspace <- mirror_workspace()
dataset_dir <- file.path(workspace, "out", "parquet", group, dataset)
if (!dir.exists(dataset_dir)) {
  stop(
    sprintf(
      "no parquet output for (%s, %s) (expected at %s)",
      group,
      dataset,
      dataset_dir
    ),
    call. = FALSE
  )
}

parquets <- list.files(
  dataset_dir,
  pattern = "\\.parquet$",
  recursive = TRUE,
  full.names = TRUE
)
if (!length(parquets)) {
  stop(sprintf("no parquet files under %s", dataset_dir), call. = FALSE)
}

tag <- mirror_tag_latest(group, dataset)

# Change detection ------------------------------------------------------
# Compute the current hash (META + parquet content) and compare against
# the prior release asset. Skip publish when nothing would change.

short_hash <- function(h) {
  if (is.na(h)) "<none>" else substr(h, 1L, 12L)
}

# HTTP status of the release as an anonymous user sees it (200 = public;
# 404 = missing or draft), read from the public download URL of its
# sidecar, which every release of the mirror carries (the dated snapshots
# too). Until 2026-11-18 this asked the REST API anonymously, whose quota
# is 60 requests per hour per IP and is shared with every other user of
# the runner's address: on that day ipe and recompra_acoes got 403 (quota,
# not visibility) in the same minute, republished an unchanged dataset and
# failed with "answers 403 without credentials" on releases that answered
# 200 from outside. The download URL carries no API quota and answers 404
# for a draft just like the API (measured on a throwaway draft the same
# day), so it proves the same thing without the shared quota.
release_public_status <- function(tag) {
  url <- sprintf(
    "https://github.com/%s/releases/download/%s/__source_hash.json",
    mirror_repo,
    tag
  )
  httr2::request(url) |>
    httr2::req_user_agent("cvmdata-etl") |>
    httr2::req_error(is_error = function(resp) FALSE) |>
    httr2::req_retry(max_tries = 3L) |>
    httr2::req_perform() |>
    httr2::resp_status()
}

message("[03-publish] computing source hash (META + parquet content)")
source_hash <- compute_source_hash(dataset, parquets, dataset_dir)
message(sprintf(
  "[03-publish] group=%s dataset=%s meta=%d parquets=%d sha256=%s",
  group,
  dataset,
  length(source_hash$components),
  length(source_hash$data),
  short_hash(source_hash$hash)
))

# Whether the previous release holds history written under another rule
# (`mirror_history_rule`), i.e. whether this run has assets to prune.
history_rule_pending <- function(prev) {
  length(prev$history %||% list()) > 0L &&
    !identical(prev$history_rule %||% "", mirror_history_rule)
}

download_dir <- tempfile("cvmdata-mirror-prev-")
dir.create(download_dir)
on.exit(unlink(download_dir, recursive = TRUE), add = TRUE)
prev_hash_file <- download_release_asset(
  tag,
  "__source_hash.json",
  download_dir
)
prev <- NULL
suppressed_count <- nrow(mirror_suppressed())
if (!is.null(prev_hash_file)) {
  prev <- tryCatch(
    jsonlite::read_json(prev_hash_file),
    error = function(e) NULL
  )
  unchanged <- !is.null(prev) &&
    identical(prev$hash, source_hash$hash) &&
    !is.na(source_hash$hash)
  # People who asked to leave (util-privacy.R). A list shorter than the one
  # of the previous release would put somebody back: a secret that was
  # emptied or lost must stop the run, not undo a request. Counts only.
  was_suppressed <- as.integer(prev$privacy_suppressed %||% 0L)
  if (suppressed_count < was_suppressed && !allow_unsuppress) {
    stop(
      sprintf(
        paste(
          "the suppression list has %d entr(ies) and the previous release",
          "was published with %d: check CVMDATA_MIRROR_SUPPRESSED, or pass",
          "--allow-unsuppress if an entry was removed on purpose"
        ),
        suppressed_count,
        was_suppressed
      ),
      call. = FALSE
    )
  }
  if (unchanged && suppressed_count != was_suppressed) {
    message(
      "[03-publish] content unchanged but the suppression list changed; ",
      "publishing to pass the history assets through it"
    )
  } else if (unchanged && is.null(prev$releases)) {
    message(
      "[03-publish] content unchanged but the sidecar predates the dated ",
      "snapshots; publishing to create the first one"
    )
  } else if (unchanged && history_rule_pending(prev)) {
    message(sprintf(
      paste(
        "[03-publish] content unchanged but the history rule changed",
        "(%s -> %s); publishing to prune the history assets"
      ),
      prev$history_rule %||% "none",
      mirror_history_rule
    ))
  } else if (unchanged && release_public_status(tag) == 200L) {
    message(sprintf(
      "[03-publish] content unchanged (sha256=%s..); skipping publish",
      short_hash(source_hash$hash)
    ))
    quit(status = 0L)
  } else {
    message(sprintf(
      "[03-publish] content changed (prev=%s.., cur=%s..); republishing",
      short_hash(prev$hash %||% NA_character_),
      short_hash(source_hash$hash)
    ))
  }
} else {
  message("[03-publish] no previous __source_hash.json; publishing fresh")
}

# History of superseded filings -----------------------------------------
# For every partition whose content moved, fetch the parquet of the
# previous release and keep the rows of the filings the new one replaces
# or drops. Tables that keep every filing (submissao, cad, ...) lose
# nothing on republish and are skipped. A listed asset that cannot be
# downloaded stops the run: publishing over it would lose history.

history_dir <- file.path(workspace, "out", "history", group, dataset)

# Path of the parquet the previous release holds for the partition
# `rel`, downloaded once per run; NULL when it cannot be fetched.
previous_partition <- function(rel) {
  name <- public_asset_name(rel)
  path <- file.path(download_dir, name)
  if (file.exists(path)) {
    return(path)
  }
  download_release_asset(tag, name, download_dir)
}

# The history asset `hist_rel` as the release holds it. A listed asset
# that cannot be downloaded stops the run.
previous_history <- function(hist_rel) {
  path <- download_release_asset(
    tag,
    public_asset_name(hist_rel),
    download_dir
  )
  if (is.null(path)) {
    stop(
      sprintf("history asset %s is listed but not downloadable", hist_rel),
      call. = FALSE
    )
  }
  arrow::read_parquet(path)
}

# The run that follows a change of `mirror_history_rule`: every history
# asset of the release loses the rows the current rule would not have
# filed (`mirror_prune_history()`), judged against the partition of the
# previous release, the one that replaced them. An asset left without
# rows is uploaded empty rather than deleted: the sidecar goes last, and
# a run that died between the two would leave a listed asset missing,
# which stops every later publish. Returns list(map, files): the history
# map with the hashes of the assets rewritten, and their local paths.
prune_history <- function(prev, source_hash, changed, map) {
  files <- character()
  dropped <- 0L
  for (hist_rel in names(map)) {
    rel <- file.path(dirname(hist_rel), "part-0.parquet")
    if (is.null(source_hash$data[[rel]])) {
      next
    }
    versioning <- mirror_table_versioning(dataset, mirror_partition_table(rel))
    hist_path <- download_public_asset(
      tag,
      public_asset_name(hist_rel),
      download_dir
    )
    if (is.null(hist_path)) {
      stop(
        sprintf("history of %s is listed but not downloadable", rel),
        call. = FALSE
      )
    }
    history <- arrow::read_parquet(hist_path)
    if (!any(mirror_history_mine(history))) {
      # RAD rows only (most of dfp and itr): nothing the rule decides
      next
    }
    ref_path <- if (rel %in% changed) {
      download_public_asset(tag, public_asset_name(rel), download_dir)
    } else {
      file.path(dataset_dir, rel)
    }
    if (is.null(ref_path)) {
      stop(
        sprintf("previous parquet of %s is listed but not downloadable", rel),
        call. = FALSE
      )
    }
    reference <- arrow::read_parquet(ref_path)
    keys <- mirror_filing_keys(reference, versioning$keys)
    if (is.null(keys)) {
      next
    }
    res <- mirror_prune_history(
      history,
      reference,
      keys,
      mirror_label_cols(dataset)
    )
    if (!res$n_dropped) {
      next
    }
    out <- file.path(history_dir, hist_rel)
    dir.create(dirname(out), recursive = TRUE, showWarnings = FALSE)
    arrow::write_parquet(res$history, out, compression = "snappy")
    map[[hist_rel]] <- mirror_hash_parquet(out)
    files <- c(files, out)
    dropped <- dropped + res$n_dropped
    message(sprintf(
      "  %s: %d row(s) of %d filing(s) were not superseded; %d row(s) left",
      hist_rel,
      res$n_dropped,
      res$n_filings,
      nrow(res$history)
    ))
  }
  message(sprintf(
    "[03-publish] history rule %s -> %s: %d row(s) pruned in %d of %d asset(s)",
    prev$history_rule %||% "none",
    mirror_history_rule,
    dropped,
    length(files),
    length(map)
  ))
  list(map = map, files = files)
}

# The run that follows a change of `mirror_privacy_rule` or of the list
# of people who asked to leave: every history asset of the release goes
# through the rule. Same shape as the prune:
# returns list(map, files), and `written` holds the assets the prune has
# already rewritten this run, read from disk. Rows are never dropped.
# Nothing to do when the previous release is under the current rule.
scrub_history <- function(prev, map, written) {
  files <- character()
  same_rule <- identical(prev$privacy_rule %||% "", mirror_privacy_rule)
  same_list <- as.integer(prev$privacy_suppressed %||% 0L) == suppressed_count
  if (same_rule && same_list) {
    return(list(map = map, files = files))
  }
  for (hist_rel in names(map)) {
    out <- file.path(history_dir, hist_rel)
    path <- if (out %in% written) {
      out
    } else {
      download_public_asset(tag, public_asset_name(hist_rel), download_dir)
    }
    if (is.null(path)) {
      stop(
        sprintf("history asset %s is listed but not downloadable", hist_rel),
        call. = FALSE
      )
    }
    # no memory map: `path` may be the file overwritten below
    history <- as.data.frame(arrow::read_parquet(path, mmap = FALSE))
    if (!length(mirror_privacy_counts(history))) {
      next
    }
    dir.create(dirname(out), recursive = TRUE, showWarnings = FALSE)
    arrow::write_parquet(
      mirror_apply_privacy(history),
      out,
      compression = "snappy"
    )
    map[[hist_rel]] <- mirror_hash_parquet(out)
    files <- c(files, out)
  }
  message(sprintf(
    "[03-publish] privacy rule %s: %d of %d history asset(s) rewritten",
    mirror_privacy_rule,
    length(files),
    length(map)
  ))
  list(map = map, files = files)
}

# Returns list(map = {history partition: content sha256} after this run,
# files = local history parquets written now).
build_history <- function(prev, source_hash) {
  map <- if (is.null(prev)) list() else prev$history %||% list()
  # tables that left the mirror take their history with them
  map <- mirror_drop_excluded_history(map, mirror_excluded_tables(dataset))$map
  files <- character()
  if (is.null(prev)) {
    return(list(map = map, files = files))
  }
  changed <- Filter(
    function(rel) {
      !is.null(prev$data[[rel]]) &&
        !identical(prev$data[[rel]], source_hash$data[[rel]])
    },
    names(source_hash$data)
  )
  message(sprintf(
    "[03-publish] %d partition(s) changed since the previous release",
    length(changed)
  ))
  # assets rewritten by the prune: read from disk, not from the release
  pruned <- character()
  if (history_rule_pending(prev)) {
    res <- prune_history(prev, source_hash, changed, map)
    map <- res$map
    pruned <- res$files
    files <- res$files
  }
  scrubbed <- scrub_history(prev, map, pruned)
  map <- scrubbed$map
  pruned <- union(pruned, scrubbed$files)
  files <- union(files, scrubbed$files)
  for (rel in changed) {
    versioning <- mirror_table_versioning(
      dataset,
      mirror_partition_table(rel)
    )
    if (!versioning$versioned) {
      next
    }
    old_path <- previous_partition(rel)
    if (is.null(old_path)) {
      stop(
        sprintf("previous parquet of %s is listed but not downloadable", rel),
        call. = FALSE
      )
    }
    # Masked before comparing: the change of rule is not a re-filing, and
    # no unmasked row of the previous release reaches history.
    old <- mirror_apply_privacy(arrow::read_parquet(old_path))
    new <- arrow::read_parquet(file.path(dataset_dir, rel))
    keys <- mirror_filing_keys(new, versioning$keys)
    if (is.null(keys)) {
      message("  ", rel, ": no filing keys; no history kept")
      next
    }
    diff <- mirror_superseded_rows(
      old,
      new,
      keys,
      source_hash$computed_at,
      identity_only = reader_changed,
      labels = mirror_label_cols(dataset)
    )
    if (length(diff$columns_added) || length(diff$columns_dropped)) {
      message(sprintf(
        "  %s: columns added [%s], dropped [%s]; compared on the rest",
        rel,
        toString(diff$columns_added),
        toString(diff$columns_dropped)
      ))
    }
    if (!nrow(diff$rows)) {
      next
    }
    hist_rel <- mirror_history_rel(rel)
    out <- file.path(history_dir, hist_rel)
    previous <- if (out %in% pruned) {
      arrow::read_parquet(out, mmap = FALSE)
    } else if (!is.null(map[[hist_rel]])) {
      previous_history(hist_rel)
    }
    dir.create(dirname(out), recursive = TRUE, showWarnings = FALSE)
    arrow::write_parquet(
      mirror_append_history(previous, diff$rows),
      out,
      compression = "snappy"
    )
    map[[hist_rel]] <- mirror_hash_parquet(out)
    files <- union(files, out)
    message(sprintf(
      "  %s: %d filing(s) replaced, %d removed -> %d row(s) to history",
      rel,
      diff$n_replaced,
      diff$n_removed,
      nrow(diff$rows)
    ))
  }
  list(map = map, files = files)
}

source_hash$reader <- mirror_reader_id()
source_hash$history_rule <- mirror_history_rule
source_hash$privacy_rule <- mirror_privacy_rule
# how many people asked to leave; the list itself is never published
source_hash$privacy_suppressed <- suppressed_count
reader_changed <- !is.null(prev) &&
  !identical(prev$reader %||% "", source_hash$reader)
if (reader_changed) {
  message(sprintf(
    paste0(
      "[03-publish] the CSV reader changed (%s -> %s): history counts ",
      "a filing as replaced only when its delivery changed"
    ),
    prev$reader %||% "none",
    source_hash$reader
  ))
}
history <- build_history(prev, source_hash)
source_hash$history <- history$map
# history assets of tables the mirror no longer carries: deleted from the
# release with the stale partitions, at the end
excluded_history <- mirror_drop_excluded_history(
  if (is.null(prev)) list() else prev$history %||% list(),
  mirror_excluded_tables(dataset)
)$dropped
if (length(excluded_history)) {
  message(sprintf(
    "[03-publish] %d history asset(s) of tables no longer mirrored to remove",
    length(excluded_history)
  ))
}
message(sprintf(
  "[03-publish] history: %d asset(s) in the release, %d written now",
  length(history$map),
  length(history$files)
))

# Skip manifest ---------------------------------------------------------
# Stage 02 records every (table, year, report_type) it produced no
# parquet for, with the reason: "empty" (the CVM publishes the CSV with
# the header only) or "absent" (the CSV is not in the yearly ZIP). It
# travels inside `__source_hash.json`, which clients already fetch, so
# the package can say why a partition is missing instead of guessing
# (fre/mercado_estrangeiro 2026: CSV absent from the CVM's ZIP although
# the dictionary still lists it, measured 2026-10-25). Not a separate
# asset: parse_mirror_asset_name() aborts on any asset other than the
# parquets and this sidecar, so a new asset would break every installed
# client. The hash excludes the manifest: a skip is derived from the
# data, not data.
read_skip_manifest <- function(path) {
  empty <- data.frame(
    table = character(0L),
    year = integer(0L),
    report_type = character(0L),
    reason = character(0L),
    stringsAsFactors = FALSE
  )
  if (!file.exists(path)) {
    return(empty)
  }
  manifest <- tryCatch(
    jsonlite::read_json(path, simplifyVector = TRUE),
    error = function(e) NULL
  )
  if (!is.data.frame(manifest) || !nrow(manifest)) {
    return(empty)
  }
  data.frame(
    table = as.character(manifest$table),
    year = as.integer(manifest$year),
    report_type = as.character(manifest$report_type),
    reason = as.character(manifest$reason),
    stringsAsFactors = FALSE
  )
}
source_hash$skips <- read_skip_manifest(
  file.path(workspace, "out", "skip", sprintf("%s.json", dataset))
)
message(sprintf(
  "[03-publish] skip manifest: %d tuple(s) (%d empty, %d absent)",
  nrow(source_hash$skips),
  sum(source_hash$skips$reason == "empty"),
  sum(source_hash$skips$reason == "absent")
))

# What the group rule of util-privacy.R omitted from the count tables, as
# stage 02 recorded it: one entry per (table, year) with the companies and
# people in the table, those omitted and the CNPJs omitted. The package
# warns with these numbers; absent for a dataset without such a table.
read_omitted_manifest <- function(path) {
  if (!file.exists(path)) {
    return(list())
  }
  entries <- jsonlite::read_json(path)
  lapply(entries, function(e) {
    e$cnpj <- I(as.character(unlist(e$cnpj)))
    e
  })
}
source_hash$privacy_omitted <- read_omitted_manifest(
  file.path(workspace, "out", "omitted", sprintf("%s.json", dataset))
)
message(sprintf(
  "[03-publish] privacy: %d count table partition(s) with omitted filings",
  sum(vapply(
    source_hash$privacy_omitted,
    function(e) e$companies_omitted > 0L,
    logical(1L)
  ))
))

# Dated snapshot ----------------------------------------------------------
# The partitions whose bytes change today go into the snapshot release of
# the day (the first snapshot takes every partition); the sidecar records
# where every partition lives, the dates published so far and the file
# digests. A second run on the same day lands on the same tag and
# `--clobber`s the same assets, so a retry is safe.
snapshot_date <- as.Date(format(Sys.time(), "%Y-%m-%d", tz = "UTC"))
snapshot_tag <- mirror_tag_snapshot(group, dataset, snapshot_date)
changed_rels <- snapshot_changed_partitions(prev, source_hash$data)
source_hash$snapshot <- format(snapshot_date, "%Y-%m-%d")
source_hash$snapshots <- snapshot_dates(prev, snapshot_date)
source_hash$releases <- snapshot_releases_map(
  prev,
  source_hash$data,
  changed_rels,
  snapshot_tag
)
source_hash$files <- snapshot_file_digests(parquets, dataset_dir)
# The bytes of an unchanged partition live in an earlier snapshot and
# differ from the local file (util-snapshot.R, 2026-11-07): the dated
# sidecar gets the digests of the bytes at the pointers, `-latest` keeps
# the local ones in `files` and carries the pointer map along.
source_hash$snapshot_files <- snapshot_pointer_digests(
  source_hash$files,
  prev,
  changed_rels
)
message(sprintf(
  "[03-publish] snapshot %s: %d of %d partition(s)%s; %d snapshot date(s)",
  snapshot_tag,
  length(changed_rels),
  length(parquets),
  if (length(changed_rels) == length(parquets)) " (complete baseline)" else "",
  length(source_hash$snapshots)
))

if (dry_run) {
  message(sprintf("[03-publish] dry run: would upload to %s", snapshot_tag))
  for (rel in changed_rels) {
    message("  ", asset_name_of(rel))
  }
  message("  __source_hash.json")
  message(sprintf("[03-publish] dry run: would upload to %s", tag))
  for (p in parquets) {
    message("  ", asset_name_of(substring(p, nchar(dataset_dir) + 2L)))
  }
  for (p in history$files) {
    message("  ", asset_name_of(substring(p, nchar(history_dir) + 2L)))
  }
  message(sprintf(
    "  __source_hash.json (%d skip tuple(s), %d release pointer(s))",
    nrow(source_hash$skips),
    length(source_hash$releases)
  ))
  quit(status = 0L)
}

# Publish ---------------------------------------------------------------

# Only the partitions whose content changed (or whose asset on `-latest`
# is not the one the previous sidecar described) are uploaded; the rest
# stay as they are and keep their digest in `files`
# (latest_upload_plan(), util-snapshot.R). A `-latest` that cannot be
# listed, as on a dataset's first publish, uploads everything.
read_live_digests <- function(tag) {
  attempt <- function() {
    tryCatch(release_asset_digests(tag), error = function(e) NULL)
  }
  live <- attempt()
  if (is.null(live) && wait_for_api_quota()) {
    live <- attempt()
  }
  live %||% character()
}
latest_plan <- latest_upload_plan(
  source_hash$files,
  prev,
  changed_rels,
  read_live_digests(tag)
)
source_hash$files <- latest_plan$files
message(sprintf(
  "[03-publish] -latest: uploading %d of %d partition(s); %d unchanged kept",
  length(latest_plan$upload),
  length(parquets),
  length(parquets) - length(latest_plan$upload)
))

# The notes carry the data licence: the CVM publishes these datasets
# under the ODbL v1.0 and the mirror is a derivative database, so the
# notice must travel with it (ODbL 4.2). It goes in the notes, not in
# an asset: parse_mirror_asset_name() aborts on any asset other than
# parquets and `__source_hash.json`, so a new asset would break every
# installed client. Keep this text in step with DATA-LICENSE.md.
licence_notes <- paste0(
  "**Data licence.** Contains data from the Comissao de Valores ",
  "Mobiliarios (CVM) Open Data Portal, https://dados.cvm.gov.br/, ",
  "made available under the Open Data Commons Open Database License ",
  "(ODbL) v1.0, https://opendatacommons.org/licenses/odbl/1-0/. ",
  "The parquet files in this release are a derivative database of ",
  "that portal, converted by the cvmdata ETL, and are redistributed ",
  "under the same licence. Attribution and terms: ",
  "https://github.com/SidneyBissoli/cvmdata/blob/main/DATA-LICENSE.md",
  "\n\n**Personal data.** The mirror holds data about companies, not ",
  "about people. What it leaves out, who answers for it and how a ",
  "person mentioned in a text can ask for the name to be removed: ",
  "https://github.com/SidneyBissoli/cvmdata/blob/main/PRIVACY.md ",
  "(em portugues: ",
  "https://github.com/SidneyBissoli/cvmdata/blob/main/PRIVACY.pt-BR.md)"
)
updated_at <- format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC")
# What the data is, for whoever downloads the assets without the package
# (first step of the Zenodo editions, decision of 2026-11-06): the
# release carried only parquets and the sidecar, with no description of
# the layout, the transformations or the dictionary. It goes in the
# notes for the same reason as the licence: no new asset.
content_notes <- sprintf(
  paste0(
    "**What is here.** One parquet file per table, statement basis and ",
    "reference year (`<table>__report_type=<ind|con>__year=<YYYY>__",
    "part-0.parquet`; GitHub shows `=` as `.`), written by the ETL of ",
    "the package (`inst/etl/` in the repository) from the CSV files the ",
    "CVM publishes for the dataset `%s`: column names in lower case, ",
    "dates and numbers parsed, values as the CVM delivers them (no row ",
    "dropped, no value corrected). The `__history.parquet` assets keep ",
    "the superseded versions of each partition (restated filings), ",
    "appended week after week. Column dictionary: `cvm_dictionary()` in ",
    "the package or https://sidneybissoli.github.io/cvmdata/reference/",
    "cvm_dictionary.html; code lists: `cvm_codelist()`. ",
    "`__source_hash.json` is the index of the release (content hash, ",
    "digest of every partition, snapshot dates). Quarterly editions of ",
    "the whole mirror, with a DOI, are planned on Zenodo from January ",
    "2027."
  ),
  dataset
)
latest_notes <- sprintf(
  paste0(
    "Auto-generated parquet mirror snapshot for group '%s', dataset '%s'.\n",
    "Updated: %s\n\n",
    "Rewritten in place on every run. The same content is kept for good ",
    "in the dated release `%s`; `__source_hash.json` lists, under ",
    "`snapshots`, every date that can be pinned with ",
    "`options(cvmdata.mirror_release = \"YYYY-MM-DD\")`.\n\n",
    "See https://sidneybissoli.github.io/cvmdata/articles/",
    "cache-and-mirror.html for client usage.\n\n%s\n\n%s"
  ),
  group,
  dataset,
  updated_at,
  snapshot_tag,
  content_notes,
  licence_notes
)
snapshot_notes <- sprintf(
  paste0(
    "Dated snapshot of the parquet mirror for group '%s', dataset '%s', ",
    "as of %s (published %s).\n\n",
    "Carries the %d partition(s) whose content changed since the previous ",
    "snapshot, out of %d in the mirror. `__source_hash.json` lists every ",
    "partition of this snapshot and, under `releases`, the snapshot ",
    "release that holds its bytes. Read it from R with ",
    "`options(cvmdata.mirror_release = \"%s\")`. Snapshot releases are ",
    "never deleted: later snapshots point into this one.\n\n%s\n\n%s"
  ),
  group,
  dataset,
  source_hash$snapshot,
  updated_at,
  length(changed_rels),
  length(parquets),
  source_hash$snapshot,
  content_notes,
  licence_notes
)

# system2 on Windows does not auto-quote vector args, so any string
# with spaces, parens or other shell metacharacters must be shQuote()d
# explicitly. Otherwise gh re-parses them as positional args (e.g. a
# title "Mirror: cad (latest)" becomes 3 file-pattern args).
write_notes <- function(text) {
  path <- tempfile(fileext = ".md")
  writeLines(text, path)
  path
}

# Create the release, or update its title and notes in place. Until
# 2026-10-19 `-latest` was deleted and recreated, which left the mirror
# empty for the length of the upload (up to ~15 min) and, on 19/10,
# failed for fre and itr: the delete did not happen, its error was
# discarded, and the create hit "tag_name already exists" while the June
# release stayed live. A snapshot release is created with
# `--latest=false` so the repository's "Latest release" badge does not
# move to a data snapshot.
ensure_release <- function(tag, title, notes, snapshot = FALSE) {
  # Quota-aware too: with the quota spent, `view` fails like a missing
  # release would, and the create that followed would hit "already exists".
  release_exists <- gh_quota_aware(
    c("release", "view", tag, "--repo", mirror_repo, "--json", "tagName"),
    stdout = NULL,
    stderr = NULL
  ) ==
    0L
  verb <- if (release_exists) "edit" else "create"
  message(sprintf("[03-publish] %s release %s", verb, tag))
  status <- gh_quota_aware(
    c(
      "release",
      verb,
      tag,
      "--repo",
      mirror_repo,
      "--title",
      shQuote(title),
      "--notes-file",
      shQuote(write_notes(notes)),
      if (snapshot && !release_exists) "--latest=false"
    )
  )
  if (status != 0L) {
    stop(sprintf("gh release %s %s failed", verb, tag), call. = FALSE)
  }
}

# GitHub answers an occasional HTTP 500 on one of the hundreds of uploads
# (19/10: fre failed at asset 216 of ~400). --clobber makes a retry safe
# whether or not the failed attempt already removed the old asset.
upload_assets <- function(tag, assets) {
  message(sprintf(
    "[03-publish] uploading %d asset(s) to %s",
    length(assets),
    tag
  ))
  upload_attempts <- 4L
  for (asset in assets) {
    message("  ", basename(asset))
    for (attempt in seq_len(upload_attempts)) {
      status <- gh_quota_aware(
        c(
          "release",
          "upload",
          tag,
          shQuote(asset),
          "--repo",
          mirror_repo,
          "--clobber"
        )
      )
      if (status == 0L) {
        break
      }
      if (attempt < upload_attempts) {
        wait <- 10 * 2^(attempt - 1L)
        message(sprintf("    upload failed; retry %d in %ds", attempt, wait))
        Sys.sleep(wait)
      }
    }
    if (status != 0L) {
      stop(
        sprintf("upload to %s failed for %s", tag, basename(asset)),
        call. = FALSE
      )
    }
  }
}

# A draft release answers 404 to anyone without push access, which is
# every user of source = "mirror". Publish it explicitly, then prove it
# from the outside with an anonymous request.
finalize_release <- function(tag) {
  status <- gh_quota_aware(
    c("release", "edit", tag, "--repo", mirror_repo, "--draft=false")
  )
  if (status != 0L) {
    stop(
      sprintf("gh release edit --draft=false failed for %s", tag),
      call. = FALSE
    )
  }
  public_status <- release_public_status(tag)
  if (public_status != 200L) {
    stop(
      sprintf("release %s answers %d without credentials", tag, public_status),
      call. = FALSE
    )
  }
  message(sprintf("[03-publish] release %s ready and public.", tag))
}

stage_dir <- tempfile("cvmdata-mirror-stage-")
dir.create(stage_dir)
on.exit(unlink(stage_dir, recursive = TRUE), add = TRUE)

# Drop the hash JSON alongside the parquets so it ships as a regular
# release asset. The consumer can fetch it via the same URL pattern.
# It goes LAST: the client keys its parquet cache on this hash, so a
# client reading mid-upload must still see the old hash.
hash_asset <- file.path(stage_dir, "__source_hash.json")
# `na = "null"`: the skip manifest has NA report_type / year for tables
# without variants or partitions; jsonlite would otherwise write the
# string "NA" for character columns.
jsonlite::write_json(
  source_hash,
  hash_asset,
  auto_unbox = TRUE,
  pretty = TRUE,
  na = "null"
)
# The dated snapshot's own sidecar: `files` describes the bytes a client
# pinned to this date downloads, which for an unchanged partition are
# those of an earlier snapshot, not the file uploaded to `-latest`.
snapshot_stage_dir <- file.path(stage_dir, "snapshot")
dir.create(snapshot_stage_dir, recursive = TRUE, showWarnings = FALSE)
snapshot_hash_asset <- file.path(snapshot_stage_dir, "__source_hash.json")
snapshot_source_hash <- source_hash
snapshot_source_hash$files <- source_hash$snapshot_files
snapshot_source_hash$snapshot_files <- NULL
jsonlite::write_json(
  snapshot_source_hash,
  snapshot_hash_asset,
  auto_unbox = TRUE,
  pretty = TRUE,
  na = "null"
)

stage_assets <- function(paths, root) {
  staged <- character(length(paths))
  for (k in seq_along(paths)) {
    rel <- substring(paths[k], nchar(root) + 2L)
    staged[k] <- file.path(stage_dir, asset_name_of(rel))
    file.copy(paths[k], staged[k], overwrite = TRUE)
  }
  staged
}
# History assets that did not change this run stay as they are on the
# release (they are never stale, see below), so only the ones written
# now are uploaded.
parquet_rels <- gsub(
  "\\",
  "/",
  substring(parquets, nchar(dataset_dir) + 2L),
  fixed = TRUE
)
assets <- c(
  stage_assets(parquets[parquet_rels %in% latest_plan$upload], dataset_dir),
  stage_assets(history$files, history_dir),
  hash_asset
)
# The snapshot carries the changed partitions and the complete sidecar;
# the history assets stay on `-latest` only (cumulative; `cvm_versions()`
# under a pinned date drops the rows superseded after it).
snapshot_assets <- c(
  file.path(stage_dir, asset_name_of(changed_rels)),
  snapshot_hash_asset
)

# The snapshot goes first. If its upload dies half-way, `-latest` still
# has the previous sidecar, so the next run recomputes the same changed
# set, lands on the same dated tag and `--clobber`s the same assets. If
# `-latest` dies after the snapshot is complete, the same holds: nothing
# in the snapshot depends on `-latest` having been rewritten.
ensure_release(
  snapshot_tag,
  sprintf("Mirror: %s/%s (snapshot %s)", group, dataset, source_hash$snapshot),
  snapshot_notes,
  snapshot = TRUE
)
upload_assets(snapshot_tag, snapshot_assets)
finalize_release(snapshot_tag)

ensure_release(
  tag,
  sprintf("Mirror: %s/%s (latest)", group, dataset),
  latest_notes
)
upload_assets(tag, assets)

# Remove the assets of the previous tree that the new one does not have
# (a partition that vanished upstream). Done after the upload, so the
# release is never missing a partition that still exists.
list_release_assets <- function(tag) {
  system2(
    "gh",
    c(
      "release",
      "view",
      tag,
      "--repo",
      mirror_repo,
      "--json",
      "assets",
      "--jq",
      shQuote(".assets[].name")
    ),
    stdout = TRUE
  )
}
current <- list_release_assets(tag)
if (!is.null(attr(current, "status")) && wait_for_api_quota()) {
  current <- list_release_assets(tag)
}
if (!is.null(attr(current, "status"))) {
  stop("gh release view failed while listing assets", call. = FALSE)
}
# GitHub stores "year=2024" as "year.2024" (see parse_mirror_asset_name()),
# so compare in its spelling; comparing the local names would mark every
# asset stale and delete the release just uploaded. Only the partition
# parquets this script writes can be stale: history assets are
# cumulative and most of them are not re-uploaded, and the RAD robot's
# `__rad_state.json` / `__rad_unread.csv` live here too (both deleted on
# 2026-10-27 by the old "everything but history" sweep). The sidecar is
# re-uploaded on every publish.
listed <- current
current <- current[mirror_is_partition_asset(current)]
# Against every partition of the tree, not the uploads: since 2026-12-03
# the unchanged partitions are kept on the release, not uploaded again.
stale <- setdiff(current, vapply(parquet_rels, public_asset_name, ""))
if (length(stale) == length(current) && length(current) > 0L) {
  stop(
    "every asset of the release looks stale; refusing to delete them",
    call. = FALSE
  )
}
# the one case a history asset is removed: its table left the mirror
stale <- c(
  stale,
  intersect(
    listed,
    vapply(excluded_history, public_asset_name, character(1L))
  )
)
for (name in stale) {
  message("  removing stale asset ", name)
  status <- gh_quota_aware(
    c(
      "release",
      "delete-asset",
      tag,
      shQuote(name),
      "--repo",
      mirror_repo,
      "--yes"
    )
  )
  if (status != 0L) {
    stop(sprintf("delete-asset failed for %s", name), call. = FALSE)
  }
}

finalize_release(tag)
