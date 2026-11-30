#!/usr/bin/env bash
# ==============================================================================
# One-Shot Idempotent GCP Bootstrap for OpenSUSI Aggregation Site + Cloud Batch
# Run this script in Google Cloud Shell (https://shell.cloud.google.com/)
# or any terminal authenticated with `gcloud auth login` as Project Owner.
#
# Usage:
#   export GCP_PROJECT_ID="<your-gcp-project-id>"
#   export GCP_REGION="asia-northeast1"
#   export GITHUB_ORG="OpenSUSI"
#   export SHUTTLE_REPO="OpenSUSI/TR-1um_MPW_2027TEST"
#   export CONTAINER_REPO="OpenSUSI/OpenSUSI-EDA-Container"
#   bash setup_gcp_aggregation.sh
# ==============================================================================
set -euo pipefail

GCP_PROJECT_ID="${GCP_PROJECT_ID:?Set GCP_PROJECT_ID to your target GCP project ID}"
GCP_REGION="${GCP_REGION:-asia-northeast1}"
AR_REPO="${AR_REPO:-eda}"
GITHUB_ORG="${GITHUB_ORG:-OpenSUSI}"
SHUTTLE_REPO="${SHUTTLE_REPO:-OpenSUSI/TR-1um_MPW_2027TEST}"
CONTAINER_REPO="${CONTAINER_REPO:-OpenSUSI/OpenSUSI-EDA-Container}"

JOBS_BUCKET="gs://${GCP_PROJECT_ID}-mpw-jobs"
SUBMISSIONS_BUCKET="gs://${GCP_PROJECT_ID}-mpw-submissions"
WIF_POOL="github-opensusi-pool"
WIF_PROVIDER="github-oidc"

DISPATCHER_SA="github-ci-dispatcher@${GCP_PROJECT_ID}.iam.gserviceaccount.com"
WORKER_SA="eda-batch-worker@${GCP_PROJECT_ID}.iam.gserviceaccount.com"

PROJECT_NUMBER="$(gcloud projects describe "${GCP_PROJECT_ID}" --format='value(projectNumber)')"

echo "========================================================================"
echo " OpenSUSI x Google — GCP Aggregation Platform Setup"
echo "   GCP Project    : ${GCP_PROJECT_ID} (#${PROJECT_NUMBER})"
echo "   Region         : ${GCP_REGION}"
echo "   Shuttle Repo   : ${SHUTTLE_REPO}"
echo "   Container Repo : ${CONTAINER_REPO}"
echo "========================================================================"

echo "=== [1/6] Enabling required GCP APIs (Batch, Compute, AR, GCS, Logging, IAM, Vertex AI) ==="
gcloud services enable \
  batch.googleapis.com \
  compute.googleapis.com \
  artifactregistry.googleapis.com \
  storage.googleapis.com \
  logging.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  aiplatform.googleapis.com \
  --project="${GCP_PROJECT_ID}"

echo "=== [2/6] Creating Artifact Registry repository (${AR_REPO}) ==="
if ! gcloud artifacts repositories describe "${AR_REPO}" --location="${GCP_REGION}" --project="${GCP_PROJECT_ID}" >/dev/null 2>&1; then
  gcloud artifacts repositories create "${AR_REPO}" \
    --repository-format=docker \
    --location="${GCP_REGION}" \
    --description="OpenSUSI Standard EDA + Gemini AI Containers" \
    --project="${GCP_PROJECT_ID}"
fi

echo "=== [3/6] Creating GCS Buckets (Jobs 14d TTL + Immutable Submissions) ==="
for b in "${JOBS_BUCKET}" "${SUBMISSIONS_BUCKET}"; do
  if ! gcloud storage buckets describe "${b}" --project="${GCP_PROJECT_ID}" >/dev/null 2>&1; then
    gcloud storage buckets create "${b}" \
      --location="${GCP_REGION}" \
      --uniform-bucket-level-access \
      --project="${GCP_PROJECT_ID}"
  fi
done

cat > /tmp/jobs_lifecycle.json <<'EOF'
{
  "rule": [
    {
      "action": {"type": "Delete"},
      "condition": {"age": 14}
    }
  ]
}
EOF
gcloud storage buckets update "${JOBS_BUCKET}" --lifecycle-file=/tmp/jobs_lifecycle.json
rm -f /tmp/jobs_lifecycle.json

echo "=== [4/6] Creating Least-Privilege Service Accounts (2-Tier Separation) ==="
if ! gcloud iam service-accounts describe "${DISPATCHER_SA}" --project="${GCP_PROJECT_ID}" >/dev/null 2>&1; then
  gcloud iam service-accounts create github-ci-dispatcher \
    --display-name="OpenSUSI GitHub Actions Dispatcher & Image Publisher" \
    --project="${GCP_PROJECT_ID}"
fi

if ! gcloud iam service-accounts describe "${WORKER_SA}" --project="${GCP_PROJECT_ID}" >/dev/null 2>&1; then
  gcloud iam service-accounts create eda-batch-worker \
    --display-name="OpenSUSI Cloud Batch EDA + Vertex AI Worker" \
    --project="${GCP_PROJECT_ID}"
fi

# Dispatcher SA roles (GitHub Actions -> Cloud Batch + AR push + GCS jobs staging)
for role in roles/batch.jobsEditor roles/artifactregistry.writer; do
  gcloud projects add-iam-policy-binding "${GCP_PROJECT_ID}" \
    --member="serviceAccount:${DISPATCHER_SA}" --role="${role}" --quiet >/dev/null
