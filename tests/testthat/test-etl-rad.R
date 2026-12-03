# Tests for inst/etl/util-rad.R and the pure helpers of
# inst/etl/04-rad-fetch.R: reading a DFP/ITR document of the CVM RAD into
# the package's tables (Part 3b of the versions work, 2026-10).
#
# Pinned here, against five real documents trimmed to a few accounts
# (data-raw/build-rad-test-fixtures.R): both XML layouts, DFP and ITR,
# individual and consolidated; the three number spellings; accounts
# without a description are dropped; only ÚLTIMO and PENÚLTIMO survive;
# the first-quarter duplicate periods collapse into the accumulated
# column; the DMPL labels are positional; the queue, the state and the
# merge into the history asset.

load_etl_rad <- function() {
  for (pkg in c("xml2", "digest", "arrow", "jsonlite", "dplyr")) {
    skip_if_not_installed(pkg)
  }
  env <- parent.frame()
  withr::local_options(cvmdata.etl_testing = TRUE, .local_envir = env)
  scripts <- c(
    "00-config.R",
    "util-hash.R",
    "util-history.R",
    "util-gh.R",
    "util-release.R",
    "util-privacy.R",
    "util-rad.R",
    "04-rad-fetch.R"
  )
  for (script in scripts) {
    installed <- system.file("etl", script, package = "cvmdata")
    path <- if (nzchar(installed)) {
      installed
    } else {
      normalizePath(
        test_path("..", "..", "inst", "etl", script),
        winslash = "/"
      )
    }
    sys.source(path, envir = env)
  }
}

rad_fx <- function(name) {
  test_path("fixtures", paste0(name, ".zip"))
}

filing_row <- function(cnpj, dt_refer, versao, denom, cd_cvm, id_doc) {
  data.frame(
    cnpj_cia = cnpj,
    dt_refer = as.Date(dt_refer),
    versao = versao,
    denom_cia = denom,
    cd_cvm = cd_cvm,
    id_doc = id_doc,
    dt_receb = as.Date(dt_refer) + 60,
    superseded_at = "2025-04-01",
    superseded_by_versao = "2",
    stringsAsFactors = FALSE
  )
}

ultimo <- "ÚLTIMO"
penultimo <- "PENÚLTIMO"

test_that("the three number spellings parse; anything else is NA", {
  load_etl_rad()
  x <- c(
    "14.410",
    "-4.996",
    "1.234.567",
    "31159,0000000000",
    "0,00635",
    "-0,00528",
    "1.234,5",
    "29547.0000000000",
    "",
    "0",
    "12.5",
    "abc"
  )
  expect_equal(
    rad_parse_number(x),
    c(
      14410,
      -4996,
      1234567,
      31159,
      0.00635,
      -0.00528,
      1234.5,
      29547,
      0,
      0,
      NA,
      NA
    )
  )
  # the dot after a lone zero, and scientific notation whose mantissa
  # lost its point (the CVM converter reads `55E-2` as 5.5E-2)
  expect_equal(
    rad_parse_number(c(
      "-0.05",
      "0.5",
      "1.4999999999999999E-2",
      "55E-2",
      "53999999999999999E-2",
      "-50000000000000001E-3",
      "5E-2",
      "1.5E+3",
      "E-2",
      "1,5E-2"
    )),
    c(-0.05, 0.5, 0.015, 0.055, 0.054, -0.005, 0.05, 1500, NA, NA)
  )
  # a per-share value in digits only lost its point too; other accounts
  # are integers in thousands
  x <- c("-002", "123", "24", "0", "7", "1.461.169")
  expect_equal(
    rad_parse_number(x, per_share = TRUE),
    c(-0.02, 1.23, 2.4, 0, 7, 1461169)
  )
  expect_identical(rad_parse_number(x), c(-2, 123, 24, 0, 7, 1461169))
  expect_identical(rad_scale_factor("2"), 1e3)
  expect_identical(rad_scale_factor("1"), 1)
  expect_true(is.na(rad_scale_factor("7")))
})

test_that("ordem_exerc follows the end date of the period", {
  load_etl_rad()
  refer <- as.Date("2024-09-30")
  fim <- as.Date(c(
    "2024-09-30",
    "2023-12-31",
    "2023-09-30",
    "2022-12-31",
    "2024-12-31"
  ))
  expect_identical(
    rad_ordem(fim, refer),
    c(ultimo, penultimo, penultimo, NA, NA)
  )
  expect_identical(rad_format_cnpj("43335774000186"), "43.335.774/0001-86")
  expect_identical(rad_format_cd_cvm("26824"), "026824")
})

test_that("new layout DFP: package columns, two exercises, index identity", {
  load_etl_rad()
  f <- filing_row(
    "43.335.774/0001-86",
    "2024-12-31",
    "1",
    "TRAVESSIA SECURITIZADORA DE CRÉDITOS MERCANTIS VI S.A.",
    "026824",
    "151243"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2024_151243"), f)
  expect_identical(r$problems, character())
  expect_identical(r$meta$layout, "new")
  expect_identical(r$meta$dataset, "dfp")
  expect_identical(r$meta$escala, "2")
  expect_identical(r$meta$versao_doc, "1")
  expect_match(r$meta$xml_hash, "^[0-9a-f]{64}$")
  expect_setequal(
    names(r$tables),
    c(
      "bpa/ind",
      "bpp/ind",
      "dre/ind",
      "dra/ind",
      "dfc_mi/ind",
      "dmpl/ind",
      "dva/ind"
    )
  )
  bpa <- r$tables[["bpa/ind"]]
  expect_named(bpa, rad_table_columns("bpa"))
  expect_named(r$tables[["dre/ind"]], rad_table_columns("dre"))
  expect_named(r$tables[["dmpl/ind"]], rad_table_columns("dmpl"))
  expect_s3_class(bpa$dt_refer, "Date")
  expect_s3_class(bpa$dt_fim_exerc, "Date")
  expect_type(bpa$vl_conta, "double")
  expect_type(bpa$versao, "character")
  expect_identical(unique(bpa$cnpj_cia), "43.335.774/0001-86")
  expect_identical(unique(bpa$denom_cia), f$denom_cia)
  expect_identical(unique(bpa$cd_cvm), "026824")
  expect_identical(unique(bpa$moeda), "REAL")
  expect_identical(
    unique(bpa$grupo_dfp),
    "DF Individual - Balanço Patrimonial Ativo"
  )
  expect_setequal(unique(bpa$ordem_exerc), c(ultimo, penultimo))
  total <- bpa[bpa$cd_conta == "1", ]
  expect_identical(total$vl_conta[total$ordem_exerc == ultimo], 14410000)
  expect_identical(total$vl_conta[total$ordem_exerc == penultimo], 21340000)
  expect_identical(
    total$dt_fim_exerc[total$ordem_exerc == ultimo],
    as.Date("2024-12-31")
  )
  expect_identical(unique(total$st_conta_fixa), "S")
  # accounts without a description are not in the CSV
  expect_false(any(bpa$ds_conta == ""))
  expect_false("1.01.01.01" %in% bpa$cd_conta)
  dre <- r$tables[["dre/ind"]]
  expect_identical(
    unique(dre$dt_ini_exerc[dre$ordem_exerc == ultimo]),
    as.Date("2024-01-01")
  )
  # per-share accounts keep their fixed parents with value 0
  expect_true("3.99" %in% dre$cd_conta)
  expect_identical(
    unique(dre$st_conta_fixa[grepl("^3\\.99", dre$cd_conta)]),
    "N"
  )
  expect_identical(unique(dre$vl_conta[dre$cd_conta == "3.99"]), 0)
  dmpl <- r$tables[["dmpl/ind"]]
  expect_identical(
    unique(dmpl$coluna_df),
    rad_dmpl_labels[1:6]
  )
  saldo <- dmpl[dmpl$cd_conta == "5.01" & dmpl$ordem_exerc == ultimo, ]
  expect_identical(saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[1]], 1000)
  expect_identical(
    unique(r$tables[["dfc_mi/ind"]]$grupo_dfp),
    "DF Individual - Demonstração do Fluxo de Caixa (Método Indireto)"
  )
})

test_that("new layout ITR: four DRE periods, per-share decimals, empty con", {
  load_etl_rad()
  f <- filing_row(
    "02.796.775/0001-40",
    "2024-09-30",
    "1",
    "GAMA PARTICIPACOES S.A.",
    "017965",
    "143043"
  )
  r <- rad_read_zip(rad_fx("rad_itr_2024_143043"), f)
  expect_identical(r$problems, character())
  expect_identical(r$meta$dataset, "itr")
  expect_false(any(grepl("/con$", names(r$tables))))
  bpa <- r$tables[["bpa/ind"]]
  expect_identical(
    sort(unique(bpa$dt_fim_exerc)),
    as.Date(c("2023-12-31", "2024-09-30"))
  )
  expect_identical(
    bpa$vl_conta[bpa$cd_conta == "1" & bpa$ordem_exerc == ultimo],
    997000
  )
  dre <- r$tables[["dre/ind"]]
  periods <- unique(dre[, c("ordem_exerc", "dt_ini_exerc", "dt_fim_exerc")])
  expect_identical(nrow(periods), 4L)
  expect_identical(
    periods$dt_ini_exerc[
      periods$ordem_exerc == penultimo &
        periods$dt_fim_exerc == as.Date("2023-09-30")
    ],
    as.Date(c("2023-07-01", "2023-01-01"))
  )
  on <- dre[dre$cd_conta == "3.99.01.01", ]
  expect_equal(
    on$vl_conta[
      on$ordem_exerc == ultimo & on$dt_ini_exerc == as.Date("2024-07-01")
    ],
    6.35
  )
  expect_equal(
    on$vl_conta[
      on$ordem_exerc == ultimo & on$dt_ini_exerc == as.Date("2024-01-01")
    ],
    -26.76
  )
  expect_equal(
    on$vl_conta[
      on$ordem_exerc == penultimo & on$dt_ini_exerc == as.Date("2023-07-01")
    ],
    21.47
  )
  dfc <- r$tables[["dfc_mi/ind"]]
  expect_identical(
    sort(unique(dfc$dt_ini_exerc)),
    as.Date(c("2023-01-01", "2024-01-01"))
  )
  expect_identical(
    sort(unique(dfc$dt_fim_exerc)),
    as.Date(c("2023-09-30", "2024-09-30"))
  )
  dmpl <- r$tables[["dmpl/ind"]]
  expect_identical(
    sort(unique(dmpl$dt_fim_exerc)),
    as.Date(c("2023-09-30", "2024-09-30"))
  )
})

