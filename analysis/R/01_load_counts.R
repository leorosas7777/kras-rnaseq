# Combine the four nf-core/rnaseq batches (47 full-depth samples) into one
# SummarizedExperiment with sample metadata and batch (part) annotation.
library(SummarizedExperiment)

setwd("~/kras-rnaseq")
parts <- 1:4

# Read each batch and record which run it came from (needed to check batch effects)
se_list <- lapply(parts, function(p) {
  se <- readRDS(sprintf(
    "analysis/data/full/part%d/salmon/salmon.merged.gene.SummarizedExperiment.rds", p))
  se$part <- p
  se
})

# All batches must share the exact same genes in the same order
stopifnot(all(vapply(se_list, function(x) identical(rownames(x), rownames(se_list[[1]])),
                     logical(1))))
se <- do.call(cbind, se_list)

# Attach sample metadata (KRAS status, cell line) by run accession
meta <- read.delim("metadata/samples.tsv")
idx  <- match(colnames(se), meta$run_accession)
stopifnot(!anyNA(idx))   # every sample must have metadata
colData(se) <- cbind(colData(se), S4Vectors::DataFrame(meta[idx, ]))

# WT is the reference level, so log2FC > 0 means higher in KRAS-mutant lines
se$kras_status <- factor(se$kras_status, levels = c("WT", "KRAS_mut"))
se$part        <- factor(se$part)

print(dim(se))
print(table(status = se$kras_status, part = se$part))

saveRDS(se, "analysis/data/se_full47.rds")





# QC of the 47 full-depth samples: library sizes, per-chromosome coverage,
# and PCA to check for technical structure (truncation, batch) vs biology.
library(SummarizedExperiment)
library(DESeq2)
library(ggplot2)

setwd("~/kras-rnaseq")
dir.create("analysis/figures", showWarnings = FALSE)
se <- readRDS("analysis/data/se_full47.rds")

# 1. Library sizes (millions of reads assigned to genes)
cts <- round(as.matrix(assay(se, "counts")))
print(summary(colSums(cts) / 1e6))

# 2. Per-chromosome share of counts: min and max across the 47 samples
gene_chr <- read.delim("data/raw/gene_chr.tsv", header = FALSE,
                       col.names = c("chr", "gene_id"))
chr <- gene_chr$chr[match(rownames(cts), gene_chr$gene_id)]
stopifnot(!anyNA(chr))
by_chr <- sweep(rowsum(cts, chr), 2, colSums(cts), "/") * 100
chr_range <- t(apply(by_chr[c("chr1", "chr6", "chr12", "chr17", "chr22", "chrX"), ], 1, range))
colnames(chr_range) <- c("min_pct", "max_pct")
print(round(chr_range, 1))

# 3. DESeq2 object: integer counts + Salmon transcript-length offsets
se_min <- SummarizedExperiment(
  assays  = list(counts = cts, avgTxLength = as.matrix(assay(se, "lengths"))),
  colData = colData(se))
keep <- rowSums(cts >= 10) >= 10          # expressed in at least 10 samples
cat("Genes kept:", sum(keep), "\n")
dds <- DESeqDataSet(se_min[keep, ], design = ~ part + kras_status)
saveRDS(dds, "analysis/data/dds_full47.rds")

# 4. PCA on variance-stabilized data (blind to design)
vsd <- vst(dds, blind = TRUE)
pca <- plotPCA(vsd, intgroup = c("kras_status", "part"), returnData = TRUE, ntop = 500)
pv  <- round(100 * attr(pca, "percentVar"))
p <- ggplot(pca, aes(PC1, PC2, colour = kras_status, shape = part)) +
  geom_point(size = 3) +
  labs(x = paste0("PC1 (", pv[1], "%)"), y = paste0("PC2 (", pv[2], "%)"),
       title = "PCA, 47 LUAD cell lines (top 500 variable genes)") +
  theme_bw()
print(p)
ggsave("analysis/figures/pca_full47.png", p, width = 7, height = 5)

# 5. How much of each PC is explained by batch vs KRAS status (R squared)
for (pc in c("PC1", "PC2")) {
  r2_part   <- summary(lm(pca[[pc]] ~ pca$part))$r.squared
  r2_status <- summary(lm(pca[[pc]] ~ pca$kras_status))$r.squared
  cat(sprintf("%s: R2 part = %.2f | R2 KRAS status = %.2f\n", pc, r2_part, r2_status))
}


BiocManager::install("apeglm")



# Differential expression: KRAS-mutant vs WT LUAD cell lines, adjusting for batch.
# Positive control: MAPK-pathway output genes should be higher in KRAS-mutant lines.
library(SummarizedExperiment)
library(DESeq2)
library(ggplot2)

setwd("~/kras-rnaseq")
dir.create("analysis/results", showWarnings = FALSE)

dds <- readRDS("analysis/data/dds_full47.rds")
se  <- readRDS("analysis/data/se_full47.rds")

# Gene symbols from nf-core rowData (for readable tables)
symbol <- rowData(se)$gene_name[match(rownames(dds), rownames(se))]

