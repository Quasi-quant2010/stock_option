#!/usr/bin/env python3
import argparse
import gc
import json
import os
from pathlib import Path

import google.auth.transport.requests
from google.cloud import secretmanager
from google.oauth2.credentials import Credentials
from googleapiclient.discovery import build
from googleapiclient.http import MediaFileUpload

GCP_PROJECT_NUMBER = "433090176470"
#get_drive_service() の中でこの文字列を sm_client.access_secret_version() に渡すことで、Raspberry Pi のディスク上に認証ファイルを置かず、メモリ上だけに OAuth 認証情報を読み込んで Drive API を叩いています。
SECRET_NAME = f"projects/{GCP_PROJECT_NUMBER}/secrets/workspace-oauth-token/versions/latest"
WIF_CONFIG_PATH = Path.home() / ".config/gcp-wif/wif-cred-config.json"


def get_drive_service():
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

    return build("drive", "v3", credentials=creds, cache_discovery=False)


def parse_drive_path(output_path: str) -> tuple[list[str], str]:
    prefixes = (
        "/content/gdrive/MyDrive/",
        "/content/drive/MyDrive/",
        "/マイドライブ/",
        "/My Drive/",
    )
    rel_path = output_path
    for prefix in prefixes:
        if rel_path.startswith(prefix):
            rel_path = rel_path[len(prefix):]
            break

    parts = [p for p in rel_path.strip("/").split("/") if p]
    if not parts:
        raise ValueError(f"Invalid output_path: {output_path}")
    return parts[:-1], parts[-1]


def resolve_folder_id(service, folder_names: list[str]) -> str:
    parent_id = "root"
    for name in folder_names:
        escaped = name.replace("'", "\\'")
        query = (
            f"name = '{escaped}' and "
            f"mimeType = 'application/vnd.google-apps.folder' and "
            f"'{parent_id}' in parents and trashed = false"
        )
        res = service.files().list(q=query, fields="files(id, name)", pageSize=10).execute()
        files = res.get("files", [])
        if not files:
            raise FileNotFoundError(f"Google Drive に対象フォルダが見つかりません: {name}")
        parent_id = files[0]["id"]
    return parent_id


def upload_or_overwrite(local_file: Path, output_path: str) -> None:
    if not local_file.is_file():
        raise FileNotFoundError(f"ローカルファイルが存在しません: {local_file}")

    folder_names, target_filename = parse_drive_path(output_path)
    service = get_drive_service()
    folder_id = resolve_folder_id(service, folder_names)

    escaped_name = target_filename.replace("'", "\\'")
    query = (
        f"name = '{escaped_name}' and "
        f"'{folder_id}' in parents and trashed = false"
    )
    res = service.files().list(q=query, fields="files(id, name)", pageSize=10).execute()
    existing_files = res.get("files", [])

    mimetype = "application/x-ipynb+json" if local_file.suffix == ".ipynb" else "application/octet-stream"
    media = MediaFileUpload(str(local_file), mimetype=mimetype, resumable=True)

    if existing_files:
        # 既存ファイルがある場合は上書き更新
        target_id = existing_files[0]["id"]
        service.files().update(fileId=target_id, media_body=media).execute()
        print(f"Updated existing file on Google Drive: {output_path}")
    else:
        # 存在しない場合は新規作成
        metadata = {"name": target_filename, "parents": [folder_id]}
        service.files().create(body=metadata, media_body=media, fields="id").execute()
        print(f"Created new file on Google Drive: {output_path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Upload or overwrite a file on Google Drive.")
    parser.add_argument("--local-file", required=True, help="Local file path to upload")
    parser.add_argument("--output-path", required=True, help="Destination path on Google Drive")
    args = parser.parse_args()

    upload_or_overwrite(local_file=Path(args.local_file), output_path=args.output_path)


if __name__ == "__main__":
    main()
