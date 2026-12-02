#!/usr/bin/env bash
# Verifica que el entorno esté listo para el proyecto kras-rnaseq
ok()   { echo -e "  \e[32m✔\e[0m $1"; }
fail() { echo -e "  \e[31m✘\e[0m $1"; FALLOS=$((FALLOS+1)); }
check(){ if eval "$2" >/dev/null 2>&1; then ok "$1"; else fail "$1"; fi; }
FALLOS=0

echo "== Herramientas locales =="
check "git"        "git --version"
check "java 17+"   "java -version 2>&1 | grep -Eq 'version \"(1[7-9]|2[0-9])'"
check "nextflow"   "nextflow -version"
check "docker"     "docker info"
check "aws cli v2" "aws --version 2>&1 | grep -q 'aws-cli/2'"
check "terraform"  "terraform -version"
check "nf-core"    "nf-core --version"
check "quarto"     "quarto --version"
check "R"          "R --version"
check "gh (GitHub)" "gh auth status"

echo "== Paquetes de R =="
Rscript -e '
p <- c("DESeq2","tximeta","tximport","apeglm","fgsea","msigdbr","org.Hs.eg.db",
       "EnhancedVolcano","ComplexHeatmap","SummarizedExperiment","tidyverse","renv")
f <- p[!p %in% rownames(installed.packages())]
if (length(f)) { cat("  \u2718 faltan:", f, "\n"); quit(status=1) } else cat("  \u2714 todos instalados\n")
' || FALLOS=$((FALLOS+1))

echo "== Repositorio =="
check "repo git inicializado" "git -C ~/kras-rnaseq rev-parse"
check "remoto en GitHub"      "git -C ~/kras-rnaseq remote get-url origin"
for d in infra pipeline metadata analysis; do
  check "carpeta $d/" "test -d ~/kras-rnaseq/$d"
done

echo "== AWS =="
check "sesión activa (aws login)"     "aws sts get-caller-identity"
check "región us-east-1"              "[ \"\$(aws configure get region)\" = us-east-1 ]"
check "credenciales para Terraform"   "aws configure export-credentials --format env"
check "acceso a S3"                   "aws s3api list-buckets"
check "acceso a Batch"                "aws batch describe-compute-environments"
check "acceso a EC2"                  "aws ec2 describe-instances --max-items 1"
check "acceso a IAM"                  "aws iam list-roles --max-items 1"
check "VPC por defecto existe"        "aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text | grep -q vpc-"

echo
if [ $FALLOS -eq 0 ]; then echo "✅ Todo listo para empezar."; else echo "⚠️  $FALLOS verificaciones fallaron."; fi