# Fit the model ~ part + kras_status (a few minutes)
dds <- DESeq(dds)
print(resultsNames(dds))

coef_name <- "kras_status_KRAS_mut_vs_WT"
res <- results(dds, name = coef_name, alpha = 0.05)
summary(res)

# Shrunken log2FC for ranking/plots; keep the Wald stat for GSEA
res_shr <- lfcShrink(dds, coef = coef_name, type = "apeglm", res = res)

tab <- data.frame(
  gene_id  = rownames(res),
  symbol   = symbol,
  baseMean = res$baseMean,
  log2FC   = res_shr$log2FoldChange,
  stat     = res$stat,
  pvalue   = res$pvalue,
  padj     = res$padj
)
tab <- tab[order(tab$padj), ]
write.csv(tab, "analysis/results/deseq2_kras_mut_vs_wt.csv", row.names = FALSE)
saveRDS(dds, "analysis/data/dds_full47_fitted.rds")

# Positive controls: canonical ERK/MAPK transcriptional targets
controls <- c("DUSP6", "DUSP4", "SPRY2", "SPRY4", "ETV4", "ETV5", "PHLDA1")
print(tab[tab$symbol %in% controls, c("symbol", "log2FC", "stat", "padj")], digits = 3)

# Top 20 genes by adjusted p-value
print(head(tab[, c("symbol", "log2FC", "padj")], 20), digits = 3)

# Volcano plot with the control genes highlighted
tab$sig <- !is.na(tab$padj) & tab$padj < 0.05
p <- ggplot(tab[!is.na(tab$padj), ], aes(log2FC, -log10(padj), colour = sig)) +
  geom_point(size = 0.6, alpha = 0.5) +
  geom_point(data = subset(tab, symbol %in% controls), colour = "black", size = 2) +
  geom_text(data = subset(tab, symbol %in% controls), aes(label = symbol),
            colour = "black", vjust = -0.8, size = 3) +
  scale_colour_manual(values = c("grey60", "firebrick")) +
  labs(title = "KRAS-mutant vs WT (adjusted for batch)",
       x = "log2 fold change (shrunken)", y = "-log10 adjusted p") +
  theme_bw() + theme(legend.position = "none")
print(p)
ggsave("analysis/figures/volcano_kras.png", p, width = 7, height = 5)





# --- A. Are top hits driven by a few samples? Compare MLE vs shrunken LFC ---
top <- head(rownames(tab), 10)
print(data.frame(symbol  = tab[top, "symbol"],
                 lfc_mle = res[top, "log2FoldChange"],
                 lfc_shr = res_shr[top, "log2FoldChange"],
                 padj    = res[top, "padj"]), digits = 3)

# Number of samples per group clearly expressing each of the top 4 genes
nc <- counts(dds, normalized = TRUE)
for (g in top[1:4]) {
  cat(tab[g, "symbol"], ": ")
  print(tapply(nc[g, ] > 10, dds$kras_status, sum))
}
plotCounts(dds, gene = top[1], intgroup = "kras_status")

# --- B. What drives the WT lines? Annotate other drivers from DepMap ---
mut <- read.csv("data/raw/OmicsSomaticMutations.csv")
drivers <- c("EGFR", "ALK", "MET", "ERBB2", "STK11", "KEAP1")
m <- mut[mut$ModelID %in% dds$ModelID & mut$HugoSymbol %in% drivers, ]
# Presence/absence of any mutation per line and gene (rough first look)
drv <- table(factor(m$ModelID, levels = unique(dds$ModelID)), m$HugoSymbol) > 0
status <- dds$kras_status[match(rownames(drv), dds$ModelID)]
print(apply(drv, 2, function(x) tapply(x, status, sum)))



# Positive control based on KEAP1 co-mutation: NRF2 target genes up in KRAS_mut
nrf2 <- c("NQO1", "AKR1C1", "AKR1C2", "AKR1C3", "TXNRD1", "GCLM", "SRXN1", "G6PD")
print(tab[tab$symbol %in% nrf2, c("symbol", "log2FC", "stat", "padj")], digits = 3)

# Shared inputs: VST matrix and gene symbols aligned to dds
v   <- assay(vst(dds, blind = TRUE))
sym <- tab$symbol[match(rownames(dds), tab$gene_id)]

# --- C. Identity check: do sex-chromosome genes match DepMap's annotated sex? ---
# If labels were shuffled, XIST/RPS4Y1 would not agree with the metadata
model <- read.csv("data/raw/Model.csv")
sex   <- model$Sex[match(dds$ModelID, model$ModelID)]
plot(v[which(sym == "XIST"), ], v[which(sym == "RPS4Y1"), ],
     col = factor(sex), pch = 19, xlab = "XIST (female)", ylab = "RPS4Y1 (male, chrY)")
legend("topright", legend = levels(factor(sex)), col = seq_along(levels(factor(sex))), pch = 19)

