library(tidyverse)
raw <- "data/raw"

model <- read_csv(file.path(raw, "Model.csv"), show_col_types = FALSE)
muts  <- read_csv(file.path(raw, "OmicsSomaticMutations.csv"), show_col_types = FALSE)
ena   <- read_tsv(file.path(raw, "ena_PRJNA523380.tsv"), show_col_types = FALSE)

# ¿Cómo se llaman los subtipos de pulmón?
model |> filter(OncotreeLineage == "Lung") |> count(OncotreeSubtype, sort = TRUE)

# ¿Qué valores tiene la columna de "entrada por defecto"?
count(muts, IsDefaultEntryForModel)

# ¿Cómo se ven las mutaciones de KRAS?
muts |> filter(HugoSymbol == "KRAS") |> count(ProteinChange, Hotspot, sort = TRUE) |> head(15)



# =====================================================================
# select_samples.R
# Selecciona líneas de adenocarcinoma de pulmón con RNA-seq público (CCLE,
# PRJNA523380) y las clasifica en KRAS mutante vs wild-type.
# Salidas: metadata/samples.tsv y pipeline/ids.csv
# =====================================================================
library(tidyverse)
raw <- "data/raw"

# ---- 1. Corridas de RNA-seq (ENA) ----------------------------------
ena <- read_tsv(file.path(raw, "ena_PRJNA523380.tsv"), show_col_types = FALSE)

rna_runs <- ena |>
  filter(library_strategy == "RNA-Seq") |>                          # solo RNA-seq
  mutate(StrippedCellLineName = str_extract(sample_title, "^[^_]+")) |>  # "HCC366_LUNG" -> "HCC366"
  group_by(StrippedCellLineName) |>
  slice_max(read_count, n = 1, with_ties = FALSE) |>             # una corrida por línea: la más profunda
  ungroup() |>
  select(StrippedCellLineName, run_accession, ccle_name = sample_title,
         read_count, fastq_bytes)

# ---- 2. Líneas de adenocarcinoma de pulmón (DepMap) -----------------
model <- read_csv(file.path(raw, "Model.csv"), show_col_types = FALSE)

luad <- model |>
  filter(OncotreeSubtype == "Lung Adenocarcinoma") |>                            # el nombre exacto del paso 2
  select(ModelID, CellLineName, StrippedCellLineName, OncotreeSubtype)

# ---- 3. Mutaciones activadoras en la vía RAS ------------------------
muts <- read_csv(file.path(raw, "OmicsSomaticMutations.csv"), show_col_types = FALSE)

ras <- muts |>
  filter(IsDefaultEntryForModel == "Yes",
         HugoSymbol %in% c("KRAS", "NRAS", "BRAF"),
         Hotspot) |>                                              # solo mutaciones hotspot
  mutate(kras_classic = HugoSymbol == "KRAS" &
           str_detect(ProteinChange, "^p\\.(G12|G13|Q61)")) |>
  group_by(ModelID) |>
  summarise(
    has_kras     = any(kras_classic),                             # G12/G13/Q61
    kras_allele  = paste(unique(ProteinChange[kras_classic]), collapse = ";"),
    has_ambiguous = any(HugoSymbol == "KRAS" & !kras_classic) |   # otro hotspot de KRAS
      any(HugoSymbol %in% c("NRAS", "BRAF")),       # o activa la misma vía
    .groups = "drop")

# ---- 4. Unir y clasificar --------------------------------------------
cand <- luad |>
  inner_join(rna_runs, by = "StrippedCellLineName") |>
  left_join(ras, by = "ModelID") |>
  mutate(
    has_kras      = coalesce(has_kras, FALSE),
    has_ambiguous = coalesce(has_ambiguous, FALSE),
    kras_status = case_when(
      has_kras & !has_ambiguous ~ "KRAS_mut",
      !has_kras & !has_ambiguous ~ "WT",
      .default = "excluir"))

count(cand, kras_status)
cand |> filter(kras_status == "KRAS_mut") |> count(kras_allele, sort = TRUE)


cand <- cand |>
  mutate(gb = map_dbl(str_split(fastq_bytes, ";"), ~ sum(as.numeric(.x))) / 1e9)

cand |>
  filter(kras_status != "excluir") |>
  group_by(kras_status) |>
  summarise(n = n(),
            total_gb = round(sum(gb)),
            gb_por_muestra = round(mean(gb), 1),
            millones_lecturas = round(mean(read_count) / 1e6))


# ---- 5. Selección final y escritura ---------------------------------
samples <- cand |>
  filter(kras_status != "excluir") |>
  select(sample = StrippedCellLineName, ModelID, CellLineName, kras_status,
         kras_allele, run_accession, read_count, gb) |>
  arrange(kras_status, sample)

write_tsv(samples, "metadata/samples.tsv")
write_lines(samples$run_accession, "pipeline/ids.csv")

# Piloto: 2 mutantes + 2 WT (las de menor tamaño, para que sea barato)
pilot <- samples |> group_by(kras_status) |> slice_min(gb, n = 2) |> ungroup()
write_lines(pilot$run_accession, "pipeline/ids_pilot.csv")
