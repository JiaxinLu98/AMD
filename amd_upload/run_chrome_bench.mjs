// Drive a headless Chrome page through the DevTools protocol and stream its console.
// Usage: node run_chrome_bench.mjs <url> <profileDir> [timeoutMs=3600000] [gpu=high-performance|low-power]
// Set CHROME to Chrome's path if it is not installed in the default location.
// Exits 0 when a console line contains "[eclat-done]".
import { spawn } from 'node:child_process';

const CHROME = process.env.CHROME || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const [url, profileDir, timeoutArg, gpuArg] = process.argv.slice(2);
const timeoutMs = Number(timeoutArg ?? 3600000);
const port = 9333;
// high-performance keeps the flag used for all RTX 3060 runs. low-power asks WebGPU for the iGPU.
// "none" passes no GPU flag, and any argument starting with "--" is passed to Chrome as is.
const gpuChoice = gpuArg ?? 'high-performance';
const gpuFlags = gpuChoice === 'none' ? []
    : gpuChoice.startsWith('--') ? [gpuChoice]
    : gpuChoice === 'low-power' ? ['--use-webgpu-power-preference=force-low-power']
    : ['--force-high-performance-gpu'];

const chrome = spawn(CHROME, [
    `--remote-debugging-port=${port}`,
    `--user-data-dir=${profileDir}`,
    '--headless=new',
    '--enable-unsafe-webgpu',
    ...gpuFlags,
    '--no-first-run',
    '--no-default-browser-check',
    'about:blank',
], { stdio: 'ignore' });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function pageWebSocketUrl() {
    for (let i = 0; i < 150; i++) {
        try {
            const targets = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
            const page = targets.find((t) => t.type === 'page');
            if (page) return page.webSocketDebuggerUrl;
        } catch { /* Chrome not up yet */ }
        await sleep(200);
    }
    throw new Error('Chrome DevTools endpoint did not come up');
}

const ws = new WebSocket(await pageWebSocketUrl());
const pending = new Map();
let nextId = 0;
const send = (method, params = {}) => new Promise((resolve) => {
    const id = ++nextId;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
});

let timer;
function finish(code) {
    clearTimeout(timer);
    try { ws.close(); } catch { /* ignore */ }
    chrome.kill();
    process.exit(code);
}

ws.onmessage = (event) => {
    const msg = JSON.parse(event.data);
    if (msg.id !== undefined && pending.has(msg.id)) {
        pending.get(msg.id)(msg.result);
        pending.delete(msg.id);
        return;
    }
    if (msg.method === 'Runtime.consoleAPICalled') {
        const text = msg.params.args.map((a) => a.value ?? a.description ?? '').join(' ');
        console.log(text);
        if (text.includes('[eclat-done]') || text.includes('[bench-done]')) finish(0);
    } else if (msg.method === 'Runtime.exceptionThrown') {
        console.log('EXCEPTION', JSON.stringify(msg.params.exceptionDetails).slice(0, 3000));
    } else if (msg.method === 'Inspector.targetCrashed' || msg.method === 'Inspector.detached') {
        console.log(`PAGE ${msg.method}`);
        finish(2);
    }
};

await new Promise((resolve) => { ws.onopen = resolve; });
await send('Runtime.enable');
await send('Inspector.enable');
await send('Page.enable');
timer = setTimeout(() => { console.log('TIMEOUT'); finish(3); }, timeoutMs);
await send('Page.navigate', { url });
