# Tests for inst/etl/util-gh.R: the publish waits out a spent GitHub API
# quota instead of leaving `-latest` half uploaded (2026-10-27: itr-latest
# had 200 of 296 assets replaced when the GITHUB_TOKEN quota ran out).

load_etl_gh <- function() {
  skip_if_not_installed("jsonlite")
  installed <- system.file("etl", "util-gh.R", package = "cvmdata")
  script <- if (nzchar(installed)) {
    installed
  } else {
    normalizePath(
      test_path("..", "..", "inst", "etl", "util-gh.R"),
      winslash = "/"
    )
  }
  sys.source(script, envir = parent.frame())
}

rate_limit_json <- function(remaining, reset) {
  sprintf(
    '{"resources": {"core": {"limit": 1000, "remaining": %s, "reset": %s}}}',
    remaining,
    reset
  )
}

test_that("quota_wait_seconds waits until the reset only when spent", {
  load_etl_gh()
  now <- as.POSIXct(1800000000, origin = "1970-01-01", tz = "UTC")
  expect_identical(
    quota_wait_seconds(rate_limit_json(0, 1800000600), now = now),
    605
  )
  expect_identical(
    quota_wait_seconds(rate_limit_json(12, 1800000600), now = now),
    0
  )
  # A reset already in the past still leaves the slack, never a negative.
  expect_identical(
    quota_wait_seconds(rate_limit_json(0, 1799999000), now = now),
    5
  )
})

test_that("quota_wait_seconds never stalls on an unreadable answer", {
  load_etl_gh()
  expect_identical(quota_wait_seconds(character()), 0)
  expect_identical(quota_wait_seconds("not json"), 0)
  expect_identical(quota_wait_seconds('{"resources": {}}'), 0)
})

test_that("gh_quota_aware runs the call again after waiting the quota", {
  load_etl_gh()
  # Both helpers resolve system2/wait_for_api_quota in the environment
  # the script was sourced into, this test's frame: plain assignments
  # here are the mocks.
  tally <- new.env()
  tally$calls <- 0L
  system2 <- function(...) {
    tally$calls <- tally$calls + 1L
    if (tally$calls == 1L) 1L else 0L
  }
  tally$waits <- 0L
  wait_for_api_quota <- function(...) {
    tally$waits <- tally$waits + 1L
    TRUE
  }
  expect_identical(gh_quota_aware(c("release", "upload")), 0L)
  expect_identical(tally$calls, 2L)
  expect_identical(tally$waits, 1L)
})

test_that("gh_quota_aware returns other failures without waiting", {
  load_etl_gh()
  tally <- new.env()
  tally$calls <- 0L
  system2 <- function(...) {
    tally$calls <- tally$calls + 1L
    1L
  }
  wait_for_api_quota <- function(...) FALSE
  expect_identical(gh_quota_aware(c("release", "upload")), 1L)
  expect_identical(tally$calls, 1L)
})

test_that("gh_quota_aware gives up after its quota waits", {
  load_etl_gh()
  tally <- new.env()
  tally$calls <- 0L
  system2 <- function(...) {
    tally$calls <- tally$calls + 1L
    1L
  }
  wait_for_api_quota <- function(...) TRUE
  expect_identical(gh_quota_aware("x", quota_waits = 2L), 1L)
  expect_identical(tally$calls, 3L)
})

# 2026-12-02: the scale stage (05) and the RAD stage (04) loaded
# util-release.R but not util-gh.R, so their uploads kept the 10/20/40 s
# retries that cannot outlast the hourly quota; `--clobber` had deleted
# bpa ind 2014's history when the quota refused the upload, and the asset
# was lost from dfp-latest.
load_etl_release <- function() {
  for (script in c("util-gh.R", "util-release.R")) {
    installed <- system.file("etl", script, package = "cvmdata")
    path <- if (nzchar(installed)) {
      installed
    } else {
      normalizePath(
        test_path("..", "..", "inst", "etl", script),
        winslash = "/"
      )
    }
    sys.source(path, envir = parent.frame())
  }
}

test_that("upload_release_asset goes through gh_quota_aware", {
  skip_if_not_installed("httr2")
  load_etl_release()
  mirror_repo <- "owner/repo"
  seen <- new.env()
  gh_quota_aware <- function(args, ...) {
    seen$args <- args
    0L
  }
  expect_invisible(upload_release_asset("tag", "a.parquet"))
  expect_true(all(c("release", "upload", "tag", "--clobber") %in% seen$args))
})

test_that("delete_release_asset goes through gh_quota_aware", {
  skip_if_not_installed("httr2")
  load_etl_release()
  mirror_repo <- "owner/repo"
  seen <- new.env()
  gh_quota_aware <- function(args, ...) {
    seen$args <- args
    0L
  }
  expect_invisible(delete_release_asset("tag", "a.parquet"))
  expect_true(all(c("release", "delete-asset", "tag") %in% seen$args))
})

test_that("every ETL script that loads util-release.R loads util-gh.R", {
  dir <- system.file("etl", package = "cvmdata")
  if (!nzchar(dir) || !file.exists(file.path(dir, "util-release.R"))) {
    dir <- test_path("..", "..", "inst", "etl")
  }
  scripts <- list.files(dir, pattern = "\\.R$", full.names = TRUE)
  for (script in scripts) {
    text <- paste(readLines(script, warn = FALSE), collapse = "\n")
    if (
      grepl('"util-release.R"', text, fixed = TRUE) ||
        grepl("util-release.R\")", text, fixed = TRUE)
    ) {
      expect_true(
        grepl("util-gh.R", text, fixed = TRUE),
        info = basename(script)
      )
    }
  }
})
