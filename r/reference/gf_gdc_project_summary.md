# What a GDC project holds, for ANY GDC project (e.g

What a GDC project holds, for ANY GDC project (e.g. MMRF-COMMPASS,
CPTAC-3, TCGA-BRCA): case count, open and controlled file counts by data
type and workflow, the cases with open STAR - Counts RNA-seq, and how
many cases have each key clinical field (vital status, days to death or
follow-up, age, ISS and AJCC stage, treatment), in the whole project and
within the open RNA cohort. Counts from GDC metadata only; no files are
read. Names the GDC data release. Latency: 5-20 s.

## Usage

``` r
gf_gdc_project_summary(
    session,
    `project`,
    progress_callback = NULL
)
```

## Arguments

- session:

  A GeneFox session from
  [`gf_session`](https://genefox.app/r/reference/gf_client.md).

- project:

  (string) A GDC project id, e.g. MMRF-COMMPASS. Case-insensitive.

- progress_callback:

  Optional function receiving runtime progress events; NULL disables
  progress.

## Value

A `gf_result` holding the engine payload, provenance and owned figures
for the `gdc_project_summary` tool. The runtime validates every argument
and refuses tools absent from its
[`gf_tools()`](https://genefox.app/r/reference/gf_client.md) list.
Result contract:
<https://genefox.app/schemas/v1/gdc-project-summary-result-v1.schema.json>.

## See also

[`gf_scientific_tools`](https://genefox.app/r/reference/gf_scientific_tools.md),
[`gf_tools`](https://genefox.app/r/reference/gf_client.md),
[`gf_call`](https://genefox.app/r/reference/gf_client.md)
