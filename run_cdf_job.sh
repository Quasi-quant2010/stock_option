#!/usr/bin/env bash
set -euo pipefail
umask 077

RECIPIENT_EMAIL="${1:-${RECIPIENT_EMAIL:-}}"
if [[ -z "${RECIPIENT_EMAIL}" ]]; then
  echo "Usage: $0 <recipient_email>  (or set RECIPIENT_EMAIL env var)" >&2
  exit 1
fi

export TZ="Asia/Tokyo"
export GOOGLE_APPLICATION_CREDENTIALS="${HOME}/.config/gcp-wif/wif-cred-config.json"

PROJECT_DIR="${HOME}/projects/stock_option"
VENV_DIR="${PROJECT_DIR}/.venv"
INPUT_NB="${PROJECT_DIR}/cdf-timeseries.ipynb"
OUTPUT_NB="${PROJECT_DIR}/cdf-timeseries.nbconvert.ipynb"
OUTPUT_DRIVE_PATH="/content/gdrive/MyDrive/相場/レポート/cdf-timeseries.nbconvert.ipynb"
MAIL_SCRIPT="${PROJECT_DIR}/send_gmail.py"
UPLOAD_SCRIPT="${PROJECT_DIR}/upload_to_drive.py"
LOG_FILE="${PROJECT_DIR}/cron_cdf.log"
LOCK_FILE="/tmp/run_cdf_job.lock"

# 多重起動防止
exec 9>"${LOCK_FILE}"
if ! flock -n 9; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] [WARN] 既に別プロセスが実行中のためスキップします。"
  exit 0
fi

cd "${PROJECT_DIR}"
TS="$(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "[${TS}] Starting notebook execution..."

rm -f "${OUTPUT_NB}"

# 1. Notebook の実行（終了コードを判定するため一時的に set +e）
set +e
"${VENV_DIR}/bin/jupyter" nbconvert \
  --to notebook \
  --execute \
  --ExecutePreprocessor.kernel_name=stock_option \
  --ExecutePreprocessor.timeout=600 \
  "${INPUT_NB}"
NB_EXIT_CODE=$?
set -e

END_TS="$(date '+%Y-%m-%d %H:%M:%S %Z')"

if [[ ${NB_EXIT_CODE} -eq 0 && -f "${OUTPUT_NB}" ]]; then
  # 2. 正常終了メールを Gmail で送信
  echo "[${END_TS}] Notebook executed successfully. Sending status email to ${RECIPIENT_EMAIL}..."
  "${VENV_DIR}/bin/python" "${MAIL_SCRIPT}" \
    --to "${RECIPIENT_EMAIL}" \
    --subject "[Auto] cdf-timeseries 実行完了 ($(date '+%Y/%m/%d'))" \
    --body "Raspberry Pi での Notebook 実行が正常に完了しました。
開始時刻: ${TS}
完了時刻: ${END_TS}
保存先: ${OUTPUT_DRIVE_PATH}"

  # 3. 正常終了している場合、Google Drive へ上書き保存
  echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] Uploading output notebook to Google Drive..."
  if "${VENV_DIR}/bin/python" "${UPLOAD_SCRIPT}" \
    --local-file "${OUTPUT_NB}" \
    --output-path "${OUTPUT_DRIVE_PATH}"; then
    echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] Completed successfully."
  else
    UPLOAD_EXIT_CODE=$?
    echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] [ERROR] Google Drive へのアップロードに失敗しました (exit code: ${UPLOAD_EXIT_CODE})。"
    "${VENV_DIR}/bin/python" "${MAIL_SCRIPT}" \
      --to "${RECIPIENT_EMAIL}" \
      --subject "[Error] cdf-timeseries Google Drive 保存失敗 ($(date '+%Y/%m/%d'))" \
      --body "Notebook の実行は完了しましたが、Google Drive への保存に失敗しました。
完了時刻: ${END_TS}
exit code: ${UPLOAD_EXIT_CODE}
詳細は ${LOG_FILE} を確認してください。" || true
    exit "${UPLOAD_EXIT_CODE}"
  fi
else
  # 異常終了時はエラーメールを送信し、Google Drive への保存は行わない
  echo "[${END_TS}] [ERROR] Notebook execution failed (exit code: ${NB_EXIT_CODE})."
  "${VENV_DIR}/bin/python" "${MAIL_SCRIPT}" \
    --to "${RECIPIENT_EMAIL}" \
    --subject "[Error] cdf-timeseries 実行失敗 ($(date '+%Y/%m/%d'))" \
    --body "定期実行中に Notebook の実行が異常終了しました（Google Drive への保存はスキップしました）。
開始時刻: ${TS}
終了時刻: ${END_TS}
exit code: ${NB_EXIT_CODE}
詳細は ${LOG_FILE} を確認してください。" || true
  exit "${NB_EXIT_CODE:-1}"
fi