test_that("old layout DFP: dot-decimal numbers, direct cash flow", {
  load_etl_rad()
  f <- filing_row(
    "00.866.577/0001-80",
    "2011-12-31",
    "1",
    "SAUIPE SA",
    "015261",
    "15513"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2011_15513"), f)
  expect_identical(r$problems, character())
  expect_identical(r$meta$layout, "old")
  expect_identical(r$meta$dataset, "dfp")
  expect_true("dfc_md/ind" %in% names(r$tables))
  expect_false("dfc_mi/ind" %in% names(r$tables))
  bpa <- r$tables[["bpa/ind"]]
  expect_named(bpa, rad_table_columns("bpa"))
  expect_setequal(unique(bpa$ordem_exerc), c(ultimo, penultimo))
  expect_identical(
    bpa$vl_conta[bpa$cd_conta == "1" & bpa$ordem_exerc == ultimo],
    29547000
  )
  expect_identical(
    bpa$vl_conta[bpa$cd_conta == "1" & bpa$ordem_exerc == penultimo],
    24693000
  )
  expect_false(as.Date("2009-12-31") %in% bpa$dt_fim_exerc)
  dmpl <- r$tables[["dmpl/ind"]]
  expect_identical(unique(dmpl$coluna_df), rad_dmpl_labels[1:6])
  saldo <- dmpl[dmpl$cd_conta == "5.01" & dmpl$ordem_exerc == penultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[1]],
    47142000
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[4]],
    -56944000
  )
  expect_identical(unique(saldo$dt_ini_exerc), as.Date("2010-01-01"))
})

test_that("old layout ITR, first quarter: duplicate periods collapse", {
  load_etl_rad()
  f <- filing_row(
    "02.162.616/0001-94",
    "2012-03-31",
    "1",
    "UPTICK PARTICIPACOES SA",
    "016624",
    "17509"
  )
  r <- rad_read_zip(rad_fx("rad_itr_2012_17509"), f)
  expect_identical(r$problems, character())
  expect_identical(r$meta$dataset, "itr")
  dre <- r$tables[["dre/ind"]]
  periods <- unique(dre[, c("ordem_exerc", "dt_ini_exerc", "dt_fim_exerc")])
  expect_identical(nrow(periods), 2L)
  expect_identical(
    as.integer(table(dre$cd_conta)),
    rep(2L, length(unique(dre$cd_conta)))
  )
  expect_identical(
    sort(unique(dre$dt_fim_exerc)),
    as.Date(c("2011-03-31", "2012-03-31"))
  )
  bpa <- r$tables[["bpa/ind"]]
  expect_identical(
    bpa$vl_conta[bpa$cd_conta == "1" & bpa$ordem_exerc == ultimo],
    76902000
  )
  expect_identical(
    bpa$vl_conta[bpa$cd_conta == "1" & bpa$ordem_exerc == penultimo],
    72916000
  )
  expect_identical(
    bpa$dt_fim_exerc[bpa$cd_conta == "1" & bpa$ordem_exerc == penultimo],
    as.Date("2011-12-31")
  )
  expect_true("dfc_mi/ind" %in% names(r$tables))
  dmpl <- r$tables[["dmpl/ind"]]
  saldo <- dmpl[dmpl$cd_conta == "5.01" & dmpl$ordem_exerc == ultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[6]],
    70365000
  )
})

test_that("old layout with consolidated: DMPL labels are positional", {
  load_etl_rad()
  f <- filing_row(
    "92.702.067/0001-96",
    "2011-12-31",
    "1",
    "BCO ESTADO DO RIO GRANDE DO SUL S.A.",
    "001210",
    "14281"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2011_14281"), f)
  expect_identical(r$problems, character())
  expect_true(all(
    c("bpa/ind", "bpa/con", "dre/con", "dmpl/con") %in% names(r$tables)
  ))
  expect_identical(
    unique(r$tables[["bpa/con"]]$grupo_dfp),
    "DF Consolidado - Balanço Patrimonial Ativo"
  )
  ind <- r$tables[["dmpl/ind"]]
  expect_identical(unique(ind$coluna_df), rad_dmpl_labels[1:7])
  saldo <- ind[ind$cd_conta == "5.01" & ind$ordem_exerc == penultimo, ]
  # the seventh column of the individual DMPL is labelled as the CSV does
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[7]],
    3408462000
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[4]],
    808138000
  )
  con <- r$tables[["dmpl/con"]]
  expect_identical(unique(con$coluna_df), rad_dmpl_labels)
  saldo <- con[con$cd_conta == "5.01" & con$ordem_exerc == penultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[8]],
    3533276000
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[3]],
    808138000
  )
})

test_that("old layout of a bank: nine consolidated DMPL columns", {
  load_etl_rad()
  # Banrisul DFP 2021 v1 (id 111777), set aside on 2026-10-23 as
  # "dmpl/con: 9 DMPL columns": the old layout stopped at the eight
  # labels, but a bank's consolidated DMPL carries the three-way equity
  # split in columns 7-9, already in the converter's order (controlling,
  # non-controlling, consolidated), the ninth without label. Measured
  # against the DFP 2021 CSV (the v2): the 2020 opening balances of the
  # consolidated DMPL agree in all nine columns, the individual in all
  # seven. This v1 has no consolidated DMPL for 2021 at all (periods 2
  # and 3 only), which is the document's doing, not the reader's.
  f <- filing_row(
    "92.702.067/0001-96",
    "2021-12-31",
    "1",
    "BCO ESTADO DO RIO GRANDE DO SUL S.A.",
    "001210",
    "111777"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2021_111777"), f)
  expect_identical(r$problems, character())
  expect_false(r$index_mismatch)
  ind <- r$tables[["dmpl/ind"]]
  expect_identical(unique(ind$coluna_df), rad_dmpl_labels[1:7])
  saldo <- ind[ind$cd_conta == "5.01" & ind$ordem_exerc == penultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[7]],
    7792367000
  )
  con <- r$tables[["dmpl/con"]]
  expect_identical(unique(con$coluna_df), c(rad_dmpl_labels, NA))
  expect_identical(unique(con$ordem_exerc), penultimo)
  saldo <- con[con$cd_conta == "5.01", ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df %in% rad_dmpl_labels[1:3]],
    c(5200000000, 4511000, 2773279000)
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df %in% rad_dmpl_labels[7:8]],
    c(7804535000, 1995000)
  )
  expect_identical(saldo$vl_conta[is.na(saldo$coluna_df)], 7806530000)
  # the unlabelled ninth column is the sum of the two before it
  expect_identical(
    sum(saldo$vl_conta[saldo$coluna_df %in% rad_dmpl_labels[7:8]]),
    saldo$vl_conta[is.na(saldo$coluna_df)]
  )
})

test_that("a text node above libxml2's 10 MB limit is read whole", {
  load_etl_rad()
  # the embedded PDF of a RAD document is one base64 text node; five
  # DFP 2025 documents of 2026-10-20 (e.g. REVEE, id 155949) carry one
  # above 10 MB, which libxml2 2.9 refuses as "Extra content at the end
  # of the document" and libxml2 2.12 truncates with a warning
  path <- withr::local_tempfile(fileext = ".xml")
  blob <- strrep("QUJD", 2750000L) # 11 MB of base64
  writeLines(
    c(
      "<?xml version=\"1.0\" encoding=\"utf-8\"?>",
      "<XmlDemonstracoesFinanceiras><DadosDFP><AnexosDocumento>",
      paste0("<ImagemObjetoArquivoPdf>", blob, "</ImagemObjetoArquivoPdf>"),
      "</AnexosDocumento><DataReferencia>31/12/2025</DataReferencia>",
      "</DadosDFP></XmlDemonstracoesFinanceiras>"
    ),
    path
  )
  doc <- expect_no_condition(rad_read_xml(path))
  expect_identical(
    nchar(xml_text1(doc, "./DadosDFP/AnexosDocumento/ImagemObjetoArquivoPdf")),
    11000000L
  )
  expect_identical(xml_text1(doc, "./DadosDFP/DataReferencia"), "31/12/2025")
})

test_that("references to forbidden control characters are dropped", {
  load_etl_rad()
  # Rio Paranapanema, ITR 2015-09-30 v1 (id 51434): "DEB &#x1F;- ..."
  # made libxml2 refuse the whole file (2026-11-02)
  path <- withr::local_tempfile(fileext = ".xml")
  writeLines(
    c(
      "<?xml version=\"1.0\" encoding=\"utf-8\"?>",
      "<Conta>",
      "<A>DEB &#x1F;- Pequenas Centrais Hidrelétricas Ltda</A>",
      "<B>x&#31;y&#0;z&#x0b;w&#X1a;v</B>",
      "<C>tab&#9;lf&#x0A;cr&#13;sp&#x20;e&#xE9;</C>",
      "</Conta>"
    ),
    path,
    useBytes = TRUE
  )
  doc <- expect_no_condition(rad_read_xml(path))
  expect_identical(
    xml_text1(doc, "./A"),
    "DEB - Pequenas Centrais Hidrelétricas Ltda"
  )
  expect_identical(xml_text1(doc, "./B"), "xyzwv")
  expect_identical(xml_text1(doc, "./C"), "tab\tlf\ncr\rsp eé")
})

