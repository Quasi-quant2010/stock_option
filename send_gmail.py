#!/usr/bin/env python3
import argparse
import base64
import gc
import json
import os
from email.message import EmailMessage
from pathlib import Path

import google.auth.transport.requests
from google.cloud import secretmanager
from google.oauth2.credentials import Credentials
from googleapiclient.discovery import build

GCP_PROJECT_NUMBER = "433090176470"
SECRET_NAME = f"projects/{GCP_PROJECT_NUMBER}/secrets/workspace-oauth-token/versions/latest"
WIF_CONFIG_PATH = Path.home() / ".config/gcp-wif/wif-cred-config.json"


def get_gmail_service():
    if WIF_CONFIG_PATH.exists():
        os.environ.setdefault("GOOGLE_APPLICATION_CREDENTIALS", str(WIF_CONFIG_PATH))

    sm_client = secretmanager.SecretManagerServiceClient()
    response = sm_client.access_secret_version(request={"name": SECRET_NAME})
    oauth_data = json.loads(response.payload.data.decode("utf-8"))

    try:
        creds = Credentials(
            token=oauth_data.get("token"),
            refresh_token=oauth_data.get("refresh_token"),
            token_uri=oauth_data.get("token_uri", "https://oauth2.googleapis.com/token"),
            client_id=oauth_data.get("client_id"),
            client_secret=oauth_data.get("client_secret"),
            scopes=oauth_data.get("scopes"),
        )
        creds.refresh(google.auth.transport.requests.Request())
    finally:
        oauth_data.clear()
        del oauth_data
        gc.collect()

    return build("gmail", "v1", credentials=creds, cache_discovery=False)


def send_gmail(to_email: str, subject: str, body: str, attach_path: Path | None = None) -> None:
    service = get_gmail_service()

    msg = EmailMessage()
    msg["To"] = to_email
    msg["Subject"] = subject
    msg.set_content(body)

    if attach_path and attach_path.is_file():
        subtype = "x-ipynb+json" if attach_path.suffix == ".ipynb" else "octet-stream"
        msg.add_attachment(
            attach_path.read_bytes(),
            maintype="application",
            subtype=subtype,
            filename=attach_path.name,
        )

    raw_message = base64.urlsafe_b64encode(msg.as_bytes()).decode("utf-8")
    service.users().messages().send(userId="me", body={"raw": raw_message}).execute()


def main() -> None:
    parser = argparse.ArgumentParser(description="Send email via Gmail API using WIF + Secret Manager.")
    parser.add_argument(
        "--to",
        default=os.getenv("RECIPIENT_EMAIL"),
        help="Recipient email address (defaults to RECIPIENT_EMAIL env var)",
    )
    parser.add_argument("--subject", required=True, help="Email subject")
    parser.add_argument("--body", required=True, help="Email body text")
    parser.add_argument("--attach", default=None, help="Optional attachment file path")
    args = parser.parse_args()

    if not args.to:
        parser.error("宛先が未指定です。--to オプションまたは環境変数 RECIPIENT_EMAIL を設定してください。")

    attach_path = Path(args.attach) if args.attach else None
    send_gmail(to_email=args.to, subject=args.subject, body=args.body, attach_path=attach_path)


if __name__ == "__main__":
    main()
