const MAX_BODY_BYTES = 8192;
const ALLOWED_KEYS = ['bridge_version', 'windows_version', 'failed_stage', 'error_content'];
const ALLOWED_STAGES = new Set([
  '起動処理',
  '起動時の初期化',
  'Androidへの接続',
  '接続先の検出',
  '接続ポートの検出',
  '接続診断',
  '無線ペア設定案内',
  'ファイル転送',
  '切断処理',
  '接続状態の監視',
  'クリップボード設定の保存',
  'ログ保存先の変更',
  'バージョン情報',
  '管理者として起動'
]);

function jsonResponse(status, payload) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: {
      'Content-Type': 'application/json; charset=utf-8',
      'Cache-Control': 'no-store, max-age=0',
      'X-Content-Type-Options': 'nosniff'
    }
  });
}

async function readBoundedBody(request) {
  const reader = request.body && request.body.getReader();
  if (!reader) return new Uint8Array();
  const chunks = [];
  let size = 0;
  try {
    while (true) {
      const item = await reader.read();
      if (item.done) break;
      size += item.value.byteLength;
      if (size > MAX_BODY_BYTES) {
        await reader.cancel();
        return null;
      }
      chunks.push(item.value);
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(size);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

function redactText(input) {
  let safe = input.replace(/[\r\n\t]+/g, ' ').replace(/\s{2,}/g, ' ');
  safe = safe.replace(/https?:\/\/[^\s/:@]+:[^\s/@]+@/gi, '[認証情報付きURL]');
  safe = safe.replace(/\b[A-Z]:[\\/].*$/i, '[ローカルパスと後続の詳細を省略]');
  safe = safe.replace(/\\\\[^\\\s]+\\.*$/i, '[ネットワークパスと後続の詳細を省略]');
  safe = safe.replace(/(?:\/sdcard|\/storage\/emulated\/0)\/.*$/i, '[端末パスと後続の詳細を省略]');
  safe = safe.replace(/\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/gi, '[メールアドレス]');
  safe = safe.replace(/(?<![0-9a-f:])(?:[0-9a-f]{0,4}:){2,7}(?:[0-9a-f]{0,4}|(?:\d{1,3}\.){3}\d{1,3})(?:%[a-z0-9_.-]+)?(?![0-9a-f:])/gi, '[IPアドレス]');
  safe = safe.replace(/\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{1,5})?\b/gi, '[IPアドレス]');
  safe = safe.replace(/\b(?:Basic|Bearer)\s+[A-Za-z0-9._~+/=-]+/gi, '[認証情報]');
  safe = safe.replace(/(["']?(?:password|passwd|token|secret|api[_-]?key|authorization|credential)["']?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,;]+)/gi, '$1[伏字]');
  safe = safe.replace(/"[^"]+\.[A-Z][A-Z0-9]{0,7}"/gi, '"[ファイル名]"');
  safe = safe.replace(/'[^']+\.[A-Z][A-Z0-9]{0,7}'/gi, "'[ファイル名]'");
  safe = safe.replace(/\b[^\\/:*?"<>|\s,;()]+\.[A-Z][A-Z0-9]{0,7}\b/gi, '[ファイル名]');
  if (!safe.trim()) return '詳細情報はありません。';
  if (safe.length > 2000) safe = safe.substring(0, 2000) + '…';
  return safe.trim();
}

function isSafeText(value, maxLength) {
  return typeof value === 'string' && value.length > 0 && value.length <= maxLength &&
    !/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/.test(value) && redactText(value) === value;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== '/api/report') return jsonResponse(404, { ok: false, error: 'not_found' });
    if (request.method !== 'POST') return jsonResponse(405, { ok: false, error: 'method_not_allowed' });
    const contentType = (request.headers.get('content-type') || '').toLowerCase();
    if (!contentType.startsWith('application/json')) return jsonResponse(415, { ok: false, error: 'unsupported_media_type' });
    const declaredLength = Number(request.headers.get('content-length') || 0);
    if (Number.isFinite(declaredLength) && declaredLength > MAX_BODY_BYTES) return jsonResponse(413, { ok: false, error: 'payload_too_large' });

    const bytes = await readBoundedBody(request);
    if (!bytes) return jsonResponse(413, { ok: false, error: 'payload_too_large' });
    let payload;
    try {
      payload = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
    } catch {
      return jsonResponse(400, { ok: false, error: 'invalid_json' });
    }
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) return jsonResponse(400, { ok: false, error: 'invalid_payload' });
    const keys = Object.keys(payload).sort();
    if (keys.length !== ALLOWED_KEYS.length || keys.some((key, index) => key !== ALLOWED_KEYS.slice().sort()[index])) {
      return jsonResponse(400, { ok: false, error: 'unexpected_fields' });
    }
    if (!/^\d+\.\d+\.\d+$/.test(payload.bridge_version) || payload.bridge_version.length > 32) return jsonResponse(400, { ok: false, error: 'invalid_bridge_version' });
    if (!isSafeText(payload.windows_version, 120)) return jsonResponse(400, { ok: false, error: 'invalid_windows_version' });
    if (typeof payload.failed_stage !== 'string' || !ALLOWED_STAGES.has(payload.failed_stage) || redactText(payload.failed_stage) !== payload.failed_stage) {
      return jsonResponse(400, { ok: false, error: 'invalid_failed_stage' });
    }
    if (!isSafeText(payload.error_content, 2001)) return jsonResponse(400, { ok: false, error: 'sensitive_or_invalid_error_content' });

    try {
      await env.REPORTS.prepare(
        'INSERT INTO diagnostic_reports (bridge_version, windows_version, failed_stage, error_content) VALUES (?, ?, ?, ?)'
      ).bind(payload.bridge_version, payload.windows_version, payload.failed_stage, payload.error_content).run();
    } catch {
      return jsonResponse(500, { ok: false, error: 'save_failed' });
    }
    return jsonResponse(200, { ok: true });
  }
};
