---
output: github_document
---

<!-- README.pt-BR.md is generated from README.pt-BR.Rmd. Please edit that file. -->



# cvmdata

<!-- badges: start -->
[![Lifecycle: experimental](https://img.shields.io/badge/lifecycle-experimental-orange.svg)](https://lifecycle.r-lib.org/articles/stages.html#experimental)
[![R-CMD-check](https://github.com/SidneyBissoli/cvmdata/actions/workflows/R-CMD-check.yaml/badge.svg)](https://github.com/SidneyBissoli/cvmdata/actions/workflows/R-CMD-check.yaml)
[![Codecov test coverage](https://codecov.io/gh/SidneyBissoli/cvmdata/graph/badge.svg)](https://app.codecov.io/gh/SidneyBissoli/cvmdata)
[![pkgdown](https://github.com/SidneyBissoli/cvmdata/actions/workflows/pkgdown.yaml/badge.svg)](https://github.com/SidneyBissoli/cvmdata/actions/workflows/pkgdown.yaml)
<!-- badges: end -->

🇺🇸 [Read in English](https://github.com/SidneyBissoli/cvmdata/blob/main/README.md)

API tidy para os dados abertos da CVM sobre companhias abertas. Lê nove
conjuntos e 104 tabelas por uma única função: o cadastro (`cad`), as
demonstrações anuais e trimestrais (`dfp`, `itr`), o Formulário de
Referência (`fre`), o Formulário Cadastral (`fca`, que liga os tickers
da B3 às companhias), o informe do código de governança (`cgvn`), os
valores mobiliários negociados e detidos (`vlmo`), os programas de
recompra de ações (`recompra_acoes`) e o índice de documentos
periódicos e eventuais (`ipe`).

Nomes de tabelas, colunas, valores categóricos e texto livre são
preservados em português, exatamente como a CVM publica. Nomes de
função, argumentos e atributos de metadado seguem o padrão
inglês-tidyverse esperado pelo rOpenSci e CRAN.

**De onde vêm os dados.** Por padrão, o `cvmdata` *não* lê o portal da
CVM a cada chamada: lê um **espelho** do portal — snapshots em Parquet
dos arquivos da CVM, mantidos pelo autor do pacote nos
[GitHub Releases](https://github.com/SidneyBissoli/cvmdata/releases)
deste repositório e atualizados toda semana por um pipeline
automatizado. Passe `source = "cvm"` (ou chame `cvm_source_set("cvm")`)
para ler o portal oficial diretamente. A CVM publica esses conjuntos
sob a licença Open Database License (ODbL) e o espelho é redistribuído
sob a mesma licença; veja [Proveniência e licença dos
dados](#proveniência-e-licença-dos-dados) abaixo.

> **Projeto independente.** O `cvmdata` não tem vínculo com a CVM nem é endossado por
> ela. Os dados são da CVM, lidos do Portal de Dados Abertos ou do espelho do pacote.

## Por que cvmdata

A CVM publica os formulários em ZIPs anuais de CSVs com codificação
ISO-8859-1, schema específico por tabela e sem dicionário de dados
unificado. Workflows comuns — "me dá o DFP da empresa X de 2018 a
2024" — exigem download manual, tratamento de encoding, conversão de
`VL_CONTA` por `ESCALA_MOEDA` e join contra uma `submissao` separada
para traduzir CD_CVM em CNPJ. O `cvmdata` consolida tudo isso atrás de
uma chamada `cvm_fetch(dataset, table, cnpj, year, basis, reading, ...)` e
embarca o dicionário oficial como snapshot, então os tipos de coluna
vêm prontos.

Dois pacotes de R no CRAN, ambos de Marcelo Perlin e colegas, leem o
mesmo portal:

- [`GetDFPData2`](https://cran.r-project.org/package=GetDFPData2)
  (0.6.5) lê as demonstrações anuais (DFP), o cadastro das companhias e
  os tickers da B3.
- [`GetFREData`](https://cran.r-project.org/package=GetFREData) (1.1.0)
  lê as tabelas do Formulário de Referência (FRE).

Os antecessores `GetDFPData` e `GetITRData` estão arquivados no CRAN.
Para o DFP de uma lista de companhias, ou uma tabela do FRE em alguns
anos, esses pacotes atendem bem.

O `cvmdata` difere no que faz entre o arquivo e a análise. Mantém a
entrega vigente quando a companhia reapresenta (e devolve todas as
versões substituídas com `cvm_versions()`), traz lado a lado o valor
original e o reexpresso de um exercício (`reading`), aplica a escala da
moeda, guarda identificadores como texto, confere cada arquivo contra o
dicionário da CVM e seleciona companhias por CNPJ ou ticker da B3 e
períodos por ano ou por janela de datas de referência, nos nove
conjuntos. O dicionário e as listas de códigos vêm no pacote, e a fonte
padrão é um espelho datado, com soma de verificação.

## Instalação

`cvmdata` exige R ≥ 4.1 (pipe nativo) e ainda não está no CRAN. A
versão de desenvolvimento pode ser instalada do GitHub:

``` r
# install.packages("pak")
pak::pak("SidneyBissoli/cvmdata")
```

## Início rápido

Descubra o que está coberto (offline — a descoberta lê de snapshots
embarcados):


``` r
library(cvmdata)

cvm_datasets()
#> [1] "cad"            "cgvn"           "dfp"            "fca"           
#> [5] "fre"            "ipe"            "itr"            "recompra_acoes"
#> [9] "vlmo"
```

O dicionário embarcado expõe os tipos e descrições que a CVM publica
para cada coluna:


``` r
dict <- cvm_dictionary("dfp", "bpa")
tbl <- knitr::kable(
  dict[1:8, c("campo", "descricao", "tipo_dados", "tamanho")],
  format = "html"
)
cat('<div align="center">', tbl, '</div>', sep = "\n")
```

<div align="center">
<table>
 <thead>
  <tr>
   <th style="text-align:left;"> campo </th>
   <th style="text-align:left;"> descricao </th>
   <th style="text-align:left;"> tipo_dados </th>
   <th style="text-align:right;"> tamanho </th>
  </tr>
 </thead>
<tbody>
  <tr>
   <td style="text-align:left;"> cd_conta </td>
   <td style="text-align:left;"> Código da conta </td>
   <td style="text-align:left;"> varchar </td>
   <td style="text-align:right;"> 18 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> cd_cvm </td>
   <td style="text-align:left;"> Código CVM </td>
   <td style="text-align:left;"> char </td>
   <td style="text-align:right;"> 6 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> cnpj_cia </td>
   <td style="text-align:left;"> CNPJ da companhia </td>
   <td style="text-align:left;"> varchar </td>
   <td style="text-align:right;"> 18 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> denom_cia </td>
   <td style="text-align:left;"> Nome empresarial da companhia </td>
   <td style="text-align:left;"> varchar </td>
   <td style="text-align:right;"> 100 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> ds_conta </td>
   <td style="text-align:left;"> Descrição da conta </td>
   <td style="text-align:left;"> varchar </td>
   <td style="text-align:right;"> 100 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> dt_fim_exerc </td>
   <td style="text-align:left;"> Data fim do exercício social </td>
   <td style="text-align:left;"> date </td>
   <td style="text-align:right;"> 10 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> dt_refer </td>
   <td style="text-align:left;"> Data de referência do documento </td>
   <td style="text-align:left;"> date </td>
   <td style="text-align:right;"> 10 </td>
  </tr>
  <tr>
   <td style="text-align:left;"> escala_moeda </td>
   <td style="text-align:left;"> Escala monetária </td>
   <td style="text-align:left;"> varchar </td>
   <td style="text-align:right;"> 100 </td>
  </tr>
</tbody>
</table>
</div>

Baixe os balanços patrimoniais ativos individuais ("BPA individual")
para duas companhias em anos recentes. Companhias são identificadas
por CNPJ (com ou sem pontuação) ou por ticker da B3; `basis` escolhe
as demonstrações individuais, consolidadas ou ambas:

``` r
bpa <- cvm_fetch(
  dataset = "dfp",
  table   = "bpa",
  cnpj    = c("00.000.000/0001-91", "47.960.950/0001-21"),
  year    = 2022:2024,
  basis   = "ind"
)
```

Cada arquivo anual traz também o comparativo que a companhia
apresentou para o exercício anterior, muitas vezes reexpresso.
`reading` coloca as duas leituras de um exercício lado a lado,
rotuladas: os números entregues originalmente e o comparativo do
arquivo do ano seguinte:

``` r
bpa_2022 <- cvm_fetch(
  dataset = "dfp",
  table   = "bpa",
  ticker  = "PSSA3",
  year    = 2022,
  basis   = "con",
  reading = c("original", "restated")
)
```

Um documento pode ser reapresentado, e `cvm_fetch()` devolve a versão
vigente. `cvm_versions()` devolve todas as versões conhecidas, a
vigente incluída, cada versão substituída datada e apontando para a
que a substituiu (a Braskem entregou a DRE de 2023 três vezes; a
versão 1 estava em R$ unidades por engano):

``` r
brkm <- cvm_versions(
  dataset = "dfp",
  table   = "dre",
  cnpj    = "42.150.391/0001-70",
  year    = 2023,
  basis   = "con"
)
```

Limpe e formate CNPJs:


``` r
cnpj_clean("00.000.000/0001-91")
#> [1] "00000000000191"
cnpj_format("00000000000191")
#> [1] "00.000.000/0001-91"
```

## Documentação

Referência e artigos em
<https://sidneybissoli.github.io/cvmdata/>. A API exportada está
agrupada em cinco famílias:

- **Fetcher** — `cvm_fetch()` é a função única para qualquer dataset
  e tabela do grupo de companhias abertas. `cvm_versions()` devolve
  todas as versões conhecidas de um documento.
- **Discovery** — `cvm_groups()`, `cvm_datasets()`, `cvm_tables()`,
  `cvm_dictionary()`, `cvm_codelist()`, `cvm_dataset_years()`.
- **Cache** — `cvm_cache_path()`, `cvm_cache_set_path()`,
  `cvm_cache_info()`, `cvm_cache_clear()`. A janela de TTL para
  revalidação HTTP é configurável via
  `options(cvmdata.cache_ttl_seconds)` (default 30 dias).
- **Source backend** — `cvm_source_get()`, `cvm_source_set()`.
- **Utilidades** — `cnpj_lookup()` (acha o CNPJ pelo nome da
  companhia), `cnpj_clean()`, `cnpj_format()`.

## Proveniência e licença dos dados

Todos os dados têm origem no Portal de Dados Abertos da CVM
(<https://dados.cvm.gov.br/>). O pacote chega a eles por um de dois
backends, selecionáveis via `cvm_source_set()` ou pelo argumento
`source` de `cvm_fetch()`:

- `"mirror"` (**o padrão**) — snapshots em Parquet dos
  arquivos da CVM publicados nos GitHub Releases deste repositório
  (`mirror-<group>-<dataset>-latest`) e consultados via DuckDB com
  filter pushdown por ano. O espelho é produzido e atualizado toda
  semana pelo ETL em `inst/etl/`, mantido pelo autor do pacote, não
  pela CVM. Costuma ser ~30× mais rápido que o portal; sua defasagem é
  limitada pela atualização semanal. O espelho omite um ano quando a
  CVM publica o CSV daquele ano sem linhas de dados. Cada rodada
  semanal também guarda um retrato datado
  (`mirror-<group>-<dataset>-snapshot-<AAAA-MM-DD>`), de modo que
  `cvm_release_set("2026-11-01")` fixa a sessão no espelho como ele
  estava naquele dia; o padrão `"latest"` acompanha a atualização
  semanal.
- `"cvm"` — HTTP direto ao Portal de Dados Abertos da CVM. Use quando
  precisar de frescor byte a byte contra o regulador, ou quando
  preferir não depender de um espelho de terceiro.

Todo tibble retornado carrega atributos de proveniência (`source`,
`fetched_at`, `group`, `dataset`, `table`, `package_version`,
`release`), permitindo a qualquer consumidor auditar qual backend, e
qual release do espelho, serviu os dados.

**Licença dos dados.** A CVM publica todos os conjuntos cobertos pelo
`cvmdata` sob a [Open Data Commons Open Database License (ODbL)
v1.0](https://opendatacommons.org/licenses/odbl/1-0/). O espelho é um
banco de dados derivado nos termos dessa licença e é redistribuído
também sob a ODbL. Atribuição dos dados: *"Contém dados do Portal de
Dados Abertos da Comissão de Valores Mobiliários (CVM),
<https://dados.cvm.gov.br/>, sob a ODbL v1.0."* Os detalhes, inclusive
o que a licença pede de quem redistribui os dados, estão em
[`DATA-LICENSE.md`](DATA-LICENSE.md). O **código** do pacote é MIT.

O espelho guarda dados sobre companhias, não sobre pessoas; as tabelas
que descrevem pessoas são lidas direto da CVM. O que o espelho deixa de
fora, quem responde por ele e como uma pessoa citada em um texto pode
pedir que o nome saia estão no aviso de privacidade,
[`PRIVACY.pt-BR.md`](PRIVACY.pt-BR.md) ([in English](PRIVACY.md)).

### Como citar os dados

O espelho é depositado no Zenodo em edições com DOI, para que um estudo possa citar exatamente o dado que usou e
para que o dado sobreviva às releases do GitHub. Cite a edição que você
usou; o DOI [10.5281/zenodo.24260440](https://doi.org/10.5281/zenodo.24260440) aponta sempre para a
mais recente. A primeira edição é de 15/11/2026
([10.5281/zenodo.24260441](https://doi.org/10.5281/zenodo.24260441)). `citation("cvmdata")` traz o
pacote e os dados.

## Trabalhos relacionados

Para dados de mercado do lado da bolsa (preços, volumes, tickers,
índices, calendários de pregão), o companheiro natural é o
[`rb3`](https://github.com/wilsonfreitas/rb3) do Wilson Freitas (com
Marcelo Perlin como co-autor), que baixa e parseia os arquivos
públicos da B3. `rb3` e `cvmdata` são complementares: `cvmdata` cobre
os formulários do emissor publicados pelo regulador (CVM); `rb3`
cobre os dados de negociação publicados pelo operador de mercado
(B3). Análises que juntam microestrutura de mercado com
demonstrações financeiras usam os dois lado a lado.

## Suporte

Reporte bugs e peça features em
<https://github.com/SidneyBissoli/cvmdata/issues>.

## Como contribuir

Pull requests são bem-vindas. Veja
[CONTRIBUTING.md](https://github.com/SidneyBissoli/cvmdata/blob/main/CONTRIBUTING.md)
(em inglês, por convenção rOpenSci) para o setup de desenvolvimento,
o gate de qualidade rodado a cada commit, e o formato dos schemas
YAML usados ao adicionar um novo dataset.

O projeto adota o
[Código de Conduta do Contribuidor](https://github.com/SidneyBissoli/cvmdata/blob/main/CODE_OF_CONDUCT.md)
(em inglês). Ao contribuir, você concorda em respeitar seus termos.

## Licença

MIT © Sidney Bissoli.
