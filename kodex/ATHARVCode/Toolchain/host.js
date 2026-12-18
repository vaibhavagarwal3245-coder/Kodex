// ATHARV CODE – offline Clang/LLD (WebAssembly) host. Runs inside a hidden WKWebView.
// Everything is loaded from the app bundle through the custom atharv:// scheme; no network.
// The compiler is the YoWASP Clang/LLD npm package (clang built for WASI, with a wasm32-wasip1 sysroot).

const BUNDLE_URL = './clang/gen/bundle.js';

let toolchain = null;
let initPromise = null;

function post(message) {
  try { window.webkit.messageHandlers.atharv.postMessage(message); } catch (_) { /* not in WKWebView */ }
}

export function toBase64(bytes) {
  let binary = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

/// Builds the nested {dir: {file: contents}} tree the YoWASP runtime expects.
export function buildTree(files) {
  const root = {};
  for (const [path, contents] of Object.entries(files)) {
    const parts = path.split('/').filter((p) => p.length > 0);
    let node = root;
    for (let i = 0; i < parts.length - 1; i++) {
      if (typeof node[parts[i]] !== 'object' || node[parts[i]] === null) node[parts[i]] = {};
      node = node[parts[i]];
    }
    node[parts[parts.length - 1]] = contents;
  }
  return root;
}

function lookup(tree, path) {
  let node = tree;
  for (const part of path.split('/').filter((p) => p.length > 0)) {
    if (node === null || typeof node !== 'object') return undefined;
    node = node[part];
  }
  return node;
}

async function init(loader) {
  if (toolchain) return { ok: true };
  if (!initPromise) {
    initPromise = (async () => {
      const started = performance.now();
      post({ type: 'log', line: 'Loading C/C++ toolchain (first use takes a few seconds)…' });
      const module = await (loader ? loader() : import(BUNDLE_URL));
      await module.runClang();               // fetches and prepares all toolchain resources
      toolchain = module;
      post({ type: 'log', line: 'Toolchain ready in ' + Math.round(performance.now() - started) + ' ms.' });
    })();
  }
  try {
    await initPromise;
    return { ok: true };
  } catch (error) {
    initPromise = null;
    return { ok: false, error: String((error && error.stack) || error) };
  }
}

export async function compile(request, loader) {
  const ready = await init(loader);
  if (!ready.ok) {
    return { ok: false, stage: 'init', diagnostics: 'Toolchain failed to load:\n' + ready.error, wasm: '' };
  }
  const decoder = new TextDecoder();
  let diagnostics = '';
  const sink = (bytes) => { if (bytes) diagnostics += decoder.decode(bytes, { stream: true }); };
  const tree = buildTree(request.files);
  try {
    const output = await toolchain.runClang(request.args, tree, { stdout: sink, stderr: sink, decodeASCII: false });
    const wasm = lookup(output, request.output);
    if (!(wasm instanceof Uint8Array) || wasm.length === 0) {
      return { ok: false, stage: 'link', diagnostics: diagnostics + '\nThe compiler produced no output file.', wasm: '' };
    }
    return { ok: true, stage: 'done', diagnostics, wasm: toBase64(wasm) };
  } catch (error) {
    const code = error && typeof error.code !== 'undefined' ? error.code : null;
    const extra = diagnostics.trim().length > 0 ? '' : String((error && error.message) || error);
    return { ok: false, stage: 'compile', diagnostics: diagnostics + extra, exitCode: code, wasm: '' };
  }
}

if (typeof window !== 'undefined') {
  window.atharvCompile = (request) => compile(request);
  window.atharvInit = () => init();
  window.atharvHostReady = true;
}
