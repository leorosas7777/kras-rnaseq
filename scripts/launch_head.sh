#!/usr/bin/env bash
# Launch one nf-core/rnaseq batch as a Nextflow head job on AWS Batch.
# The orchestrator runs inside AWS with its own IAM role, so the laptop
# session can expire (or the laptop can be shut down) once submitted.
#
# Usage: scripts/launch_head.sh <part> [session_id_to_resume]
#   scripts/launch_head.sh 1                 # fresh run of batch 1
#   scripts/launch_head.sh 1 <session-uuid>  # resume a failed run of batch 1
set -euo pipefail

PART="${1:?Usage: $0 <part 1-4> [session_id_to_resume]}"
RESUME_ID="${2:-}"

# ---- Configuration ---------------------------------------------------------
BUCKET="kras-rnaseq-201507414770"
QUEUE="kras-rnaseq-queue"
JOBDEF="kras-rnaseq-nextflow-head"
PIPELINE="nf-core/rnaseq"
REVISION="3.27.0"
CONFIG="pipeline/nextflow.config"
PARAMS="pipeline/params_full.yaml"
SHEET_LOCAL="pipeline/samplesheet_47_part${PART}.csv"
SHEET_S3="s3://${BUCKET}/samplesheets/samplesheet_47_part${PART}.csv"
OUTDIR="s3://${BUCKET}/results-full/part${PART}"

# ---- Preflight checks ------------------------------------------------------
[[ -n "${TOWER_ACCESS_TOKEN:-}" ]] || { echo "ERROR: TOWER_ACCESS_TOKEN not set (source ~/.bashrc)"; exit 1; }
for f in "$CONFIG" "$PARAMS" "$SHEET_LOCAL"; do
  [[ -f "$f" ]] || { echo "ERROR: missing $f (run from repo root)"; exit 1; }
done
aws sts get-caller-identity >/dev/null 2>&1 || { echo "ERROR: AWS session expired: aws login --profile default"; exit 1; }

# The head job cannot see the laptop, so the samplesheet goes to S3
aws s3 cp "$SHEET_LOCAL" "$SHEET_S3"

RESUME_FLAG=""
[[ -n "$RESUME_ID" ]] && RESUME_FLAG="-resume ${RESUME_ID}"

# ---- Script executed inside the head container -----------------------------
# Escaped \$ variables are expanded inside the container, not on the laptop
RUN_SCRIPT=$(cat <<EOF
set -euo pipefail
cd /tmp
echo "\$CFG_B64"    | base64 -d > nextflow.config
echo "\$PARAMS_B64" | base64 -d > params.yaml
# On exit, print run history (includes SESSION ID, needed to resume)
# Recreate the local history entry so -resume <id> finds the S3 cloud cache
[ -n "${RESUME_ID}" ] && mkdir -p .nextflow && printf '2026-01-01 00:00:00\t-\tprevious_run\tERR\t-\t%s\tnextflow run\n' "${RESUME_ID}" > .nextflow/history
trap 'nextflow log || true' EXIT
nextflow run ${PIPELINE} -r ${REVISION} -profile aws \\
  -params-file params.yaml \\
  --input ${SHEET_S3} \\
  --outdir ${OUTDIR} \\
  ${RESUME_FLAG}
EOF
)

# Ship config, params and run script as base64 environment variables
CFG_B64=$(base64 -w0 "$CONFIG")
PARAMS_B64=$(base64 -w0 "$PARAMS")
RUN_B64=$(printf '%s\n' "$RUN_SCRIPT" | base64 -w0)

OVERRIDES=$(mktemp)
trap 'rm -f "$OVERRIDES"' EXIT   # file holds the token: always delete it
cat > "$OVERRIDES" <<EOF
{
  "command": ["bash","-c","echo \"\$RUN_B64\" | base64 -d > /tmp/run.sh && bash /tmp/run.sh"],
  "environment": [
    {"name":"CFG_B64","value":"$CFG_B64"},
    {"name":"PARAMS_B64","value":"$PARAMS_B64"},
    {"name":"RUN_B64","value":"$RUN_B64"},
    {"name":"TOWER_ACCESS_TOKEN","value":"$TOWER_ACCESS_TOKEN"}
  ]
}
EOF

JOB=$(aws batch submit-job \
  --job-name "head-rnaseq-part${PART}" \
  --job-queue "$QUEUE" \
  --job-definition "$JOBDEF" \
  --container-overrides "file://${OVERRIDES}" \
  --query jobId --output text)

echo "Head job submitted: $JOB  (batch ${PART} -> ${OUTDIR})"
echo "Monitor: Seqera Platform, or"
echo "  aws batch describe-jobs --jobs $JOB --query 'jobs[0].status' --output text"