test_that("other XML errors still abort", {
  load_etl_rad()
  path <- withr::local_tempfile(fileext = ".xml")
  writeLines("<Conta><A>x</B></Conta>", path)
  expect_error(rad_read_xml(path), "mismatch|Opening and ending tag")
})

test_that("new layout of a bank: DMPL columns follow the converter's order", {
  load_etl_rad()
  f <- filing_row(
    "28.127.603/0001-78",
    "2025-12-31",
    "1",
    "BANESTES S.A. - BCO EST ESPIRITO SANTO",
    "001155",
    "154846"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2025_154846"), f)
  expect_identical(r$problems, character())
  # individual: seven elements, `AjustesAvaliacaoPatrimonial` fourth, so
  # the CSV writes the adjustments under "Lucros ou Prejuízos Acumulados"
  # and the equity total under "Participação dos Não Controladores"
  ind <- r$tables[["dmpl/ind"]]
  expect_identical(unique(ind$coluna_df), rad_dmpl_labels[1:7])
  saldo <- ind[ind$cd_conta == "5.01" & ind$ordem_exerc == ultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[1]],
    1600000000
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[4]],
    -31429000
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[7]],
    2357214000
  )
  # consolidated: nine elements; the controlling shareholders' equity is
  # column 7, the non-controlling interest column 8 and the consolidated
  # total the unlabelled ninth, although the XML writes the total before
  # the non-controlling interest
  con <- r$tables[["dmpl/con"]]
  expect_identical(unique(con$coluna_df), c(rad_dmpl_labels, NA))
  saldo <- con[con$cd_conta == "5.01" & con$ordem_exerc == ultimo, ]
  expect_identical(
    saldo$vl_conta[which(saldo$coluna_df == rad_dmpl_labels[7])],
    2313548000
  )
  expect_identical(
    saldo$vl_conta[which(saldo$coluna_df == rad_dmpl_labels[8])],
    0
  )
  expect_identical(saldo$vl_conta[is.na(saldo$coluna_df)], 2313548000)
})

test_that("new layout, other bank template: DMPL columns follow the document", {
  load_etl_rad()
  f <- filing_row(
    "30.306.294/0001-45",
    "2025-12-31",
    "1",
    "BCO BTG PACTUAL S.A.",
    "022616",
    "154641"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2025_154641"), f)
  expect_identical(r$problems, character())
  # individual: seven elements in the document's order, `ReservasReavaliacao`
  # third and `AjustesAvaliacaoPatrimonial` AFTER `LucroPrejuizoAcumulado`,
  # the reverse of Banestes; the CSV follows the document, so the retained
  # earnings column carries the profit reserves and the equity column the
  # adjustments (measured against the DFP 2025 CSV, zero differences)
  ind <- r$tables[["dmpl/ind"]]
  expect_identical(unique(ind$coluna_df), rad_dmpl_labels[1:7])
  saldo <- ind[ind$cd_conta == "5.01" & ind$ordem_exerc == ultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[1]],
    15760364000
  )
  expect_identical(saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[3]], 0)
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[4]],
    40185539000
  )
  expect_identical(saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[5]], 0)
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[6]],
    1502059000
  )
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[7]],
    57466518000
  )
  # consolidated: the positional variant (`DadosContas`), eight fields
  con <- r$tables[["dmpl/con"]]
  expect_identical(unique(con$coluna_df), rad_dmpl_labels)
  saldo <- con[con$cd_conta == "5.01" & con$ordem_exerc == penultimo, ]
  expect_identical(
    saldo$vl_conta[saldo$coluna_df == rad_dmpl_labels[8]],
    56388167000
  )
})

test_that("an unmeasured DMPL element sets the document aside", {
  load_etl_rad()
  f <- filing_row(
    "30.306.294/0001-45",
    "2025-12-31",
    "1",
    "BCO BTG PACTUAL S.A.",
    "022616",
    "154641"
  )
  tmp <- withr::local_tempdir()
  utils::unzip(rad_fx("rad_dfp_2025_154641"), exdir = tmp)
  xml <- list.files(tmp, pattern = "DFP.*[.]xml$", full.names = TRUE)
  txt <- readLines(xml, encoding = "UTF-8", warn = FALSE)
  txt <- gsub("ReservasReavaliacao", "ReservasInventadas", txt, fixed = TRUE)
  writeLines(txt, xml, useBytes = TRUE)
  zip <- file.path(tmp, "154641.zip")
  withr::with_dir(tmp, utils::zip(zip, basename(xml), flags = "-q"))
  r <- rad_read_zip(zip, f)
  expect_match(r$problems, "dmpl/ind: unknown DMPL columns ReservasInventadas")
  expect_false("dmpl/ind" %in% names(r$tables))
})

