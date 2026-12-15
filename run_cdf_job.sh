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
MAIL_SCRIPT="${PROJECT_DIR}/send_gmail.py"
LOG_FILE="${PROJECT_DIR}/cron_cdf.log"
LOCK_FILE="/tmp/run_cdf_job.lock"

# 多重起動防止
exec 9>"${LOCK_FILE}"
if ! flock -n 9; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] [WARN] 既に別プロセスが実行中のためスキップします。"
  exit 0
fi

# 異常終了時のメール通知
on_error() {
  trap - ERR
  local line_no="$1"
  local exit_code="$2"
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S %Z')"
  echo "[${ts}] [ERROR] line=${line_no}, exit_code=${exit_code} で異常終了しました。"
  "${VENV_DIR}/bin/python" "${MAIL_SCRIPT}" \
    --to "${RECIPIENT_EMAIL}" \
    --subject "[Error] cdf-timeseries 実行失敗 ($(date '+%Y/%m/%d'))" \
    --body "定期実行中にエラーが発生しました。
実行時刻: ${ts}
エラー発生行: ${line_no} (exit code: ${exit_code})
詳細は ${LOG_FILE} を確認してください。" || true
  exit "${exit_code}"
}
trap 'on_error ${LINENO} $?' ERR

cd "${PROJECT_DIR}"
TS="$(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "[${TS}] Starting notebook execution..."

rm -f "${OUTPUT_NB}"

"${VENV_DIR}/bin/jupyter" nbconvert \
  --to notebook \
  --execute \
  --ExecutePreprocessor.kernel_name=stock_option \
  --ExecutePreprocessor.timeout=600 \
  "${INPUT_NB}"

if [[ ! -f "${OUTPUT_NB}" ]]; then
  echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] [ERROR] 出力ファイルが見つかりません: ${OUTPUT_NB}"
  exit 1
fi

echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] Notebook executed. Sending Gmail to ${RECIPIENT_EMAIL}..."

"${VENV_DIR}/bin/python" "${MAIL_SCRIPT}" \
  --to "${RECIPIENT_EMAIL}" \
  --subject "[Auto] cdf-timeseries 実行結果 ($(date '+%Y/%m/%d'))" \
  --body "Raspberry Pi での定期実行が完了しました。
実行時刻: ${TS}
添付ファイル: $(basename "${OUTPUT_NB}")" \
  --attach "${OUTPUT_NB}"

echo "[$(date '+%Y-%m-%d %H:%M:%S %Z')] Completed successfully."