# --- D. Positive control with the right grouping: NRF2 score by KEAP1 status ---
z      <- t(scale(t(v[sym %in% nrf2, ])))       # z-score each NRF2 target gene
score  <- colMeans(z)                            # per-sample NRF2 activity score
keap1  <- dds$ModelID %in% m$ModelID[m$HugoSymbol == "KEAP1"]
boxplot(score ~ keap1, names = c("KEAP1 WT", "KEAP1 mut"), ylab = "NRF2 target score")
print(wilcox.test(score ~ keap1))



BiocManager::install("fgsea")
install.packages("msigdbr")


# Gene set enrichment (Hallmarks) on the DESeq2 Wald statistic:
# which biological programs shift between KRAS-mutant and WT lines.
library(fgsea)
library(msigdbr)
library(ggplot2)
library(data.table)

setwd("~/kras-rnaseq")
tab <- read.csv("analysis/results/deseq2_kras_mut_vs_wt.csv")

# Ranked list: one value per gene symbol (keep the strongest stat if duplicated)
rk <- tab[!is.na(tab$stat) & tab$symbol != "", ]
rk <- rk[order(-abs(rk$stat)), ]
rk <- rk[!duplicated(rk$symbol), ]
ranks <- setNames(rk$stat, rk$symbol)

# MSigDB Hallmark gene sets (50 well-curated biological programs)
h <- msigdbr(species = "Homo sapiens", collection = "H")
pathways <- split(h$gene_symbol, h$gs_name)

set.seed(1)
fg <- fgsea(pathways, ranks, minSize = 15, maxSize = 500)
fg <- fg[order(padj)]
print(fg[1:15, .(pathway, NES, padj, size)])

# Pre-specified check: KRAS signaling sets
print(fg[grepl("KRAS_SIGNALING", pathway), .(pathway, NES, pval, padj)])

fwrite(fg, "analysis/results/gsea_hallmarks.csv")   # leadingEdge saved as ';'-separated

# Running-score plot for the KRAS signaling set
p1 <- plotEnrichment(pathways[["HALLMARK_KRAS_SIGNALING_UP"]], ranks) +
  labs(title = "HALLMARK_KRAS_SIGNALING_UP (KRAS_mut vs WT)")
print(p1)
ggsave("analysis/figures/gsea_kras_up.png", p1, width = 6, height = 4)

# Overview: significant Hallmarks by normalized enrichment score
sig <- fg[padj < 0.05]
p2 <- ggplot(sig, aes(reorder(sub("HALLMARK_", "", pathway), NES), NES, fill = NES > 0)) +
  geom_col() + coord_flip() +
  scale_fill_manual(values = c("steelblue", "firebrick"), labels = c("Up in WT", "Up in KRAS_mut")) +
  labs(x = NULL, y = "NES", fill = NULL, title = "Hallmark GSEA (padj < 0.05)") +
  theme_bw()
print(p2)
ggsave("analysis/figures/gsea_hallmarks.png", p2, width = 7, height = 5)





# Sensitivity analysis: does the KRAS signature hold after adjusting for
# co-occurring KEAP1/STK11 mutations (enriched in KRAS-mutant lines)?
dds2 <- readRDS("analysis/data/dds_full47.rds")
dds2$keap1 <- factor(dds2$ModelID %in% m$ModelID[m$HugoSymbol == "KEAP1"])
dds2$stk11 <- factor(dds2$ModelID %in% m$ModelID[m$HugoSymbol == "STK11"])
design(dds2) <- ~ part + keap1 + stk11 + kras_status
dds2 <- DESeq(dds2)
res2 <- results(dds2, name = "kras_status_KRAS_mut_vs_WT", alpha = 0.05)
summary(res2)

# Re-run GSEA on the adjusted statistic and compare NES side by side
rk2 <- data.frame(symbol = tab$symbol[match(rownames(res2), tab$gene_id)], stat = res2$stat)
rk2 <- rk2[!is.na(rk2$stat) & rk2$symbol != "", ]
rk2 <- rk2[order(-abs(rk2$stat)), ]
rk2 <- rk2[!duplicated(rk2$symbol), ]
set.seed(1)
fg2 <- fgsea(pathways, setNames(rk2$stat, rk2$symbol), minSize = 15, maxSize = 500)

cmp <- merge(fg[, .(pathway, NES_base = NES, padj_base = padj)],
             fg2[, .(pathway, NES_adj = NES, padj_adj = padj)], by = "pathway")
print(cmp[padj_base < 0.05][order(-abs(NES_base))], digits = 3)
fwrite(cmp, "analysis/results/gsea_sensitivity_keap1_stk11.csv")



# Validation analyses: sample identity (sex genes), NRF2 positive control
# by KEAP1 status, and sensitivity of GSEA to KEAP1/STK11 co-mutations.
# Paste here blocks C, D and the sensitivity analysis, then save outputs:
png("analysis/figures/identity_sex.png", width = 700, height = 500)
# ... plot(XIST vs RPS4Y1) + legend ...
dev.off()
png("analysis/figures/nrf2_by_keap1.png", width = 600, height = 500)
# ... boxplot(score ~ keap1) ...
dev.off()