test_that("a document that does not match its index row is set aside", {
  load_etl_rad()
  f <- filing_row(
    "00.000.000/0001-91",
    "2024-12-31",
    "1",
    "OUTRA",
    "000001",
    "151243"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2024_151243"), f)
  expect_length(r$problems, 1L)
  expect_match(r$problems, "cnpj in the document")
  # without an index row the identity comes from the document
  r <- rad_read_zip(rad_fx("rad_dfp_2024_151243"))
  expect_identical(r$problems, character())
  expect_identical(r$meta$cnpj_cia, "43.335.774/0001-86")
  expect_identical(r$meta$cd_cvm, "026824")
})

test_that("rad_compare tells identical tables from changed ones", {
  load_etl_rad()
  f <- filing_row(
    "00.866.577/0001-80",
    "2011-12-31",
    "1",
    "SAUIPE SA",
    "015261",
    "15513"
  )
  bpa <- rad_read_zip(rad_fx("rad_dfp_2011_15513"), f)$tables[["bpa/ind"]]
  expect_true(rad_compare(bpa, bpa)$ok)
  changed <- bpa
  changed$vl_conta[1] <- changed$vl_conta[1] + 1000
  cmp <- rad_compare(bpa, changed)
  expect_false(cmp$ok)
  expect_identical(nrow(cmp$value_diff), 1L)
  cmp <- rad_compare(bpa, bpa[-1, ])
  expect_identical(nrow(cmp$only_rad), 1L)
})

test_that("the index years are the submissao partitions the release has", {
  load_etl_rad()
  source_hash <- list(
    data = list(
      "submissao/year=2013/part-0.parquet" = "a",
      "bpa/report_type=con/year=2026/part-0.parquet" = "b",
      "submissao/year=2011/part-0.parquet" = "c",
      "submissao/year=2012/part-0.parquet" = "d"
    )
  )
  expect_identical(rad_index_years(source_hash), c(2011L, 2012L, 2013L))
  expect_identical(rad_index_years(list()), integer())
})

test_that("a year of the index that does not read stops the run", {
  load_etl_rad()
  # 2026-11-05: two years of the ITR index failed and were dropped in
  # silence; the queue ran without them
  row <- function(y) {
    data.frame(
      cnpj_cia = "A",
      dt_refer = as.Date(sprintf("%d-03-31", y)),
      versao = "1",
      id_doc = as.character(y),
      dt_receb = as.Date(sprintf("%d-05-15", y)),
      extra = "dropped"
    )
  }
  index <- rad_read_index("itr", 2011:2012, fetch = row)
  expect_identical(index$id_doc, c("2011", "2012"))
  expect_false("extra" %in% names(index))

  flaky <- function(y) {
    if (y == 2012L) stop("HTTP 502") else row(y)
  }
  expect_error(
    rad_read_index("itr", 2011:2013, fetch = flaky),
    "submissao index of itr for year\\(s\\): 2012 \\(HTTP 502\\)"
  )
  expect_error(rad_read_index("itr", integer(), fetch = row), "no submissao")
})

# 2026-11-12, run 43242114740: GitHub answered HTTP 500 to one partition
# of the index on each of the client's 4 attempts and the run died before
# reaching the RAD. A year the mirror did not serve is asked again, and
# when it still fails the error is labelled as the source being
# unreachable, not as a defect of the robot.
test_that("a year the mirror does not serve is retried, then labelled", {
  load_etl_rad()
  row <- function(y) {
    data.frame(
      cnpj_cia = "A",
      dt_refer = as.Date(sprintf("%d-03-31", y)),
      versao = "1",
      id_doc = as.character(y),
      dt_receb = as.Date(sprintf("%d-05-15", y))
    )
  }
  http <- function(msg) {
    stop(structure(
      class = c("cvmdata_error_http", "cvmdata_error", "error", "condition"),
      list(message = msg, call = NULL)
    ))
  }
  calls <- 0L
  recovers <- function(y) {
    if (y == 2024L) {
      calls <<- calls + 1L
      if (calls < 2L) http("HTTP 500")
    }
    row(y)
  }
  expect_message(
    {
      index <- rad_read_index("itr", 2023:2024, fetch = recovers, pause = 0)
    },
    "did not serve the index of 2024"
  )
  expect_identical(index$id_doc, c("2023", "2024"))
  expect_identical(calls, 2L)

  down <- function(y) if (y == 2024L) http("HTTP 500") else row(y)
  err <- tryCatch(
    suppressMessages(rad_read_index("itr", 2023:2024, fetch = down, pause = 0)),
    error = function(e) e
  )
  expect_s3_class(err, "rad_mirror_unreachable")
  expect_match(conditionMessage(err), "year\\(s\\): 2024 \\(HTTP 500\\)")

  # a failure that is not HTTP stays a plain error, and is not retried
  mixed <- function(y) if (y == 2024L) http("HTTP 500") else stop("bad parquet")
  err <- tryCatch(
    suppressMessages(
      rad_read_index("itr", 2023:2024, fetch = mixed, pause = 0)
    ),
    error = function(e) e
  )
  expect_false(inherits(err, "rad_mirror_unreachable"))

  expect_identical(
    rad_unreachable_annotation("itr: 100% down\nline 2"),
    "::error title=Fonte inalcan\u00e7\u00e1vel::itr: 100%25 down%0Aline 2"
  )
})

test_that("the queue holds the superseded deliveries, newest year first", {
  load_etl_rad()
  index <- data.frame(
    cnpj_cia = c("A", "A", "A", "B", "C", "C"),
    dt_refer = as.Date(c(
      "2024-12-31",
      "2024-12-31",
      "2024-12-31",
      "2024-12-31",
      "2023-12-31",
      "2023-12-31"
    )),
    versao = c("1", "2", "1", "1", "1", "2"),
    denom_cia = c("A", "A", "A", "B", "C", "C"),
    cd_cvm = "000001",
    id_doc = c("10", "11", "12", "20", "30", "31"),
    dt_receb = as.Date(c(
      "2025-03-01",
      "2025-03-10",
      "2025-08-01",
      "2025-03-01",
      "2024-03-01",
      "2024-03-05"
    )),
    stringsAsFactors = FALSE
  )
  state <- rad_empty_state("dfp")
  q <- rad_queue(index, state)
  expect_identical(q$id_doc, c("11", "10", "30"))
  expect_identical(q$superseded_at, c("2025-08-01", "2025-03-10", "2024-03-05"))
  expect_identical(q$superseded_by_versao, c("1", "2", "2"))
  state$done[["11"]] <- list(hash = "x")
  state$unread[["10"]] <- list(
    reason = "r",
    attempts = 3L,
    reader = rad_reader_id
  )
  expect_identical(rad_queue(index, state)$id_doc, "30")
  # the attempts of an earlier reader do not spend the document
  state$unread[["10"]]$reader <- "0ld"
  expect_identical(rad_queue(index, state)$id_doc, c("10", "30"))
  state$unread[["10"]]$reader <- NULL
  expect_identical(rad_queue(index, state)$id_doc, c("10", "30"))
  expect_identical(
    rad_queue(index, rad_empty_state("dfp"), year = 2023)$id_doc,
    "30"
  )
  # `reread` takes only the listed documents, done or spent alike, with
  # the supersession of the index; a current delivery never enters
  state$unread[["10"]]$reader <- rad_reader_id
  q <- rad_queue(index, state, reread = c("11", "10"))
  expect_identical(q$id_doc, c("11", "10"))
  expect_identical(q$superseded_at, c("2025-08-01", "2025-03-10"))
  expect_identical(nrow(rad_queue(index, state, reread = "999")), 0L)
})

test_that("history rows carry the RAD columns and merge once per version", {
  load_etl_rad()
  f <- filing_row(
    "00.866.577/0001-80",
    "2011-12-31",
    "1",
    "SAUIPE SA",
    "015261",
    "15513"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2011_15513"), f)
  rows <- rad_history_rows(r$tables, f, r$meta)
  bpa <- rows[["bpa/ind"]]
  expect_identical(unique(bpa$superseded_at), "2025-04-01")
  expect_identical(unique(bpa$superseded_by_versao), "2")
  expect_identical(unique(bpa$history_source), "rad")
  expect_identical(unique(bpa$id_doc), "15513")
  expect_true(all(is.na(bpa$motivo_reapresentacao)))
  expect_identical(
    rad_history_rel("bpa/ind", as.Date("2011-12-31")),
    "bpa/report_type=ind/year=2011/history.parquet"
  )
  # first append
  m <- rad_merge_history(NULL, bpa)
  expect_identical(m$n_added, nrow(bpa))
  # the same document again adds nothing
  m2 <- rad_merge_history(m$history, bpa)
  expect_identical(m2$n_added, 0L)
  expect_identical(nrow(m2$history), nrow(bpa))
  # a mirror-path history without history_source is labelled, and a
  # version it already holds is not written twice
  prev <- bpa[, setdiff(
    names(bpa),
    c("history_source", "id_doc", "motivo_reapresentacao")
  )]
  m3 <- rad_merge_history(prev, bpa)
  expect_identical(unique(m3$history$history_source), "mirror")
  expect_identical(m3$n_skipped, nrow(bpa))
  other <- bpa
  other$versao <- "3"
  other$id_doc <- "99"
  m4 <- rad_merge_history(prev, other)
  expect_identical(m4$n_added, nrow(bpa))
  expect_setequal(unique(m4$history$history_source), c("mirror", "rad"))
  # a document read again REPLACES its own RAD rows: the old ones go, the
  # new ones come in, the other documents' and the mirror's stay
  good <- bpa
  good$versao <- "2"
  wrong <- good
  wrong$vl_conta <- wrong$vl_conta * 1000
  h <- rad_merge_history(m4$history, wrong)$history
  expect_identical(nrow(h), 3L * nrow(bpa))
  r <- rad_merge_history(h, good, replace = "15513")
  expect_identical(nrow(r$history), nrow(h))
  expect_identical(r$n_added, nrow(bpa))
  mine <- r$history[r$history$id_doc %in% "15513", ]
  expect_identical(sort(mine$vl_conta), sort(good$vl_conta))
  expect_identical(sum(r$history$id_doc %in% "99"), nrow(bpa))
  expect_identical(sum(r$history$history_source == "mirror"), nrow(bpa))
  # without `replace` the same document is still skipped
  expect_identical(rad_merge_history(h, good)$n_added, 0L)
  # a history without id_doc loses nothing
  expect_identical(
    nrow(rad_merge_history(prev, other, replace = "99")$history),
    2L * nrow(bpa)
  )
})

test_that("the state round-trips and the unread list is legible", {
  load_etl_rad()
  state <- rad_empty_state("dfp")
  state <- rad_mark_unread(state, "77", "HTTP 500")
  state <- rad_mark_unread(state, "77", "HTTP 500")
  expect_identical(state$unread[["77"]]$attempts, 2L)
  expect_identical(state$unread[["77"]]$reader, rad_reader_id)
  expect_match(rad_reader_id, "^[0-9a-f]{12}$")
  # a document refused by an earlier reader starts its attempts over
  state$unread[["77"]]$reader <- "0ld"
  state <- rad_mark_unread(state, "77", "HTTP 500")
  expect_identical(state$unread[["77"]]$attempts, 1L)
  state <- rad_mark_unread(state, "77", "HTTP 500")
  expect_identical(state$unread[["77"]]$attempts, 2L)
  state$done[["15513"]] <- list(hash = "abc", rows = 10L)
  path <- withr::local_tempfile(fileext = ".json")
  rad_write_state(state, path)
  back <- rad_read_state(path, "dfp")
  expect_identical(back$unread[["77"]]$attempts, 2L)
  expect_identical(back$done[["15513"]]$hash, "abc")
  index <- data.frame(
    cnpj_cia = "X",
    dt_refer = as.Date("2024-12-31"),
    versao = "1",
    denom_cia = "X SA",
    cd_cvm = "1",
    id_doc = "77",
    dt_receb = as.Date("2025-01-01"),
    stringsAsFactors = FALSE
  )
  tab <- rad_unread_table(back, index)
  expect_identical(tab$id_doc, "77")
  expect_identical(tab$denom_cia, "X SA")
  expect_identical(tab$reason, "HTTP 500")
  expect_identical(nrow(rad_unread_table(rad_empty_state("dfp"), index)), 0L)
})

test_that("the command line of stage 04 parses", {
  load_etl_rad()
  opts <- rad_parse_args(c(
    "--dataset",
    "itr",
    "--limit",
    "5",
    "--year",
    "2024",
    "--dry-run"
  ))
  expect_identical(opts$dataset, "itr")
  expect_identical(opts$limit, 5L)
  expect_identical(opts$year, 2024L)
  expect_true(opts$dry_run)
  expect_identical(opts$group, "companhias")
  expect_identical(rad_parse_args(character())$limit, 300L)
  expect_null(rad_parse_args(character())$reread)
  expect_identical(
    rad_parse_args(c("--dataset", "dfp", "--reread", "113302, 145564"))$reread,
    c("113302", "145564")
  )
})

test_that("plain integers parse and free text follows the CVM converter", {
  load_etl_rad()
  expect_identical(
    rad_parse_number(c("1461169", "-73961", "   ")),
    c(1461169, -73961, 0)
  )
  expect_identical(
    rad_csv_text(c(
      "Outros créditos ",
      " Variação",
      "Ativo setorial \n",
      "Almoxarifado\n\n",
      "Depósitos\r\n",
      "x\ty"
    )),
    c(
      "Outros créditos",
      "Variação",
      "Ativo setorial ",
      "Almoxarifado",
      "Depósitos",
      "xy"
    )
  )
})

test_that("free text follows the Latin-1 CSV: dashes, tabs, 100 chars", {
  load_etl_rad()
  expect_identical(
    rad_csv_text(c(
      "Hedge – fluxo",
      "Provisões ambientais \t",
      "19\tProvisões",
      strrep("a", 120)
    )),
    c(
      "Hedge - fluxo",
      "Provisões ambientais ",
      "19Provisões",
      strrep("a", 100)
    )
  )
})

test_that("a checkpoint replaces the record of its own run, not another", {
  load_etl_rad()
  state <- rad_empty_state("dfp")
  state <- rad_record_run(state, list(at = "2026-11-01T02:00:00Z", read = 50L))
  state <- rad_record_run(state, list(at = "2026-11-01T02:00:00Z", read = 100L))
  expect_length(state$runs, 1L)
  expect_identical(state$runs[[1L]]$read, 100L)
  state <- rad_record_run(state, list(at = "2026-11-02T02:00:00Z", read = 10L))
  expect_length(state$runs, 2L)
  expect_identical(state$runs[[1L]]$at, "2026-11-02T02:00:00Z")
  expect_length(rad_record_run(state, list(at = "x"), keep = 2L)$runs, 2L)
})

test_that("a run that finds the whole queue empty records itself", {
  load_etl_rad()
  expect_true(rad_idle_round(0L, 0L, TRUE))
  # narrowed by --year or --reread: its empty queue is not the robot's
  expect_false(rad_idle_round(0L, 0L, FALSE))
  expect_false(rad_idle_round(0L, 0L, NULL))
  # a queue the run did not touch (--limit 0) is not an empty one
  expect_false(rad_idle_round(12L, 0L, TRUE))
  expect_false(rad_idle_round(0L, 1L, TRUE))

  tally <- new.env()
  tally$uploaded <- character()
  upload_release_asset <- function(tag, path, attempts = 4L) {
    tally$uploaded <- c(tally$uploaded, basename(path))
    invisible(TRUE)
  }
  index <- data.frame(
    cnpj_cia = "X",
    dt_refer = as.Date("2024-12-31"),
    versao = "1",
    denom_cia = "X SA",
    cd_cvm = "1",
    id_doc = "77",
    dt_receb = as.Date("2025-01-01"),
    stringsAsFactors = FALSE
  )
  # DFP on 2026-11-06: the queue emptied two days before
  state <- rad_empty_state("dfp")
  state$done[["15513"]] <- list(hash = "abc", rows = 10L)
  state <- rad_record_run(
    state,
    list(at = "2026-11-04T08:27:57Z", queue = 12L, read = 12L)
  )
  out_dir <- withr::local_tempdir()
  ctx <- list(
    tag = "mirror-companhias-dfp-latest",
    work = out_dir,
    prev_dir = out_dir,
    hist_dir = out_dir,
    out_dir = out_dir,
    index = index,
    limit = 300L,
    minutes = 260,
    t_start = as.POSIXct("2026-11-06 08:50:06", tz = "UTC"),
    dry_run = FALSE,
    reread = NULL,
    whole_queue = TRUE
  )
  source_hash <- list(hash = "h", history = list())
  said <- capture_messages(
    {
      res <- rad_run_checkpoints(index[0L, ], state, source_hash, ctx)
    }
  )
  expect_match(said, "the queue is empty: recording the idle run", all = FALSE)
  expect_identical(res$tally$checkpoints, 0L)
  expect_true(is.na(res$stopped))
  # the state and the unread list go up; no history asset, no hash map
  expect_identical(tally$uploaded, c("__rad_state.json", "__rad_unread.csv"))
  back <- rad_read_state(file.path(out_dir, "__rad_state.json"), "dfp")
  expect_length(back$runs, 2L)
  expect_identical(back$runs[[1L]]$at, "2026-11-06T08:50:06Z")
  expect_identical(back$runs[[1L]]$queue, 0L)
  expect_identical(back$runs[[1L]]$attempted, 0L)
  expect_null(back$runs[[1L]]$stopped)
  expect_identical(back$runs[[2L]]$at, "2026-11-04T08:27:57Z")
  expect_identical(back$done[["15513"]]$hash, "abc")

  # a narrowed run with nothing to do leaves the release alone
  tally$uploaded <- character()
  other_dir <- withr::local_tempdir()
  ctx$out_dir <- other_dir
  ctx$whole_queue <- FALSE
  expect_no_message(
    rad_run_checkpoints(index[0L, ], state, source_hash, ctx)
  )
  expect_identical(tally$uploaded, character())
  expect_false(file.exists(file.path(other_dir, "__rad_state.json")))
})

# A refusal by the WAF is retried after a pause (decision of 2026-10-22:
# one refusal in a good run of 74 turned the job red, and the document
# downloaded whole hours later). The download is replaced below: the
# scripts are sourced into this environment, so a `rad_download` defined
# here is the one `rad_fetch_one()` finds.
waf_download <- function(answers, fixture) {
  tally <- new.env()
  tally$calls <- 0L
  download <- function(id_doc, dest, timeout = 180) {
    tally$calls <- tally$calls + 1L
    answer <- answers[[min(tally$calls, length(answers))]]
    if (identical(answer, "zip")) {
      file.copy(rad_fx(fixture), dest, overwrite = TRUE)
      return(list(
        ok = TRUE,
        status = 200L,
        bytes = file.size(dest),
        seconds = 1,
        error = NA_character_
      ))
    }
    if (identical(answer, "html")) {
      return(list(
        ok = FALSE,
        status = 200L,
        bytes = 1024,
        seconds = 1,
        error = "body is not a ZIP (WAF page?)"
      ))
    }
    if (identical(answer, "403")) {
      return(list(
        ok = FALSE,
        status = 403L,
        bytes = NA_real_,
        seconds = 1,
        error = "HTTP 403"
      ))
    }
    if (identical(answer, "svc")) {
      # the body the RAD answered on 2026-11-12, as `rad_download()` notes it
      return(list(
        ok = FALSE,
        status = 200L,
        bytes = 310,
        seconds = 1,
        error = paste0(
          "the RAD answered an error instead of the ZIP: ",
          "The HTTP service located at http://127.0.0.1:8182/Download/",
          "DownloadDocumento.svc is unavailable. This could be because t..."
        )
      ))
    }
    list(
      ok = FALSE,
      status = 500L,
      bytes = NA_real_,
      seconds = 1,
      error = "HTTP 500"
    )
  }
  list(download = download, calls = function() tally$calls)
}

test_that("one refusal by the WAF is retried and the document is read", {
  load_etl_rad()
  fake <- waf_download(c("html", "zip"), "rad_dfp_2024_151243")
  rad_download <- fake$download
  f <- filing_row(
    "43.335.774/0001-86",
    "2024-12-31",
    "1",
    "TRAVESSIA SECURITIZADORA DE CRÉDITOS MERCANTIS VI S.A.",
    "026824",
    "151243"
  )
  work <- withr::local_tempdir()
  expect_message(
    {
      got <- rad_fetch_one(f, work, pause = 0)
    },
    "refused by the RAD .*pausing 0s before try 2 of 3"
  )
  expect_true(got$ok)
  expect_false(got$waf)
  expect_identical(fake$calls(), 2L)
  expect_gt(got$done$rows, 0L)
})

test_that("a document refused every time stops the run as WAF", {
  load_etl_rad()
  fake <- waf_download(c("html", "403", "html"), "rad_dfp_2024_151243")
  rad_download <- fake$download
  f <- filing_row("A", "2024-12-31", "1", "A", "1", "1")
  work <- withr::local_tempdir()
  got <- suppressMessages(rad_fetch_one(f, work, pause = 0))
  expect_false(got$ok)
  expect_true(got$waf)
  expect_identical(fake$calls(), 3L)
  expect_match(got$note, "refused 3 times")
})

test_that("the RAD's own error text is not taken for the WAF", {
  load_etl_rad()
  # the body ITR 67723 answers on every request (measured 2026-10-30)
  net <- paste(
    "Index was out of range. Must be non-negative and less than the",
    "size of the collection.\r\nParameter name: index"
  )
  expect_false(rad_looks_like_html(net))
  expect_true(rad_looks_like_html("<!DOCTYPE html><html><body>x</body>"))
  expect_true(rad_looks_like_html("<HTML><HEAD><TITLE>Request Rejected"))
  expect_identical(
    rad_snippet(net, 40L),
    "Index was out of range. Must be non-nega..."
  )
  path <- withr::local_tempfile()
  writeBin(charToRaw(net), path)
  expect_identical(rad_body_head(path), net)
  expect_identical(rad_body_head(file.path(path, "missing")), "")

  fake <- function(id_doc, dest, timeout = 180) {
    list(
      ok = FALSE,
      status = 200L,
      bytes = 109,
      seconds = 1,
      error = paste0(
        "the RAD answered an error instead of the ZIP: ",
        rad_snippet(net)
      )
    )
  }
  rad_download <- fake
  f <- filing_row("A", "2017-06-30", "1", "A", "1", "67723")
  got <- rad_fetch_one(f, withr::local_tempdir(), pause = 0)
  expect_false(got$ok)
  expect_false(got$waf)
  expect_identical(got$kind, "download")
  expect_match(got$note, "Index was out of range", fixed = TRUE)
})

test_that("a failure that is not a refusal is not retried", {
  load_etl_rad()
  fake <- waf_download("500", "rad_dfp_2024_151243")
  rad_download <- fake$download
  f <- filing_row("A", "2024-12-31", "1", "A", "1", "1")
  work <- withr::local_tempdir()
  got <- rad_fetch_one(f, work, pause = 0)
  expect_false(got$ok)
  expect_false(got$waf)
  expect_identical(got$note, "HTTP 500")
  expect_identical(fake$calls(), 1L)
})

# The download service of the RAD fails per request (measured 2026-11-12:
# 8 of 30 requests for one document, the next one delivering the ZIP), so
# the document is asked again before it counts as a download failure.
test_that("the download service failing for a request is asked again", {
  load_etl_rad()
  expect_true(rad_service_flicker(paste(
    "the RAD answered an error instead of the ZIP: The requested service,",
    "'http://127.0.0.1:8182/Download/DownloadDocumento.svc' could not be",
    "activated."
  )))
  expect_true(rad_service_flicker(paste(
    "the RAD answered an error instead of the ZIP: The underlying",
    "connection was closed: A connection that was expected to be kept",
    "alive was closed by the server."
  )))
  # 2026-11-20: the server's disk, on a document it serves the next try
  expect_true(rad_service_flicker(paste(
    "the RAD answered an error instead of the ZIP: There is not enough",
    "space on the disk."
  )))
  expect_false(rad_service_flicker("HTTP 500"))
  expect_false(rad_service_flicker(NA_character_))
  expect_false(rad_service_flicker(
    "the RAD answered an error instead of the ZIP: Index was out of range."
  ))

  fake <- waf_download(c("svc", "svc", "zip"), "rad_dfp_2024_151243")
  rad_download <- fake$download
  f <- filing_row(
    "43.335.774/0001-86",
    "2024-12-31",
    "1",
    "TRAVESSIA SECURITIZADORA DE CRÉDITOS MERCANTIS VI S.A.",
    "026824",
    "151243"
  )
  suppressMessages(expect_message(
    {
      got <- rad_fetch_one(f, withr::local_tempdir(), service_pause = 0)
    },
    "download service failed \\(connection unknown\\), try 2 of 5 next"
  ))
  expect_true(got$ok)
  expect_identical(fake$calls(), 3L)
})

# Experiment of 2026-11-12: the runner got the service failure in blocks
# of 25 where a connection per request got it scattered, so every request
# opens its own connection and the log says what each attempt was.
test_that("every request to the RAD opens and closes its own connection", {
  load_etl_rad()
  req <- rad_download_request("20773")
  expect_true(req$options$fresh_connect)
  expect_true(req$options$forbid_reuse)
})

test_that("the log tells the connection and the wait of an attempt", {
  load_etl_rad()
  expect_identical(
    rad_attempt_note(list(new_conn = TRUE, ttfb = 0.26)),
    "new connection, 0.3s"
  )
  expect_identical(
    rad_attempt_note(list(new_conn = FALSE, ttfb = 12.71)),
    "reused connection, 12.7s"
  )
  expect_identical(rad_attempt_note(list(new_conn = NA)), "connection unknown")
  expect_identical(rad_attempt_note(list()), "connection unknown")
  # what libcurl timed: no connect time means the connection was reused
  local_mocked_bindings(
    resp_timing = function(resp) c(connect = 0, starttransfer = 0.3),
    .package = "httr2"
  )
  expect_identical(
    rad_response_timing(NULL),
    list(new_conn = FALSE, ttfb = 0.3)
  )
  local_mocked_bindings(
    resp_timing = function(resp) c(connect = 0.04, starttransfer = 14),
    .package = "httr2"
  )
  expect_identical(
    rad_response_timing(NULL),
    list(new_conn = TRUE, ttfb = 14)
  )
  local_mocked_bindings(
    resp_timing = function(resp) stop("no timing"),
    .package = "httr2"
  )
  expect_identical(
    rad_response_timing(NULL),
    list(new_conn = NA, ttfb = NA_real_)
  )
})

test_that("a service that fails every time is a download failure", {
  load_etl_rad()
  fake <- waf_download("svc", "rad_dfp_2024_151243")
  rad_download <- fake$download
  f <- filing_row("A", "2024-12-31", "1", "A", "1", "1")
  got <- suppressMessages(
    rad_fetch_one(f, withr::local_tempdir(), service_pause = 0)
  )
  expect_false(got$ok)
  expect_false(got$waf)
  expect_identical(got$kind, "download")
  expect_identical(fake$calls(), rad_service_retries + 1L)
  expect_match(got$note, "DownloadDocumento.svc", fixed = TRUE)
  expect_match(got$note, "5 times in a row", fixed = TRUE)
})

test_that("the service retries and the WAF retries count apart", {
  load_etl_rad()
  fake <- waf_download(
    c("svc", "html", "svc", "403", "zip"),
    "rad_dfp_2024_151243"
  )
  rad_download <- fake$download
  f <- filing_row(
    "43.335.774/0001-86",
    "2024-12-31",
    "1",
    "TRAVESSIA SECURITIZADORA DE CRÉDITOS MERCANTIS VI S.A.",
    "026824",
    "151243"
  )
  got <- suppressMessages(
    rad_fetch_one(f, withr::local_tempdir(), pause = 0, service_pause = 0)
  )
  expect_true(got$ok)
  expect_identical(fake$calls(), 5L)
})

test_that("the queue stops on a persistent refusal, not on a transient one", {
  load_etl_rad()
  f <- filing_row(c("A", "B"), "2024-12-31", "1", c("A", "B"), "1", c("1", "2"))
  state <- rad_empty_state("dfp")
  seen <- new.env()
  seen$ids <- character()
  rad_fetch_one <- function(f, work, ...) {
    seen$ids <- c(seen$ids, f$id_doc)
    if (f$id_doc == "1") {
      list(ok = FALSE, waf = TRUE, note = "HTTP 403, refused 3 times")
    } else {
      list(ok = TRUE, waf = FALSE, note = "read", rows = list(), done = list())
    }
  }
  rad_crawl_delay <- 0
  run <- suppressMessages(rad_run_queue(
    f,
    state,
    withr::local_tempdir(),
    limit = 2L,
    minutes = 10,
    Sys.time()
  ))
  expect_identical(run$stopped, "waf")
  expect_identical(seen$ids, "1")
  expect_identical(run$failed, 1L)
  expect_named(run$state$unread, "1")
})

# Every failure carries a kind, and only the reader's kind weighs on the
# failure rate (decision of 2026-10-23: a run of 16 stopped with one
# connection reset and one document whose cnpj differed from the index).
test_that("a download failure and a mismatched document are not the reader's", {
  load_etl_rad()
  work <- withr::local_tempdir()
  fake <- waf_download("500", "rad_dfp_2024_151243")
  rad_download <- fake$download
  got <- rad_fetch_one(filing_row("A", "2024-12-31", "1", "A", "1", "1"), work)
  expect_identical(got$kind, "download")
  # the ZIP arrives whole but is not the document the index describes
  fake <- waf_download("zip", "rad_dfp_2024_151243")
  rad_download <- fake$download
  f <- filing_row(
    "00.000.000/0001-91",
    "2024-12-31",
    "1",
    "OUTRA",
    "1",
    "151243"
  )
  got <- rad_fetch_one(f, work)
  expect_false(got$ok)
  expect_identical(got$kind, "document")
  expect_match(got$note, "cnpj in the document")
  # the right document, read whole
  f <- filing_row(
    "43.335.774/0001-86",
    "2024-12-31",
    "1",
    "TRAVESSIA SECURITIZADORA DE CRÉDITOS MERCANTIS VI S.A.",
    "026824",
    "151243"
  )
  got <- rad_fetch_one(f, work)
  expect_true(got$ok)
  expect_identical(got$kind, NA_character_)
})

test_that("a document the reader cannot make sense of is the reader's", {
  load_etl_rad()
  f <- filing_row(
    "30.306.294/0001-45",
    "2025-12-31",
    "1",
    "BCO BTG PACTUAL S.A.",
    "022616",
    "154641"
  )
  tmp <- withr::local_tempdir()
  utils::unzip(rad_fx("rad_dfp_2025_154641"), exdir = tmp)
  xml <- list.files(tmp, pattern = "DFP.*[.]xml$", full.names = TRUE)
  txt <- readLines(xml, encoding = "UTF-8", warn = FALSE)
  txt <- gsub("ReservasReavaliacao", "ReservasInventadas", txt, fixed = TRUE)
  writeLines(txt, xml, useBytes = TRUE)
  bad <- file.path(tmp, "bad.zip")
  withr::with_dir(tmp, utils::zip(bad, basename(xml), flags = "-q"))
  rad_download <- function(id_doc, dest, timeout = 180) {
    file.copy(bad, dest, overwrite = TRUE)
    list(
      ok = TRUE,
      status = 200L,
      bytes = 1,
      seconds = 1,
      error = NA_character_
    )
  }
  got <- rad_fetch_one(f, withr::local_tempdir())
  expect_false(got$ok)
  expect_identical(got$kind, "reader")
  expect_match(got$note, "unknown DMPL columns")
})

test_that("a ZIP that is not a DFP/ITR is set aside as a document", {
  load_etl_rad()
  # the ITR 2023 index lists id 132214 as one of the two deliveries of
  # Dibens Leasing for 2023-09-30 (the other, 132223, is the ITR); the
  # RAD serves an IPE under that number. Until 2026-10-23 the reader
  # crashed on its empty meta ("missing value where TRUE/FALSE needed")
  # and the failure was counted as the reader's.
  f <- filing_row(
    "65.654.303/0001-73",
    "2023-09-30",
    "1",
    "DIBENS LEASING S.A. - ARREND.MERCANTIL",
    "014214",
    "132214"
  )
  r <- expect_no_error(rad_read_zip(rad_fx("rad_ipe_2023_132214"), f))
  expect_identical(r$problems, "unknown XML root: Documento")
  expect_identical(r$kind, "document")
  expect_identical(r$tables, list())
  expect_false(r$index_mismatch)
  rad_download <- function(id_doc, dest, timeout = 180) {
    file.copy(rad_fx("rad_ipe_2023_132214"), dest, overwrite = TRUE)
    list(
      ok = TRUE,
      status = 200L,
      bytes = 1,
      seconds = 1,
      error = NA_character_
    )
  }
  got <- rad_fetch_one(f, withr::local_tempdir())
  expect_false(got$ok)
  expect_identical(got$kind, "document")
  expect_match(got$note, "unknown XML root: Documento")
})

test_that("a blank CNPJ in the document is checked by the CVM code", {
  load_etl_rad()
  # Inter & Co, DFP 2021 v1 (id 113859): a company abroad, CNPJ written
  # as zeros and the former name in the document; the CVM code (057886)
  # is the one the index lists for this delivery. Decision of
  # 2026-10-23: blank is not different; the identity comes from the
  # index, as in every row.
  f <- filing_row(
    "42.737.954/0001-21",
    "2021-12-31",
    "1",
    "INTER & CO, INC.",
    "057886",
    "113859"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2021_113859"), f)
  expect_identical(r$problems, character())
  expect_false(r$index_mismatch)
  expect_true("bpa/con" %in% names(r$tables))
  expect_identical(unique(r$tables[["bpa/con"]]$cnpj_cia), "42.737.954/0001-21")
  expect_identical(unique(r$tables[["bpa/con"]]$denom_cia), "INTER & CO, INC.")
  expect_identical(unique(r$tables[["bpa/con"]]$cd_cvm), "057886")
  # a blank CNPJ with another CVM code is still not the document
  other <- filing_row(
    "42.737.954/0001-21",
    "2021-12-31",
    "1",
    "INTER & CO, INC.",
    "080217",
    "113966"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2021_113859"), other)
  expect_match(r$problems, "cnpj blank in the document and cd_cvm")
  expect_true(r$index_mismatch)
})

test_that("the download gives up on a stalled connection, not on size", {
  load_etl_rad()
  req <- rad_download_request("113859")
  expect_match(req$url, "NumeroSequencialDocumento=113859")
  expect_identical(req$options$low_speed_limit, rad_download_stall_bps)
  expect_identical(req$options$low_speed_time, rad_download_stall_secs)
  # 60 s on the first full round (2026-10-24) cut 29 downloads in a day
  # that the next attempt completed whole; decision of the owner: 180 s
  expect_identical(rad_download_stall_secs, 180)
  expect_identical(req$options$timeout_ms, rad_download_timeout * 1000)
  expect_identical(rad_download_timeout, 900)
})

# A stand-in for `rad_fetch_one()` that fails the documents named in
# `fails` (id_doc -> kind) and reads the others.
fetch_by_kind <- function(fails) {
  function(f, work, ...) {
    kind <- fails[[f$id_doc]]
    if (is.null(kind)) {
      list(
        ok = TRUE,
        waf = FALSE,
        kind = NA_character_,
        note = "read",
        rows = list(),
        done = list()
      )
    } else {
      list(ok = FALSE, waf = FALSE, kind = kind, note = paste("failed:", kind))
    }
  }
}

queue_of <- function(n) {
  ids <- as.character(seq_len(n))
  filing_row(ids, "2024-12-31", "1", ids, "1", ids)
}

test_that("download and document failures do not weigh on the failure rate", {
  load_etl_rad()
  rad_fetch_one <- fetch_by_kind(list("2" = "download", "3" = "document"))
  rad_crawl_delay <- 0
  rad_failure_floor <- 4L
  run <- suppressMessages(rad_run_queue(
    queue_of(6),
    rad_empty_state("dfp"),
    withr::local_tempdir(),
    limit = 6L,
    minutes = 10,
    Sys.time()
  ))
  expect_identical(run$stopped, NA_character_)
  expect_identical(run$attempted, 6L)
  expect_identical(run$failed, 2L)
  expect_identical(run$reader_failed, 0L)
  expect_identical(run$state$unread[["2"]]$kind, "download")
  expect_identical(run$state$unread[["3"]]$kind, "document")
  tab <- rad_unread_table(run$state, queue_of(6))
  expect_identical(tab$kind, c("download", "document"))
})

test_that("the RAD down pauses the run without spending attempts", {
  load_etl_rad()
  rad_crawl_delay <- 0
  rad_outage_streak <- 3L
  rad_outage_pause <- 0
  rad_outage_pauses <- 1L
  # 2 fails alone (a document of its own); 4, 5 and 6 in a row: the RAD
  # down (2026-10-31), a pause; 7 reads; 8, 9 and 10 in a row: still
  # down past the pauses, the run stops. 5 had an attempt from an
  # earlier run
  rad_fetch_one <- fetch_by_kind(list(
    "2" = "download",
    "4" = "download",
    "5" = "download",
    "6" = "download",
    "8" = "download",
    "9" = "download",
    "10" = "download"
  ))
  state <- rad_mark_unread(rad_empty_state("dfp"), "5", "earlier", "download")
  tally <- new.env()
  tally$msgs <- character()
  run <- withCallingHandlers(
    rad_run_queue(
      queue_of(12),
      state,
      withr::local_tempdir(),
      limit = 12L,
      minutes = 10,
      Sys.time()
    ),
    message = function(m) {
      tally$msgs <- c(tally$msgs, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )
  expect_match(tally$msgs, "3 downloads failed in a row", all = FALSE)
  expect_match(tally$msgs, "the RAD is still down: stopping", all = FALSE)
  expect_identical(run$stopped, "rad-down")
  expect_identical(run$outages, 2L)
  expect_identical(run$attempted, 10L)
  expect_identical(run$n_read, 3L)
  expect_identical(run$failed, 1L)
  # the lone failure keeps its attempt; the streaks go back as they were
  expect_identical(run$state$unread[["2"]]$attempts, 1L)
  expect_identical(run$state$unread[["5"]]$reason, "earlier")
  expect_identical(run$state$unread[["5"]]$attempts, 1L)
  expect_named(run$state$unread, c("2", "5"), ignore.order = TRUE)
})

test_that("the pauses of earlier checkpoints count toward the stop", {
  load_etl_rad()
  rad_crawl_delay <- 0
  rad_outage_streak <- 2L
  rad_outage_pause <- 0
  rad_outage_pauses <- 1L
  rad_fetch_one <- fetch_by_kind(list("1" = "download", "2" = "download"))
  run <- suppressMessages(rad_run_queue(
    queue_of(4),
    rad_empty_state("dfp"),
    withr::local_tempdir(),
    limit = 4L,
    minutes = 10,
    Sys.time(),
    tally = list(attempted = 50L, reader_failed = 0L, outages = 1L)
  ))
  expect_identical(run$stopped, "rad-down")
  expect_identical(run$attempted, 2L)
  expect_length(run$state$unread, 0L)
})

test_that("a read or another kind of failure breaks the download streak", {
  load_etl_rad()
  rad_crawl_delay <- 0
  rad_outage_streak <- 3L
  rad_fetch_one <- fetch_by_kind(list(
    "1" = "download",
    "2" = "download",
    "3" = "document",
    "4" = "download",
    "5" = "download",
    "7" = "download"
  ))
  run <- suppressMessages(rad_run_queue(
    queue_of(8),
    rad_empty_state("dfp"),
    withr::local_tempdir(),
    limit = 8L,
    minutes = 10,
    Sys.time()
  ))
  expect_identical(run$stopped, NA_character_)
  expect_identical(run$failed, 6L)
})

test_that("the reader's failures stop the run, but only past the floor", {
  load_etl_rad()
  rad_crawl_delay <- 0
  rad_fetch_one <- fetch_by_kind(list("2" = "reader", "4" = "reader"))
  # floor not reached: 2 of 6 (33%) is tolerated
  run <- suppressMessages(rad_run_queue(
    queue_of(6),
    rad_empty_state("dfp"),
    withr::local_tempdir(),
    limit = 6L,
    minutes = 10,
    Sys.time()
  ))
  expect_identical(run$stopped, NA_character_)
  expect_identical(run$reader_failed, 2L)
  # floor reached: the run stops at the failure that crosses the rate
  rad_failure_floor <- 4L
  tally <- new.env()
  tally$msgs <- character()
  run <- withCallingHandlers(
    rad_run_queue(
      queue_of(6),
      rad_empty_state("dfp"),
      withr::local_tempdir(),
      limit = 6L,
      minutes = 10,
      Sys.time()
    ),
    message = function(m) {
      tally$msgs <- c(tally$msgs, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )
  expect_match(
    tally$msgs,
    "the reader failed on 2 of 4 documents: stopping",
    all = FALSE
  )
  expect_identical(run$stopped, "failure-rate")
  expect_identical(run$attempted, 4L)
  # the tally of the earlier checkpoints counts: 5 of 50 plus one more
  rad_fetch_one <- fetch_by_kind(list("1" = "reader"))
  run <- suppressMessages(rad_run_queue(
    queue_of(3),
    rad_empty_state("dfp"),
    withr::local_tempdir(),
    limit = 3L,
    minutes = 10,
    Sys.time(),
    tally = list(attempted = 50L, failed = 7L, reader_failed = 5L)
  ))
  expect_identical(run$stopped, "failure-rate")
  expect_identical(run$attempted, 1L)
})

test_that("old layout: a template consolidated DMPL is not a statement", {
  load_etl_rad()
  # Ferrovia Centro-Atlântica DFP 2020 v2 (id 100464), set aside on
  # 2026-10-24 as "no column list for dmpl/con": the company does not
  # consolidate, every consolidated statement is empty and the document
  # keeps the TEMPLATE of the consolidated DMPL (28 records, all period
  # 0, some with leftover values) with no column list for it. The DFP
  # CSV has no consolidated DMPL row for it (nor for Sabesp 2019, Banese
  # 2019, Newtel 2018 and Bradesco 2019 v1, the same class). Nothing to
  # read, nothing wrong; the individual DMPL reads as before.
  f <- filing_row(
    "00.924.429/0001-75",
    "2020-12-31",
    "2",
    "FERROVIA CENTRO-ATLANTICA S.A.",
    "015369",
    "100464"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2020_100464"), f)
  expect_identical(r$problems, character())
  expect_false(r$index_mismatch)
  expect_null(r$tables[["dmpl/con"]])
  ind <- r$tables[["dmpl/ind"]]
  expect_identical(unique(ind$coluna_df), rad_dmpl_labels[1:6])
  expect_setequal(unique(ind$ordem_exerc), c(ultimo, penultimo))
  expect_true(all(c("bpa/ind", "dre/ind") %in% names(r$tables)))
})

test_that("a year closing on 29 February: previous exercise on the 28th", {
  load_etl_rad()
  expect_identical(
    rad_year_before(as.Date("2020-02-29")),
    as.Date("2019-02-28")
  )
  expect_identical(
    rad_year_before(as.Date("2020-12-31")),
    as.Date("2019-12-31")
  )
  expect_identical(
    rad_year_before(as.Date(c("2024-02-29", "2024-03-31", NA))),
    as.Date(c("2023-02-28", "2023-03-31", NA))
  )
  # Camil Alimentos DFP 2020-02-29 v1 (id 93001), set aside on 2026-10-24
  # with "character string is not in a standard unambiguous format":
  # periods 2019-03-01..2020-02-29 and 2018-03-01..2019-02-28; the DFP
  # CSV writes the second as PENÚLTIMO.
  f <- filing_row(
    "64.904.295/0001-03",
    "2020-02-29",
    "1",
    "CAMIL ALIMENTOS S.A.",
    "024228",
    "93001"
  )
  r <- rad_read_zip(rad_fx("rad_dfp_2020_93001"), f)
  expect_identical(r$problems, character())
  expect_false(r$index_mismatch)
  bpa <- r$tables[["bpa/ind"]]
  expect_setequal(
    unique(format(bpa$dt_fim_exerc)),
    c("2020-02-29", "2019-02-28")
  )
  expect_identical(
    unique(bpa$ordem_exerc[format(bpa$dt_fim_exerc) == "2019-02-28"]),
    penultimo
  )
  expect_identical(
    unique(bpa$ordem_exerc[format(bpa$dt_fim_exerc) == "2020-02-29"]),
    ultimo
  )
  expect_true(all(c("dmpl/ind", "dmpl/con") %in% names(r$tables)))
})

test_that("per-share values in scientific notation read as the CSV has them", {
  load_etl_rad()
  # Magazine Luiza, ITR 2021-06-30 v1 (id 107658), set aside on
  # 2026-10-25 with "6 values could not be parsed". Expected values are
  # the ITR 2021 CSV's for the same accounts and periods (v2 there, the
  # same numbers), scaled by the document's MIL like every value.
  f <- filing_row(
    "47.960.950/0001-21",
    "2021-06-30",
    "1",
    "MAGAZINE LUIZA S.A.",
    "022470",
    "107658"
  )
  r <- rad_read_zip(rad_fx("rad_itr_2021_107658"), f)
  expect_identical(r$problems, character())
  dre <- r$tables[["dre/ind"]]
  got <- function(code, ini) {
    dre$vl_conta[dre$cd_conta == code & dre$dt_ini_exerc == as.Date(ini)]
  }
  expect_identical(got("3.99.01.01", "2021-04-01"), 15)
  expect_identical(got("3.99.01.01", "2021-01-01"), 55)
  expect_identical(got("3.99.01.01", "2020-01-01"), -5)
  expect_identical(got("3.99.01.01", "2020-04-01"), -10)
  expect_identical(got("3.99.02.01", "2021-01-01"), 54)
  expect_identical(got("3.99.02.01", "2020-01-01"), -5)
  # Meliuz, ITR 2021-06-30 v1 (id 107950): `-0.05`, the dot after a
  # zero, and `-002`, `123`, `24` (digits only, the point lost)
  f <- filing_row(
    "14.110.585/0001-07",
    "2021-06-30",
    "1",
    "MÉLIUZ S.A.",
    "025232",
    "107950"
  )
  r <- rad_read_zip(rad_fx("rad_itr_2021_107950"), f)
  expect_identical(r$problems, character())
  dre <- r$tables[["dre/ind"]]
  expect_identical(got("3.99.01.01", "2021-04-01"), -50)
  expect_identical(got("3.99.02.01", "2021-04-01"), -50)
  expect_identical(got("3.99.01.01", "2021-01-01"), -20)
  expect_identical(got("3.99.01.01", "2020-04-01"), 1230)
  expect_identical(got("3.99.01.01", "2020-01-01"), 2400)
})

test_that("a document under a branch's CNPJ is the company's", {
  load_etl_rad()
  # Pacaembu Construtora, ITR 2020-09-30 v1 (id 98410): the index lists
  # the head office (0001-68), the document carries a branch (0002-49),
  # same root and same CVM code. The CSV keeps v2 (id 98861) under the
  # head office. Decision of 2026-10-25, widened on 2026-11-06: the same
  # CVM code is the same company; the rows carry the index's identity.
  f <- filing_row(
    "96.298.013/0001-68",
    "2020-09-30",
    "1",
    "PACAEMBU CONSTRUTORA S.A.",
    "025143",
    "98410"
  )
  r <- rad_read_zip(rad_fx("rad_itr_2020_98410"), f)
  expect_identical(r$problems, character())
  expect_false(r$index_mismatch)
  expect_true("bpa/ind" %in% names(r$tables))
  expect_identical(
    unique(r$tables[["bpa/ind"]]$cnpj_cia),
    "96.298.013/0001-68"
  )
  # the CNPJ the document carries is kept as a note
  expect_identical(r$meta$cnpj_doc, "96298013000249")
  # the same root with another CVM code is another document
  other <- f
  other$cd_cvm <- "099999"
  r <- rad_read_zip(rad_fx("rad_itr_2020_98410"), other)
  expect_match(
    r$problems,
    "cnpj in the document \\(96298013000249\\) differs from the index"
  )
  expect_match(r$problems, "so does cd_cvm \\(025143, index 099999\\)")
  expect_true(r$index_mismatch)
})

test_that("a document under another company's CNPJ is told by the CVM code", {
  load_etl_rad()
  # Technos, ITR 2011-06-30 v1 (id 10642): the envelope carries the
  # auditor's CNPJ (61.562.112/0001-20, the PessoaAuditor of the
  # registration form in the same ZIP) under the company's name and CVM
  # code; the index and the CSV have 09.295.063/0001-97. Version 2 (id
  # 10666), the one the CVM publishes, carries the same slip. Decision
  # of 2026-11-06: the CVM code is the CVM's own key, so a document
  # whose code matches the index is the company's whatever CNPJ was
  # typed in it; the rows carry the index's identity.
  f <- filing_row(
    "09.295.063/0001-97",
    "2011-06-30",
    "1",
    "TECHNOS S.A.",
    "022519",
    "10642"
  )
  raw <- rad_read_zip(rad_fx("rad_itr_2011_10642"))
  expect_identical(raw$meta$cnpj_cia, "61.562.112/0001-20")
  expect_identical(raw$meta$cd_cvm, "022519")
  expect_null(raw$meta$cnpj_doc)
  r <- rad_read_zip(rad_fx("rad_itr_2011_10642"), f)
  expect_identical(r$problems, character())
  expect_false(r$index_mismatch)
  expect_identical(r$meta$cnpj_doc, "61562112000120")
  expect_true(all(c("bpa/ind", "bpa/con") %in% names(r$tables)))
  expect_identical(
    unique(r$tables[["bpa/con"]]$cnpj_cia),
    "09.295.063/0001-97"
  )
  expect_identical(unique(r$tables[["bpa/con"]]$cd_cvm), "022519")
  # total assets as THIS filing declared them: the envelope says scale
  # code 1 (units), so 369,282 reais. Version 2, filed the next day
  # "to change the currency scale to thousands", is the same figures
  # under scale code 2 (R$ 369,282 thousand, what the CSV has). The
  # history keeps what each version said, as with any other filing.
  expect_identical(r$meta$escala, "1")
  total <- r$tables[["bpa/con"]]
  total <- total[total$cd_conta == "1" & total$ordem_exerc == ultimo, ]
  expect_identical(total$vl_conta, 369282)
  # with another CVM code in the index it is another company's document
  other <- f
  other$cd_cvm <- "099999"
  r <- rad_read_zip(rad_fx("rad_itr_2011_10642"), other)
  expect_match(
    r$problems,
    "cnpj in the document \\(61562112000120\\) differs from the index"
  )
  expect_true(r$index_mismatch)
  # a document whose CNPJ is the index's carries no note
  expect_identical(rad_cnpj_note(NULL), "")
  expect_match(
    rad_cnpj_note("61562112000120"),
    "cnpj in the document 61562112000120, accepted by the CVM code"
  )
})

test_that("a missing state stops the robot once the release has history", {
  # 2026-10-27: the mirror publish deleted __rad_state.json of dfp and
  # itr; read as an empty state, the next run would have queued every
  # document again and duplicated their history rows.
  load_etl_rad()
  with_history <- list(history = list("bpa/year=2024/history.parquet" = "h"))
  expect_error(
    rad_check_state_present(NULL, with_history, "mirror-companhias-dfp-latest"),
    "no __rad_state.json"
  )
  # First run ever: no state and no history is the empty start.
  expect_true(rad_check_state_present(NULL, list(), "t"))
  expect_true(rad_check_state_present(NULL, list(history = list()), "t"))
  # State present: nothing to check.
  expect_true(rad_check_state_present(tempfile(), with_history, "t"))
})
