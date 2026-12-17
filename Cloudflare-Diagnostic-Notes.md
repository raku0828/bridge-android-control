# Bridge診断レポート — Cloudflare構成メモ

- D1: `bridge_diagnostic_reports`（APAC、read replication disabled）。テーブルは `diagnostic_reports(bridge_version, windows_version, failed_stage, error_content)` の4列のみ。
- Account workers.dev subdomain: `raku0828`。受信予定URL: `https://bridge-diagnostic-intake.raku0828.workers.dev/api/report`。
- Workerは送信専用の `POST /api/report` のみを受け付ける。GET/他パスの読み取りAPIは作らない。コードから `request.cf`, `CF-Connecting-IP` 等を参照せず、アプリログ・console出力も行わない。
- Worker metadataのD1 binding名は `REPORTS`。Workerのobservability、logs、invocation logs、tracesを無効にしてからデプロイする。
- Cloudflare公式ログ仕様: https://developers.cloudflare.com/workers/observability/logs/workers-logs/ — Workersのinvocation logはrequest/response metadataを含み得る。設定で`invocation_logs = false`にできる。
- Cloudflare configuration reference: https://developers.cloudflare.com/cf/projects/config-explorer/ — `observability.enabled`、`logs.enabled`、`logs.invocationLogs`の設定、workers.devの有効化を定義。
- Cloudflare料金資料（先行確認）: https://developers.cloudflare.com/workers/platform/pricing/ および https://developers.cloudflare.com/d1/platform/pricing/。Paidプランの有効化・課金設定は行わない。
- Private GitHub repoは`raku0828/bridge-android-control`。公開Releaseは作らない。