done
gcloud iam service-accounts add-iam-policy-binding "${WORKER_SA}" \
  --member="serviceAccount:${DISPATCHER_SA}" \
  --role="roles/iam.serviceAccountUser" \
  --project="${GCP_PROJECT_ID}" --quiet >/dev/null
gcloud storage buckets add-iam-policy-binding "${JOBS_BUCKET}" \
  --member="serviceAccount:${DISPATCHER_SA}" --role="roles/storage.objectUser" --quiet >/dev/null
gcloud storage buckets add-iam-policy-binding "${SUBMISSIONS_BUCKET}" \
  --member="serviceAccount:${DISPATCHER_SA}" --role="roles/storage.objectViewer" --quiet >/dev/null

# Batch Worker SA roles (Cloud Batch VM -> Vertex AI + AR pull + Logging + GCS)
for role in roles/batch.agentReporter roles/logging.logWriter roles/artifactregistry.reader roles/aiplatform.user; do
  gcloud projects add-iam-policy-binding "${GCP_PROJECT_ID}" \
    --member="serviceAccount:${WORKER_SA}" --role="${role}" --quiet >/dev/null
done
gcloud storage buckets add-iam-policy-binding "${JOBS_BUCKET}" \
  --member="serviceAccount:${WORKER_SA}" --role="roles/storage.objectUser" --quiet >/dev/null
gcloud storage buckets add-iam-policy-binding "${SUBMISSIONS_BUCKET}" \
  --member="serviceAccount:${WORKER_SA}" --role="roles/storage.objectUser" --quiet >/dev/null

echo "=== [5/6] Configuring Keyless Workload Identity Federation (GitHub OIDC) ==="
if ! gcloud iam workload-identity-pools describe "${WIF_POOL}" --location="global" --project="${GCP_PROJECT_ID}" >/dev/null 2>&1; then
  gcloud iam workload-identity-pools create "${WIF_POOL}" \
    --location="global" \
    --display-name="OpenSUSI GitHub Actions Pool" \
    --project="${GCP_PROJECT_ID}"
fi

if ! gcloud iam workload-identity-pools providers describe "${WIF_PROVIDER}" \
    --location="global" --workload-identity-pool="${WIF_POOL}" --project="${GCP_PROJECT_ID}" >/dev/null 2>&1; then
  gcloud iam workload-identity-pools providers create-oidc "${WIF_PROVIDER}" \
    --location="global" \
    --workload-identity-pool="${WIF_POOL}" \
    --display-name="GitHub Actions OIDC" \
    --issuer-uri="https://token.actions.githubusercontent.com" \
    --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner" \
    --attribute-condition="assertion.repository_owner == '${GITHUB_ORG}'" \
    --project="${GCP_PROJECT_ID}"
fi

for repo in "${SHUTTLE_REPO}" "${CONTAINER_REPO}"; do
  gcloud iam service-accounts add-iam-policy-binding "${DISPATCHER_SA}" \
    --project="${GCP_PROJECT_ID}" \
    --role="roles/iam.workloadIdentityUser" \
    --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/attribute.repository/${repo}" \
    --quiet >/dev/null
done

WIF_PROVIDER_FULL="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${WIF_POOL}/providers/${WIF_PROVIDER}"
EDA_IMAGE_URI="${GCP_REGION}-docker.pkg.dev/${GCP_PROJECT_ID}/${AR_REPO}/opensusi-eda:v0.2.0"

echo ""
echo "========================================================================"
echo " [6/6] GCP SETUP COMPLETE! Run these commands on your Mac to wire GitHub:"
echo "========================================================================"
cat <<EOF
# 1. Configure OpenSUSI/OpenSUSI-EDA-Container variables (for Artifact Registry push)
gh variable set GCP_PROJECT_ID --repo ${CONTAINER_REPO} --body "${GCP_PROJECT_ID}"
gh variable set GCP_REGION --repo ${CONTAINER_REPO} --body "${GCP_REGION}"
gh variable set GCP_WORKLOAD_IDENTITY_PROVIDER --repo ${CONTAINER_REPO} --body "${WIF_PROVIDER_FULL}"
gh variable set GCP_SERVICE_ACCOUNT --repo ${CONTAINER_REPO} --body "${DISPATCHER_SA}"

# 2. Configure ${SHUTTLE_REPO} variables (for Issue -> Cloud Batch Gemini -> PR)
gh variable set GCP_PROJECT_ID --repo ${SHUTTLE_REPO} --body "${GCP_PROJECT_ID}"
gh variable set GCP_REGION --repo ${SHUTTLE_REPO} --body "${GCP_REGION}"
gh variable set GCP_WORKLOAD_IDENTITY_PROVIDER --repo ${SHUTTLE_REPO} --body "${WIF_PROVIDER_FULL}"
gh variable set GCP_SERVICE_ACCOUNT --repo ${SHUTTLE_REPO} --body "${DISPATCHER_SA}"
gh variable set GCP_BATCH_SERVICE_ACCOUNT --repo ${SHUTTLE_REPO} --body "${WORKER_SA}"
gh variable set GCS_JOBS_BUCKET --repo ${SHUTTLE_REPO} --body "${JOBS_BUCKET}"
gh variable set GCS_SUBMISSIONS_BUCKET --repo ${SHUTTLE_REPO} --body "${SUBMISSIONS_BUCKET}"
gh variable set EDA_CONTAINER_IMAGE --repo ${SHUTTLE_REPO} --body "${EDA_IMAGE_URI}"
EOF
